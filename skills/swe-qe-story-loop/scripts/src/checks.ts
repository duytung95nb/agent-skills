import { readdir, readFile, stat } from "node:fs/promises";
import path from "node:path";
import type { StoryLoopConfig } from "./config.js";
import { changedFiles } from "./git.js";
import type { Defect } from "./schemas.js";

// ---------------------------------------------------------------------------
// Story resolution and preflight (no tokens spent)
// ---------------------------------------------------------------------------

export interface ResolvedStory {
  id: string;
  /** Repo-relative path, forward slashes. */
  file: string;
  markdown: string;
}

export async function resolveStory(
  repoRoot: string,
  arg: string,
  cfg: StoryLoopConfig,
): Promise<ResolvedStory> {
  const idRe = new RegExp(`^(${cfg.storyIdPattern})`);
  let abs = path.resolve(repoRoot, arg);
  let isFile = false;
  try {
    isFile = (await stat(abs)).isFile();
  } catch {
    isFile = false;
  }
  if (!isFile) {
    if (!cfg.storiesDir) {
      throw new Error(`"${arg}" is not a file, and storiesDir is not set in the config to look up ids`);
    }
    const dir = path.resolve(repoRoot, cfg.storiesDir);
    const names = (await readdir(dir)).filter((n) => n.startsWith(`${arg}-`) && n.endsWith(".md"));
    if (names.length !== 1 || !names[0]) {
      throw new Error(`expected exactly one story file starting with "${arg}-" in ${dir}, found ${names.length}`);
    }
    abs = path.join(dir, names[0]);
  }
  const base = path.basename(abs);
  const match = idRe.exec(base);
  if (!match?.[1]) {
    throw new Error(`cannot derive a story id from "${base}" with pattern ${cfg.storyIdPattern}`);
  }
  return {
    id: match[1],
    file: path.relative(repoRoot, abs).split(path.sep).join("/"),
    markdown: await readFile(abs, "utf8"),
  };
}

/** Value of a `| Field | Value |` row in a story's metadata table. */
export function metaRow(markdown: string, field: string): string | undefined {
  for (const line of markdown.split("\n")) {
    const cells = line.split("|").map((c) => c.trim());
    if (cells.length >= 3 && cells[1]?.toLowerCase() === field.toLowerCase()) {
      return cells[2] ?? "";
    }
  }
  return undefined;
}

export function section(markdown: string, heading: string): string | undefined {
  const lines = markdown.split("\n");
  const start = lines.findIndex((l) => new RegExp(`^##\\s+${escapeRe(heading)}\\s*$`, "i").test(l));
  if (start < 0) return undefined;
  const rest = lines.slice(start + 1);
  const end = rest.findIndex((l) => /^##\s/.test(l));
  return (end < 0 ? rest : rest.slice(0, end)).join("\n").trim();
}

function escapeRe(s: string): string {
  return s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}

const EMPTY = new Set(["", "-", "—", "–", "none", "n/a"]);

export async function preflight(
  repoRoot: string,
  story: ResolvedStory,
  cfg: StoryLoopConfig,
): Promise<string[]> {
  const problems: string[] = [];
  if (!section(story.markdown, cfg.sections.acceptance)) {
    problems.push(`story has no "## ${cfg.sections.acceptance}" section, so QE has no checklist`);
  }
  const pf = cfg.preflight;
  if (!pf) return problems;

  const status = metaRow(story.markdown, pf.statusField);
  if (pf.allowedStatuses.length > 0 && !pf.allowedStatuses.includes(status ?? "")) {
    problems.push(`status is "${status ?? "missing"}"; allowed: ${pf.allowedStatuses.join(", ")}`);
  }
  if (pf.gateField) {
    const gate = metaRow(story.markdown, pf.gateField);
    if (gate !== undefined && !EMPTY.has(gate.toLowerCase())) {
      problems.push(`${pf.gateField} is "${gate}": stop at the gate instead of inventing its answer`);
    }
  }
  if (pf.codingField) {
    const coding = metaRow(story.markdown, pf.codingField);
    if (coding !== undefined && /^none\b/i.test(coding)) {
      problems.push(`${pf.codingField} is "${coding}": this story needs no code`);
    }
  }
  if (pf.dependsOnField && pf.indexFile) {
    const deps = metaRow(story.markdown, pf.dependsOnField) ?? "";
    const ids = deps.match(new RegExp(cfg.storyIdPattern, "g")) ?? [];
    const index = await readFile(path.resolve(repoRoot, pf.indexFile), "utf8");
    for (const dep of ids) {
      const status = statusInIndex(index, dep, pf.knownStatuses);
      if (!status || !pf.doneStatuses.includes(status)) {
        problems.push(`dependency ${dep} is "${status ?? "not found in index"}", not ${pf.doneStatuses.join("/")}`);
      }
    }
  }
  return problems;
}

function statusInIndex(index: string, id: string, known: string[]): string | undefined {
  for (const line of index.split("\n")) {
    if (!line.startsWith("|") || !line.includes(id)) continue;
    const cells = line.split("|").map((c) => c.trim());
    // The row for the story itself mentions the id in its link cell.
    if (!cells.some((c) => c.includes(`[${id}]`))) continue;
    const hit = cells.find((c) => known.includes(c));
    if (hit) return hit;
  }
  return undefined;
}

// ---------------------------------------------------------------------------
// Deterministic static checks (run before every QE round)
// ---------------------------------------------------------------------------

const SECRET_PATTERNS: { id: string; re: RegExp; message: string }[] = [
  { id: "secret-anthropic", re: /sk-ant-[A-Za-z0-9_-]{20,}/, message: "Anthropic-style API key" },
  { id: "secret-openai", re: /\bsk-(?!ant-)(?:proj-)?[A-Za-z0-9_-]{32,}/, message: "OpenAI-style API key" },
  { id: "secret-cursor", re: /\bcursor_[A-Za-z0-9]{24,}/, message: "Cursor API key" },
  { id: "secret-aws", re: /\bAKIA[0-9A-Z]{16}\b/, message: "AWS access key id" },
  { id: "secret-private-key", re: /-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----/, message: "private key block" },
];
const SECRET_PATHS = /(^|\/)\.env(\.(?!example$).*)?$|\.pem$/;
const MAX_SCAN_BYTES = 1024 * 1024;

export async function staticChecks(
  cwd: string,
  baseSha: string,
  cfg: StoryLoopConfig,
): Promise<Defect[]> {
  const defects: Defect[] = [];
  const files = changedFiles(cwd, baseSha).filter((f) => !f.startsWith(".story-loop/"));
  let n = 0;
  const add = (d: Omit<Defect, "id" | "source">) =>
    defects.push({ id: `STATIC-${++n}`, source: "static check", ...d });

  if (files.length === 0) {
    add({
      severity: "blocker",
      observed: `no changes since ${baseSha.slice(0, 7)}`,
      expected: "the story's implementation exists in the working tree",
      repro: `git diff ${baseSha.slice(0, 7)}`,
    });
    return defects;
  }

  const rules = cfg.forbiddenContent.map((r) => ({
    ...r,
    re: new RegExp(r.pattern),
    include: r.pathPattern ? new RegExp(r.pathPattern) : undefined,
    exclude: r.excludePathPattern ? new RegExp(r.excludePathPattern) : undefined,
  }));

  for (const rel of files) {
    if (cfg.secretScan && SECRET_PATHS.test(rel)) {
      add({
        severity: "blocker",
        file: rel,
        observed: "secret-bearing file is part of the change",
        expected: "env files and key files stay out of the change",
        repro: `git status -- ${rel}`,
      });
    }
    const abs = path.join(cwd, rel);
    let info;
    try {
      info = await stat(abs);
    } catch {
      continue;
    }
    if (!info.isFile() || info.size > MAX_SCAN_BYTES) continue;
    const buf = await readFile(abs);
    if (buf.includes(0)) continue; // binary
    const lines = buf.toString("utf8").split("\n");

    for (let i = 0; i < lines.length; i++) {
      const text = lines[i] ?? "";
      if (cfg.secretScan) {
        for (const s of SECRET_PATTERNS) {
          if (s.re.test(text)) {
            add({
              severity: "blocker",
              file: rel,
              line: i + 1,
              observed: `${s.message} in changed file`,
              expected: "no credentials in the change",
              repro: `rg -n "${s.re.source}" ${rel}`,
            });
          }
        }
      }
      for (const r of rules) {
        if (r.include && !r.include.test(rel)) continue;
        if (r.exclude?.test(rel)) continue;
        if (r.re.test(text)) {
          add({
            severity: "blocker",
            file: rel,
            line: i + 1,
            observed: `rule ${r.id} matched: ${text.trim().slice(0, 160)}`,
            expected: r.message,
            repro: `rg -n "${r.pattern}" ${rel}`,
          });
        }
      }
    }
  }
  return defects;
}
