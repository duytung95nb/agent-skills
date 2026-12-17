import type { StoryLoopConfig } from "./config.js";
import type { Defect } from "./schemas.js";

export interface PromptCtx {
  storyId: string;
  storyFile: string;
  baseSha: string;
  cfg: StoryLoopConfig;
  branch?: string;
  prSkillDir?: string;
}

function bullets(items: string[]): string {
  return items.length ? items.map((i) => `- ${i}`).join("\n") : "- (none configured)";
}

function contextBlock(c: PromptCtx): string {
  const files = ["AGENTS.md (repo root, and any AGENTS.md in a directory you touch)", ...c.cfg.context];
  return `Read before working:\n${bullets(files)}`;
}

export function sweImplementPrompt(c: PromptCtx): string {
  return `You are the software engineer for story ${c.storyId}.

Story file: ${c.storyFile}
${contextBlock(c)}

Implement the story.
- Follow the story's "${c.cfg.sections.prompt}" and "${c.cfg.sections.plan}" sections. Satisfy every "${c.cfg.sections.acceptance}" check.
- Stay inside this story's scope. Leave anything that belongs to another story alone.
- If the story names an open decision, gate, or external dependency, stop and say so. Do not invent its answer in code.
- Write automated tests for the logic you add and run them. Report only behavior the tests show.
${bullets(c.cfg.sweConstraints)}
- Do NOT mark the story Done and do NOT edit status tracking. An independent quality engineer verifies your work first.
- Do not commit. Leave changes in the working tree.

When finished, list what you changed and the exact commands you ran with their results.`;
}

export function sweContinuePrompt(c: PromptCtx): string {
  return `Your previous session on story ${c.storyId} (${c.storyFile}) was interrupted. Check the working tree against the story, finish the implementation, run the tests, and report as before. Do not mark the story Done.`;
}

export function sweFixPrompt(c: PromptCtx, round: number, defects: Defect[]): string {
  return `An independent quality engineer verified story ${c.storyId} (${c.storyFile}) and found problems in round ${round}.

Defects (JSON):
\`\`\`json
${JSON.stringify(defects, null, 2)}
\`\`\`

Fix every blocker and major defect at its root cause. Do not special-case the check that failed. Re-run the repro command for each defect and the full test suite. If you believe a defect is wrong, do not argue in prose only: show the command output that proves it. Do not mark the story Done. Report what you changed and the commands you ran.`;
}

export function sweFinalizePrompt(c: PromptCtx, round: number): string {
  const instructions = c.cfg.finalizeInstructions
    .replaceAll("{{storyFile}}", c.storyFile)
    .replaceAll("{{storyId}}", c.storyId);
  return `The quality engineer passed story ${c.storyId} in round ${round}. Finalize the records now.

${instructions}

Touch only status and documentation records. Do not change product code in this step. Report which files you edited.`;
}

export function qePrompt(c: PromptCtx, staticDefects: Defect[], round: number): string {
  const verify = c.cfg.verifyCommands.length
    ? `Run these commands and record each exit code:\n${bullets(c.cfg.verifyCommands.map((v) => `\`${v}\``))}`
    : "Find the project's test, typecheck, and build commands from its manifest and run the ones relevant to this story.";
  const known = staticDefects.length
    ? `The runner's deterministic checks already found these. Confirm or refute each, and include them in your report if they hold:\n\`\`\`json\n${JSON.stringify(staticDefects, null, 2)}\n\`\`\``
    : "The runner's deterministic checks found nothing.";

  return `You are an independent quality engineer verifying story ${c.storyId}. This is verification round ${round}. You did not write this code and you have no memory of earlier rounds.

Story file: ${c.storyFile}
Base commit of the work: ${c.baseSha}
${contextBlock(c)}

Rules for you:
- Read-only on the repository. Do not edit, create, move, or delete any tracked or untracked source, test, or documentation file. You may run commands that only write to ignored build or cache directories.
- Do not trust the engineer's summary, comments, or notes. Claims count only when you reproduced them.
- Do not spend real money. Automated tests must use fakes or fixtures, not live provider calls.

Procedure:
1. Read the story. Turn every observable check under "${c.cfg.sections.acceptance}" into a numbered criterion. Add every constraint the context files impose on this story.
2. Inspect the change: \`git status\`, \`git diff ${c.baseSha}\`, and every untracked file.
3. ${verify}
4. For each criterion, gather direct evidence: command output or file:line. Mark it pass, fail, or unverifiable. Use unverifiable only when the check needs something this environment lacks (another OS, a physical machine, real credentials). Say what is missing.
5. Check scope: flag work that belongs to a later story, and flag missing tests for logic the story adds.
6. Check that any notes or documentation the engineer wrote describe only behavior you saw.
7. If the work depends on an open decision or gate the story says to stop at, and the engineer guessed its answer, set verdict BLOCKED_ON_GATE and name it in gateId.
${bullets(c.cfg.qeChecks)}

${known}

Severity: blocker = a criterion fails or the change is unsafe; major = wrong or missing behavior that does not fail a listed criterion; minor = style or polish. Every defect needs file and line when one exists, what you observed, what was expected, and a command or steps that reproduce it.

Verdict is PASS only when no criterion failed, no command that should pass exited non-zero, and no blocker or major defect remains.

Finish your reply with exactly one fenced json block and nothing after it, matching:
\`\`\`json
{
  "storyId": "${c.storyId}",
  "verdict": "PASS | FAIL | BLOCKED_ON_GATE",
  "gateId": "only for BLOCKED_ON_GATE",
  "criteria": [{ "criterion": "...", "status": "pass | fail | unverifiable", "evidence": "..." }],
  "checksRun": [{ "command": "...", "exitCode": 0, "summary": "..." }],
  "defects": [{ "id": "DEF-1", "severity": "blocker | major | minor", "source": "...", "file": "...", "line": 1, "observed": "...", "expected": "...", "repro": "..." }]
}
\`\`\``;
}

export function qeReformatPrompt(): string {
  return "Your last reply did not contain a valid report. Reply with only the single fenced json block in the required schema, based on the verification you already did. Do not run anything new.";
}

export function prPrompt(c: PromptCtx): string {
  const skill = c.prSkillDir
    ? `Follow the raise-github-pull-request skill at ${c.prSkillDir}/SKILL.md. Use its scripts (gather-pr-context.sh, git-with-token.sh, gh-with-token.sh). Do not run gh auth login.`
    : `Authenticate with GH_TOKEN or GITHUB_TOKEN (environment or the repo .env / .env.local). Do not run gh auth login. Use gh for GitHub operations. Push with upstream set, then create the pull request. Never force-push, never push the default branch, never merge, never skip hooks, never put the token in a URL or log.`;
  const branch = c.branch ? `Head branch: ${c.branch}` : "Head branch: the current checkout's branch.";

  return `You raise a GitHub pull request for story ${c.storyId} after an independent quality engineer passed it.

Story file: ${c.storyFile}
${branch}
Base commit of the work: ${c.baseSha}
${skill}

The user invoked the SWE/QE story loop, which opens a pull request on QE PASS. That is the request to push and create the PR.

Rules:
- Do not change product code. You may commit leftover story-status edits that belong on this branch, following the skill's commit rules.
- Do not commit .env, credentials, or key files.
- If a pull request is already open for this branch, push if needed and return that URL. Do not open a second one.
- Title and body must cover every commit since the base branch, not only the latest. Mention that QE passed story ${c.storyId}.
- Do not put secrets, tokens, or local absolute paths in the title or body.

Finish your reply with exactly one fenced json block and nothing after it, matching:
\`\`\`json
{
  "status": "created | existing | failed",
  "url": "https://github.com/owner/repo/pull/N",
  "title": "the pull request title",
  "error": "only for failed"
}
\`\`\``;
}

export function prReformatPrompt(): string {
  return "Your last reply did not contain a valid report. Reply with only the single fenced json block with status, url (unless failed), and optional title/error. Do not run anything new.";
}
