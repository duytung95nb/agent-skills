import { existsSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { homedir } from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { z } from "zod";

const ForbiddenRuleSchema = z.object({
  id: z.string(),
  /** Regex (JS syntax) tested against each line of every changed text file. */
  pattern: z.string(),
  message: z.string(),
  /** Only files whose repo-relative path matches this regex are scanned. */
  pathPattern: z.string().optional(),
  /** Files whose repo-relative path matches this regex are skipped. */
  excludePathPattern: z.string().optional(),
}).strict();
export type ForbiddenRule = z.infer<typeof ForbiddenRuleSchema>;

export const ConfigSchema = z.object({
  /** Directory holding story files, used when the CLI argument is an id like US-07. */
  storiesDir: z.string().optional(),
  /** Regex that extracts a story id from a file name or a dependency cell. */
  storyIdPattern: z.string().default("[A-Z]{1,6}-\\d+"),
  /** Files both agents must read before working (standing constraints, definition of done, ...). */
  context: z.array(z.string()).default([]),
  /** Story headings the prompts refer to. */
  sections: z
    .object({
      acceptance: z.string().default("Done when"),
      prompt: z.string().default("Coding prompt"),
      plan: z.string().default("Coding plan"),
    })
    .default({ acceptance: "Done when", prompt: "Coding prompt", plan: "Coding plan" }),
  /** Optional gate on the story's metadata table before any tokens are spent. */
  preflight: z
    .object({
      statusField: z.string().default("Status"),
      allowedStatuses: z.array(z.string()).default([]),
      /** Row that must be empty or a dash. Anything else is an open gate. */
      gateField: z.string().optional(),
      /** Row whose value starts with "None" when the story needs no code. */
      codingField: z.string().optional(),
      /** Row listing dependency ids. Each must be a finished status in the index. */
      dependsOnField: z.string().optional(),
      /** Markdown file with a table row per story, used to look up dependency status. */
      indexFile: z.string().optional(),
      doneStatuses: z.array(z.string()).default(["Done"]),
      knownStatuses: z
        .array(z.string())
        .default(["Not started", "Ready", "In progress", "Blocked", "Done"]),
    })
    .strict()
    .optional(),
  /** Commands the QE must run and report exit codes for. */
  verifyCommands: z.array(z.string()).default([]),
  /** Extra checks the QE performs, one sentence each. */
  qeChecks: z.array(z.string()).default([]),
  /** Extra constraints the SWE must follow, one sentence each. */
  sweConstraints: z.array(z.string()).default([]),
  /** What the SWE does after the QE passes (status updates, notes). Placeholders: {{storyFile}}, {{storyId}}. */
  finalizeInstructions: z.string().default(
    "Set the story status to Done in {{storyFile}}, and update every other place that records that status. Do not change scope.",
  ),
  /** Commands that must exit 0 after finalize (for example an index consistency script). */
  finalizeChecks: z.array(z.string()).default([]),
  /** Regex rules scanned over changed files by the deterministic static check. */
  forbiddenContent: z.array(ForbiddenRuleSchema).default([]),
  /** Built-in secret patterns and .env / key-file detection. */
  secretScan: z.boolean().default(true),
  /** Environment variables removed before any agent starts, so tests cannot spend real money. */
  scrubEnv: z.array(z.string()).default(["ANTHROPIC_API_KEY", "OPENAI_API_KEY"]),
  maxRounds: z.number().int().positive().default(3),
}).strict();
export type StoryLoopConfig = z.infer<typeof ConfigSchema>;

export async function loadConfig(repoRoot: string, explicitPath?: string): Promise<StoryLoopConfig> {
  const file = explicitPath ?? path.join(repoRoot, ".story-loop.json");
  let raw: string;
  try {
    raw = await readFile(file, "utf8");
  } catch (err) {
    if (!explicitPath && (err as NodeJS.ErrnoException).code === "ENOENT") {
      return ConfigSchema.parse({});
    }
    throw new Error(`cannot read config ${file}: ${(err as Error).message}`);
  }
  try {
    return ConfigSchema.parse(JSON.parse(raw));
  } catch (err) {
    throw new Error(`invalid config ${file}: ${(err as Error).message}`);
  }
}

/** raise-github-pull-request skill directory, if this checkout or an install has it. */
export function resolvePrSkillDir(): string | undefined {
  const here = path.dirname(fileURLToPath(import.meta.url));
  const candidates = [
    process.env.STORY_LOOP_PR_SKILL_DIR,
    path.resolve(here, "../../../raise-github-pull-request"),
    path.join(homedir(), ".cursor/skills/raise-github-pull-request"),
    path.join(homedir(), ".agents/skills/raise-github-pull-request"),
    path.join(homedir(), ".claude/skills/raise-github-pull-request"),
  ].filter((dir): dir is string => Boolean(dir));
  return candidates.find((dir) => existsSync(path.join(dir, "SKILL.md")));
}
