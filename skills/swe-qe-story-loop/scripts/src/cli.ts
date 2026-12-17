import path from "node:path";
import { parseArgs } from "node:util";
import { Cursor, CursorAgentError } from "@cursor/sdk";
import { preflight, resolveStory } from "./checks.js";
import { loadConfig, resolvePrSkillDir } from "./config.js";
import { repoRootOf } from "./git.js";
import { EXIT, installSignalHandlers, runStoryLoop } from "./orchestrator.js";
import { prPrompt, qePrompt, sweImplementPrompt } from "./prompts.js";

const HELP = `Usage: run-story-loop.sh <story-file-or-id> [options]

Runs a software-engineer agent, then a fresh quality-engineer agent, and feeds
QE defects back to the same engineer until QE passes or the round limit is hit.
On PASS, a third agent opens a GitHub pull request. Run it from inside the
repository that holds the story.

Options:
  --max-rounds <n>      QE rounds before giving up (default: config or 3)
  --model <id>          Model for SWE and QE (does not change the PR agent)
  --swe-model <id>      Engineer model (default: grok-4.7-high, else --model or $STORY_LOOP_MODEL)
  --qe-model <id>       Quality-engineer model (default: cursor-grok-4.6-high, else --model or $STORY_LOOP_MODEL)
  --pr-model <id>       Pull-request agent model (default: gemini-3-flash or $STORY_LOOP_PR_MODEL)
  --qe-only             Skip implementation; verify the current work, fix on failure
  --resume              Continue an interrupted or stopped run from .story-loop state
  --in-place            Work in this checkout instead of a git worktree
  --allow-dirty         With --in-place, start from a dirty tree
  --base <sha>          Diff base for QE (default: HEAD when the run starts)
  --no-commit           Do not commit the result on the story branch (worktree mode)
  --no-pr               Skip opening a pull request after QE passes
  --allow-paid-providers  Keep provider API keys in the environment (default: scrubbed)
  --config <path>       Config file (default: <repo>/.story-loop.json)
  --dry-run             Resolve the story, run preflight, print the prompts, call nothing
  --list-models         Print model ids available to your key and exit
  --quiet               Do not stream agent text
  -h, --help

Exit codes: 0 passed (and PR opened unless --no-pr), 1 startup/config error,
2 run failed, rounds exhausted, or PR failed, 3 blocked on a gate,
4 preflight refused, 130 interrupted.
`;

async function main(): Promise<number> {
  const { values, positionals } = parseArgs({
    allowPositionals: true,
    options: {
      "max-rounds": { type: "string" },
      model: { type: "string" },
      "swe-model": { type: "string" },
      "qe-model": { type: "string" },
      "pr-model": { type: "string" },
      "qe-only": { type: "boolean", default: false },
      resume: { type: "boolean", default: false },
      "in-place": { type: "boolean", default: false },
      "allow-dirty": { type: "boolean", default: false },
      base: { type: "string" },
      "no-commit": { type: "boolean", default: false },
      "no-pr": { type: "boolean", default: false },
      "allow-paid-providers": { type: "boolean", default: false },
      config: { type: "string" },
      "dry-run": { type: "boolean", default: false },
      "list-models": { type: "boolean", default: false },
      quiet: { type: "boolean", default: false },
      help: { type: "boolean", short: "h", default: false },
    },
  });

  if (values.help) {
    process.stdout.write(HELP);
    return EXIT.PASS;
  }

  const apiKey = process.env.CURSOR_API_KEY;
  if (values["list-models"]) {
    if (!apiKey) throw new Error("CURSOR_API_KEY is not set");
    const models = await Cursor.models.list({ apiKey });
    process.stdout.write(`${JSON.stringify(models, null, 2)}\n`);
    return EXIT.PASS;
  }

  const storyArg = positionals[0];
  if (!storyArg) {
    process.stderr.write(HELP);
    return EXIT.STARTUP;
  }

  const repoRoot = repoRootOf(process.cwd());
  const cfg = await loadConfig(
    repoRoot,
    values.config ? path.resolve(values.config) : undefined,
  );
  const story = await resolveStory(repoRoot, storyArg, cfg);

  const problems = await preflight(repoRoot, story, cfg);
  if (problems.length > 0) {
    console.error(`[Preflight] ${story.id} refused:`);
    for (const p of problems) console.error(`  - ${p}`);
    if (!values["dry-run"]) return EXIT.PREFLIGHT;
  } else {
    console.error(`[Preflight] ${story.id} ok (${story.file})`);
  }

  const maxRounds = values["max-rounds"]
    ? Number.parseInt(values["max-rounds"], 10)
    : cfg.maxRounds;
  if (!Number.isInteger(maxRounds) || maxRounds < 1)
    throw new Error("--max-rounds must be a positive integer");

  if (values["dry-run"]) {
    const prSkillDir = resolvePrSkillDir();
    const ctx = {
      storyId: story.id,
      storyFile: story.file,
      baseSha: "<base-sha>",
      cfg,
      branch: `story/${story.id}`,
      ...(prSkillDir ? { prSkillDir } : {}),
    };
    process.stdout.write(
      `=== SWE implement prompt ===\n${sweImplementPrompt(ctx)}\n\n`,
    );
    process.stdout.write(
      `=== QE prompt (round 1) ===\n${qePrompt(ctx, [], 1)}\n\n`,
    );
    process.stdout.write(`=== PR prompt (after QE PASS) ===\n${prPrompt(ctx)}\n`);
    return problems.length > 0 ? EXIT.PREFLIGHT : EXIT.PASS;
  }

  if (!apiKey) throw new Error("CURSOR_API_KEY is not set");
  if (!values["allow-paid-providers"]) {
    for (const name of cfg.scrubEnv) delete process.env[name];
  }

  const sharedModel = values.model ?? process.env.STORY_LOOP_MODEL;
  installSignalHandlers();
  return runStoryLoop({
    repoRoot,
    story,
    cfg,
    apiKey,
    sweModel: values["swe-model"] ?? sharedModel ?? "grok-4.7-high",
    qeModel: values["qe-model"] ?? sharedModel ?? "cursor-grok-4.6-high",
    prModel: values["pr-model"] ?? process.env.STORY_LOOP_PR_MODEL ?? "gemini-3-flash",
    maxRounds,
    qeOnly: values["qe-only"],
    resume: values.resume,
    inPlace: values["in-place"],
    allowDirty: values["allow-dirty"],
    commit: !values["no-commit"],
    raisePr: !values["no-pr"],
    quiet: values.quiet,
    ...(values.base ? { baseOverride: values.base } : {}),
  });
}

main().then(
  (code) => process.exit(code),
  (err: unknown) => {
    if (err instanceof CursorAgentError) {
      // The run never started: auth, config, or network.
      console.error(
        `startup failed: ${err.message} (retryable=${err.isRetryable})`,
      );
    } else {
      console.error(`error: ${(err as Error).message}`);
    }
    process.exit(EXIT.STARTUP);
  },
);
