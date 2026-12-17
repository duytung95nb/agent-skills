import { execSync } from "node:child_process";
import { existsSync } from "node:fs";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import path from "node:path";
import { Agent, type Run } from "@cursor/sdk";
import { staticChecks, type ResolvedStory } from "./checks.js";
import { resolvePrSkillDir, type StoryLoopConfig } from "./config.js";
import {
  commitAll,
  createWorktree,
  excludeLocally,
  fingerprint,
  headSha,
  isClean,
} from "./git.js";
import {
  prPrompt,
  prReformatPrompt,
  qePrompt,
  qeReformatPrompt,
  sweContinuePrompt,
  sweFinalizePrompt,
  sweFixPrompt,
  sweImplementPrompt,
  type PromptCtx,
} from "./prompts.js";
import {
  isEffectivePass,
  parsePrReport,
  parseQeReport,
  type Defect,
  type PrReport,
  type QeReport,
} from "./schemas.js";

export const EXIT = { PASS: 0, STARTUP: 1, FAILED: 2, GATE: 3, PREFLIGHT: 4, INTERRUPTED: 130 } as const;

export interface LoopOptions {
  repoRoot: string;
  story: ResolvedStory;
  cfg: StoryLoopConfig;
  apiKey: string;
  sweModel: string;
  qeModel: string;
  prModel: string;
  maxRounds: number;
  qeOnly: boolean;
  resume: boolean;
  inPlace: boolean;
  allowDirty: boolean;
  commit: boolean;
  raisePr: boolean;
  quiet: boolean;
  baseOverride?: string;
}

type Phase = "implementing" | "verifying" | "fixing" | "finalizing" | "raising-pr" | "done";

interface State {
  storyId: string;
  baseSha: string;
  workdir: string;
  branch?: string;
  sweAgentId?: string;
  prUrl?: string;
  phase: Phase;
  /** Number of QE rounds completed. */
  round: number;
  pendingDefects: Defect[];
}

let activeRun: Run | undefined;
let interrupted = false;

export function installSignalHandlers(): void {
  const handler = () => {
    if (interrupted) process.exit(EXIT.INTERRUPTED);
    interrupted = true;
    console.error("\n[runner] interrupt received, cancelling the active run (press again to force quit)");
    const run = activeRun;
    if (run?.supports("cancel")) void run.cancel();
  };
  process.on("SIGINT", handler);
  process.on("SIGTERM", handler);
}

class StopLoop extends Error {
  constructor(
    readonly code: number,
    message: string,
  ) {
    super(message);
  }
}

type SweAgent = Awaited<ReturnType<typeof Agent.create>>;

export async function runStoryLoop(opts: LoopOptions): Promise<number> {
  const { repoRoot, story, cfg } = opts;
  const runDir = path.join(repoRoot, ".story-loop", "runs", story.id);
  const statePath = path.join(runDir, "state.json");
  const prSkillDir = resolvePrSkillDir();
  await mkdir(runDir, { recursive: true });
  await excludeLocally(repoRoot, ".story-loop/");

  let state = await loadOrInit();
  const ctx = (): PromptCtx => ({
    storyId: story.id,
    storyFile: story.file,
    baseSha: state.baseSha,
    cfg,
    ...(state.branch ? { branch: state.branch } : {}),
    ...(prSkillDir ? { prSkillDir } : {}),
  });
  const save = () => writeFile(statePath, JSON.stringify(state, null, 2));

  let swe: SweAgent | undefined;
  const getSwe = async (): Promise<SweAgent> => {
    if (swe) return swe;
    swe = state.sweAgentId
      ? await Agent.resume(state.sweAgentId, { apiKey: opts.apiKey, local: { cwd: state.workdir } })
      : await Agent.create({
          apiKey: opts.apiKey,
          model: { id: opts.sweModel },
          local: { cwd: state.workdir },
        });
    if (state.sweAgentId !== swe.agentId) {
      state.sweAgentId = swe.agentId;
      await save();
    }
    console.error(`[SWE] agentId=${swe.agentId}`);
    return swe;
  };

  try {
    return await loop();
  } catch (err) {
    if (err instanceof StopLoop) {
      console.error(`[runner] ${err.message}`);
      return err.code;
    }
    throw err;
  } finally {
    if (swe) await swe[Symbol.asyncDispose]();
  }

  // -------------------------------------------------------------------------

  async function loadOrInit(): Promise<State> {
    if (existsSync(statePath)) {
      const prior = JSON.parse(await readFile(statePath, "utf8")) as State;
      // A run that died before any agent existed has nothing to resume; just start it again.
      const neverStarted =
        prior.phase === "implementing" && prior.round === 0 && prior.sweAgentId === undefined;
      if (!opts.resume && !neverStarted) {
        throw new StopLoop(
          EXIT.PREFLIGHT,
          `state already exists at ${statePath}. Use --resume to continue, or delete ${runDir} to start over.`,
        );
      }
      if (!existsSync(prior.workdir)) {
        throw new StopLoop(EXIT.PREFLIGHT, `working directory ${prior.workdir} from the earlier run is gone`);
      }
      return prior;
    }
    if (opts.resume) {
      throw new StopLoop(EXIT.PREFLIGHT, `--resume given but no state at ${statePath}`);
    }

    const ignoreRunner = /^\.story-loop\//;
    if (!opts.inPlace) {
      if (!isClean(repoRoot, ignoreRunner)) {
        throw new StopLoop(
          EXIT.PREFLIGHT,
          "the working tree has uncommitted changes. Worktree mode starts from HEAD, so commit or stash first, or use --in-place.",
        );
      }
      const branch = `story/${story.id}`;
      // Sibling of the repo, not inside it: test runners in the main checkout must not scan it.
      const workdir = path.join(
        path.dirname(repoRoot),
        `${path.basename(repoRoot)}.worktrees`,
        story.id,
      );
      createWorktree(repoRoot, workdir, branch);
      if (!existsSync(path.join(workdir, story.file))) {
        throw new StopLoop(EXIT.PREFLIGHT, `${story.file} is not committed at HEAD, so the worktree cannot see it`);
      }
      return init({ workdir, branch });
    }

    if (!opts.qeOnly && !opts.allowDirty && !isClean(repoRoot, ignoreRunner)) {
      throw new StopLoop(
        EXIT.PREFLIGHT,
        "the working tree has uncommitted changes. Commit them, pass --allow-dirty, or use --qe-only to verify existing work.",
      );
    }
    return init({ workdir: repoRoot });
  }

  async function init(where: { workdir: string; branch?: string }): Promise<State> {
    const s: State = {
      storyId: story.id,
      baseSha: opts.baseOverride ?? headSha(where.workdir),
      workdir: where.workdir,
      ...(where.branch ? { branch: where.branch } : {}),
      phase: opts.qeOnly ? "verifying" : "implementing",
      round: 0,
      pendingDefects: [],
    };
    await writeFile(statePath, JSON.stringify(s, null, 2));
    return s;
  }

  async function loop(): Promise<number> {
    console.error(`[runner] ${story.id} workdir=${state.workdir} base=${state.baseSha.slice(0, 7)} phase=${state.phase}`);

    for (;;) {
      if (interrupted) throw new StopLoop(EXIT.INTERRUPTED, "interrupted; run again with --resume");

      if (state.phase === "implementing") {
        const hadSession = state.sweAgentId !== undefined;
        const agent = await getSwe();
        const prompt = hadSession ? sweContinuePrompt(ctx()) : sweImplementPrompt(ctx());
        await driveSend("SWE:implement", agent, prompt);
        state.phase = "verifying";
        await save();
      }

      if (state.phase === "fixing") {
        if (state.round >= opts.maxRounds) {
          throw new StopLoop(
            EXIT.FAILED,
            `${story.id} still failing after ${state.round} QE rounds. Raise --max-rounds and --resume, or fix by hand and run --qe-only.`,
          );
        }
        const agent = await getSwe();
        if (state.round >= 2) {
          try {
            const sum = await agent.summarize();
            await drive("SWE:summarize", sum);
          } catch (err) {
            console.error(`[SWE] summarize skipped: ${(err as Error).message}`);
          }
        }
        await driveSend(`SWE:fix-${state.round}`, agent, sweFixPrompt(ctx(), state.round, state.pendingDefects));
        state.phase = "verifying";
        await save();
      }

      if (state.phase === "verifying") {
        const round = state.round + 1;
        const staticDefects = await staticChecks(state.workdir, state.baseSha, cfg);
        console.error(`[Static] ${staticDefects.length} violation(s)`);

        const report = await runQe(round, staticDefects);
        state.round = round;
        await writeFile(path.join(runDir, `qe-round-${round}.json`), JSON.stringify(report, null, 2));

        if (report.verdict === "BLOCKED_ON_GATE") {
          await save();
          throw new StopLoop(
            EXIT.GATE,
            `blocked on ${report.gateId ?? "an open decision"}. Record the answer, then run again with --resume.`,
          );
        }

        const blocking = [...staticDefects, ...report.defects].filter((d) => d.severity !== "minor");
        console.error(
          `[QE:round-${round}] verdict=${report.verdict} criteria=${report.criteria.length} blocking=${blocking.length}`,
        );
        const unverifiable = report.criteria.filter((c) => c.status === "unverifiable");
        for (const u of unverifiable) console.error(`  unverifiable: ${u.criterion} (${u.evidence})`);

        if (isEffectivePass(report) && staticDefects.length === 0) {
          state.phase = "finalizing";
          state.pendingDefects = [];
          await save();
        } else {
          state.pendingDefects = [...staticDefects, ...report.defects];
          state.phase = "fixing";
          await save();
          for (const d of blocking) {
            console.error(`  ${d.id} [${d.severity}] ${d.file ?? ""}${d.line ? `:${d.line}` : ""} ${d.observed}`);
          }
          if (round >= opts.maxRounds) {
            throw new StopLoop(
              EXIT.FAILED,
              `${story.id} still failing after ${round} QE rounds. See ${path.join(runDir, `qe-round-${round}.json`)}.`,
            );
          }
          continue;
        }
      }

      if (state.phase === "finalizing") {
        const agent = await getSwe();
        await driveSend("SWE:finalize", agent, sweFinalizePrompt(ctx(), state.round));
        for (const cmd of cfg.finalizeChecks) {
          console.error(`[Finalize] ${cmd}`);
          try {
            execSync(cmd, { cwd: state.workdir, stdio: ["ignore", "inherit", "inherit"] });
          } catch {
            throw new StopLoop(EXIT.FAILED, `finalize check failed: ${cmd}`);
          }
        }
        if (state.branch && opts.commit) {
          const made = commitAll(state.workdir, `${story.id}: implemented and verified (QE round ${state.round})`);
          console.error(made ? `[Git] committed on ${state.branch}` : "[Git] nothing to commit");
        }
        state.phase = opts.raisePr ? "raising-pr" : "done";
        await save();
        if (state.phase === "done") return finish();
      }

      if (state.phase === "raising-pr") {
        if (!opts.raisePr) {
          state.phase = "done";
          await save();
          return finish();
        }
        const report = await runPr();
        await writeFile(path.join(runDir, "pr.json"), JSON.stringify(report, null, 2));
        if (report.status === "failed") {
          throw new StopLoop(
            EXIT.FAILED,
            `QE passed but opening the pull request failed: ${report.error ?? "see pr.json"}`,
          );
        }
        state.prUrl = report.url;
        state.phase = "done";
        await save();
        return finish();
      }

      if (state.phase === "done") return finish();
    }
  }

  async function runQe(round: number, staticDefects: Defect[]): Promise<QeReport> {
    const before = await fingerprint(state.workdir);
    await using qe = await Agent.create({
      apiKey: opts.apiKey,
      model: { id: opts.qeModel },
      local: { cwd: state.workdir },
    });
    console.error(`[QE:round-${round}] agentId=${qe.agentId}`);

    let text = await driveSend(`QE:round-${round}`, qe, qePrompt(ctx(), staticDefects, round));
    let report: QeReport;
    try {
      report = parseQeReport(text);
    } catch (first) {
      console.error(`[QE:round-${round}] report unreadable (${(first as Error).message}); asking once more`);
      text = await driveSend(`QE:round-${round}:reformat`, qe, qeReformatPrompt());
      try {
        report = parseQeReport(text);
      } catch (second) {
        await writeFile(path.join(runDir, `qe-round-${round}.raw.txt`), text);
        throw new StopLoop(EXIT.FAILED, `QE gave no valid report: ${(second as Error).message}`);
      }
    }
    await writeFile(path.join(runDir, `qe-round-${round}.raw.txt`), text);

    const after = await fingerprint(state.workdir);
    if (before.tracked !== after.tracked) {
      throw new StopLoop(
        EXIT.FAILED,
        `QE round ${round} changed tracked files. Its verdict cannot be trusted. Inspect with git diff, undo, and re-run with --resume.`,
      );
    }
    if (before.untracked !== after.untracked) {
      console.error(`[QE:round-${round}] warning: untracked files changed during verification (build output?)`);
    }
    return report;
  }

  async function runPr(): Promise<PrReport> {
    if (!process.env.GH_TOKEN && !process.env.GITHUB_TOKEN) {
      console.error("[PR] warning: GH_TOKEN and GITHUB_TOKEN are unset; the PR agent will look in .env");
    }
    await using pr = await Agent.create({
      apiKey: opts.apiKey,
      model: { id: opts.prModel },
      local: { cwd: state.workdir },
    });
    console.error(`[PR] agentId=${pr.agentId} model=${opts.prModel}`);

    let text = await driveSend("PR:raise", pr, prPrompt(ctx()));
    let report: PrReport;
    try {
      report = parsePrReport(text);
    } catch (first) {
      console.error(`[PR] report unreadable (${(first as Error).message}); asking once more`);
      text = await driveSend("PR:reformat", pr, prReformatPrompt());
      try {
        report = parsePrReport(text);
      } catch (second) {
        await writeFile(path.join(runDir, "pr.raw.txt"), text);
        throw new StopLoop(EXIT.FAILED, `PR agent gave no valid report: ${(second as Error).message}`);
      }
    }
    await writeFile(path.join(runDir, "pr.raw.txt"), text);
    console.error(`[PR] status=${report.status}${report.url ? ` url=${report.url}` : ""}`);
    return report;
  }

  function finish(): number {
    console.error(`[DONE] ${story.id} passed QE in round ${state.round}`);
    if (state.prUrl) console.error(`  pull request: ${state.prUrl}`);
    if (state.branch) {
      console.error(`  review: git diff ${state.baseSha.slice(0, 7)}..${state.branch}`);
      console.error(`  cleanup: git worktree remove ${state.workdir}`);
    }
    return EXIT.PASS;
  }

  async function driveSend(label: string, agent: SweAgent, prompt: string): Promise<string> {
    const run = await agent.send(prompt);
    return drive(label, run);
  }

  async function drive(label: string, run: Run): Promise<string> {
    activeRun = run;
    console.error(`[${label}] run.id=${run.id}`);
    let text = "";
    try {
      for await (const event of run.stream()) {
        if (event.type === "assistant") {
          for (const block of event.message.content) {
            if (block.type === "text") {
              text += block.text;
              if (!opts.quiet) process.stderr.write(block.text);
            }
          }
        } else if (event.type === "summary") {
          console.error(`\n[${label}] summary ${event.status}${event.fallback === true ? " (fallback)" : ""}`);
        }
        // Unknown event types are ignored on purpose: minor SDK releases add new ones.
      }
      const result = await run.wait();
      if (!opts.quiet) process.stderr.write("\n");
      if (interrupted) throw new StopLoop(EXIT.INTERRUPTED, "interrupted; run again with --resume");
      if (result.status === "error") {
        throw new StopLoop(EXIT.FAILED, `${label} run failed mid-flight (run ${result.id})`);
      }
      return text || (result.result ?? "");
    } finally {
      activeRun = undefined;
    }
  }
}
