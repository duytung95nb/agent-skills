import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync } from "node:fs";
import { appendFile, mkdir, readFile } from "node:fs/promises";
import path from "node:path";

export function git(cwd: string, args: string[]): string {
  return execFileSync("git", args, {
    cwd,
    encoding: "utf8",
    maxBuffer: 256 * 1024 * 1024,
    stdio: ["ignore", "pipe", "pipe"],
  });
}

export function repoRootOf(cwd: string): string {
  return git(cwd, ["rev-parse", "--show-toplevel"]).trim();
}

export function headSha(cwd: string): string {
  return git(cwd, ["rev-parse", "HEAD"]).trim();
}

export function isClean(cwd: string, ignoreRegex?: RegExp): boolean {
  const lines = git(cwd, ["status", "--porcelain"]).split("\n").filter(Boolean);
  return lines.every((l) => ignoreRegex?.test(l.slice(3)) ?? false);
}

/** Keep runner state out of `git status` without touching the repo's tracked .gitignore. */
export async function excludeLocally(repoRoot: string, entry: string): Promise<void> {
  const gitDir = path.resolve(repoRoot, git(repoRoot, ["rev-parse", "--git-common-dir"]).trim());
  const excludeFile = path.join(gitDir, "info", "exclude");
  await mkdir(path.dirname(excludeFile), { recursive: true });
  const current = existsSync(excludeFile) ? await readFile(excludeFile, "utf8") : "";
  if (!current.split("\n").includes(entry)) {
    await appendFile(excludeFile, `${current.endsWith("\n") || current === "" ? "" : "\n"}${entry}\n`);
  }
}

export function branchExists(repoRoot: string, branch: string): boolean {
  try {
    git(repoRoot, ["rev-parse", "--verify", "--quiet", `refs/heads/${branch}`]);
    return true;
  } catch {
    return false;
  }
}

export function createWorktree(repoRoot: string, worktreePath: string, branch: string): void {
  if (existsSync(worktreePath)) return;
  if (branchExists(repoRoot, branch)) {
    git(repoRoot, ["worktree", "add", worktreePath, branch]);
  } else {
    git(repoRoot, ["worktree", "add", "-b", branch, worktreePath, "HEAD"]);
  }
}

export function commitAll(cwd: string, message: string): boolean {
  git(cwd, ["add", "-A"]);
  if (git(cwd, ["status", "--porcelain"]).trim() === "") return false;
  git(cwd, ["commit", "-m", message]);
  return true;
}

export interface Fingerprint {
  /** Hash of HEAD plus every tracked change, staged or not. */
  tracked: string;
  /** Hash of the paths and contents of untracked, non-ignored files. */
  untracked: string;
}

function sha(input: string | Buffer): string {
  return createHash("sha256").update(input).digest("hex");
}

export async function fingerprint(cwd: string): Promise<Fingerprint> {
  const tracked = sha(`${headSha(cwd)}\n${git(cwd, ["diff", "HEAD"])}`);
  const untrackedPaths = git(cwd, ["ls-files", "-o", "--exclude-standard", "-z"])
    .split("\0")
    .filter(Boolean)
    .sort();
  const h = createHash("sha256");
  for (const rel of untrackedPaths) {
    h.update(rel);
    try {
      h.update(await readFile(path.join(cwd, rel)));
    } catch {
      h.update("<unreadable>");
    }
  }
  return { tracked, untracked: h.digest("hex") };
}

/** Repo-relative paths changed since `baseSha`, including untracked files. */
export function changedFiles(cwd: string, baseSha: string): string[] {
  const tracked = git(cwd, ["diff", "--name-only", "--diff-filter=ACMR", baseSha, "-z"])
    .split("\0")
    .filter(Boolean);
  const untracked = git(cwd, ["ls-files", "-o", "--exclude-standard", "-z"])
    .split("\0")
    .filter(Boolean);
  return [...new Set([...tracked, ...untracked])].sort();
}
