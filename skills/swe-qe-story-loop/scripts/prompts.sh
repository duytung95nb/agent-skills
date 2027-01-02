#!/bin/bash
# Prompt builders for SWE, QE, PR, CI, LEARN, and CLOSEOUT. Source after lib.sh.
# Writes a prompt to stdout. Defects JSON is concatenated from a file, never interpolated.

storyloop_bullets() {
  if [ "$#" -eq 0 ]; then
    echo "- (none configured)"
    return
  fi
  local item
  for item in "$@"; do
    printf -- '- %s\n' "$item"
  done
}

storyloop_secret_rule() {
  echo "Do not read, print, copy, or search for API keys, tokens, environment dumps, or .env files. Those values are not part of this task."
}

storyloop_runtime_rules() {
  cat <<'EOF'
Runtime rules:
- Bound every command. Do not start a watcher, a server, or a command that waits for stdin unless the story requires it. Stop servers before you finish.
- Put a timeout on long commands. If a command produces no new output for several minutes, inspect the process, stop it, diagnose the cause, fix it, and retry.
- Do not retry the same failing or hung command in a loop without changing the code or the command.
- If a live or network call hangs, stop it, record the error, fix the request or the wait, and run it again.
EOF
}

storyloop_workdir_header() {
  cat <<EOF
You are a subagent in the user's current Cursor chat session.

Mandatory working directory:
$1

All file, git, test, and shell commands must run in that directory. Do not edit any other checkout.

EOF
  storyloop_runtime_rules
  echo
}

storyloop_skill_dir() {
  (cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
}

storyloop_crew_block() {
  # $1 role (swe, qe, pr, ci, learn, closeout). Prints skill cards, then asset extensions from the asset repo root.
  local asset="${ASSET_ROOT:-${REPO_ROOT:-}}"
  if [ -n "$asset" ]; then
    python3 "$(dirname "${BASH_SOURCE[0]}")/crew.py" card "$(storyloop_skill_dir)" "$1" "$asset"
  else
    python3 "$(dirname "${BASH_SOURCE[0]}")/crew.py" card "$(storyloop_skill_dir)" "$1"
  fi
}

storyloop_agent_block() {
  # $1 config JSON, $2 role (swe, qe, pr, ci, learn, closeout). Prints nothing when the role has no settings.
  python3 "$(dirname "${BASH_SOURCE[0]}")/agents.py" block "$1" "$2"
}

storyloop_context_block() {
  local cfg="$1"
  echo "Read before working:"
  echo "- AGENTS.md (repo root, and any AGENTS.md in a directory you touch)"
  python3 - "$cfg" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
items = cfg.get("context") or []
if not items:
    sys.exit(0)
for i in items:
    print(f"- {i}")
PY
}

storyloop_json_list_bullets() {
  python3 - "$1" "$2" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
key = sys.argv[2]
items = cfg.get(key) or []
if not items:
    print("- (none configured)")
else:
    for i in items:
        print(f"- {i}")
PY
}

storyloop_section_names() {
  storyloop_json_get "$1" "sections.$2"
}

storyloop_swe_unit_test_block() {
  local cfg="$1"
  cat <<'EOF'
- After implementation, run the project's unit tests and do not finish until they pass.
- Find the unit test command from the project (package.json scripts, pyproject.toml, Cargo.toml, go.mod, Makefile, or the test files already in the repo).
- Run that command in the working directory. If dependencies are missing, install them first.
- If any unit test fails, fix the failure and run the tests again.
- Do not finish this step while a unit test that should pass is failing.
- In your report, include the exact unit test command, its exit code, and a short summary of the result. Report only behavior the tests show.
EOF
  python3 - "$cfg" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
cmds = cfg.get("verifyCommands") or []
if not cmds:
    sys.exit(0)
for c in cmds:
    print(f"- Run this configured verify command and do not finish until it exits 0: `{c}`")
PY
}

storyloop_swe_implement_prompt() {
  local workdir="$1" story_id="$2" story_file="$3" cfg="$4"
  local acc prompt plan
  acc="$(storyloop_json_get "$cfg" sections.acceptance)"
  prompt="$(storyloop_json_get "$cfg" sections.prompt)"
  plan="$(storyloop_json_get "$cfg" sections.plan)"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block swe
  storyloop_agent_block "$cfg" swe
  cat <<EOF
You are the software engineer for story ${story_id}.

Story file: ${story_file}
$(storyloop_context_block "$cfg")

Implement the story.
- Follow the story's "${prompt}" and "${plan}" sections. Satisfy every "${acc}" check.
- Stay inside this story's scope. Leave anything that belongs to another story alone.
- If the story names an open decision, gate, or external dependency, stop and say so. Do not invent its answer in code.
- Write unit tests for the logic you add.
$(storyloop_swe_unit_test_block "$cfg")
$(storyloop_json_list_bullets "$cfg" sweConstraints)
- Do NOT mark the story Done and do NOT edit status tracking. An independent quality engineer verifies your work first.
- Do not commit. Leave changes in the working tree.
- $(storyloop_secret_rule)

When finished, list what you changed and the exact commands you ran with their results, including the unit test command and whether it passed.
EOF
}

storyloop_swe_continue_prompt() {
  local workdir="$1" story_id="$2" story_file="$3" cfg="$4"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block swe
  storyloop_agent_block "$cfg" swe
  cat <<EOF
Your previous session on story ${story_id} (${story_file}) was interrupted. Check the working tree against the story, finish the implementation, then run the unit tests and do not finish until they pass. Report as before, including the unit test command, its exit code, and whether it passed. Do not mark the story Done. $(storyloop_secret_rule)
$(storyloop_swe_unit_test_block "$cfg")
EOF
}

storyloop_swe_fix_prompt() {
  local workdir="$1" story_id="$2" story_file="$3" round="$4" defects_file="$5" cfg="$6"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block swe
  storyloop_agent_block "$cfg" swe
  cat <<EOF
An independent quality engineer verified story ${story_id} (${story_file}) and found problems in round ${round}.

Defects (JSON):
\`\`\`json
EOF
  cat "$defects_file"
  cat <<EOF

\`\`\`

Fix every blocker and major defect at its root cause. Do not special-case the check that failed. Re-run the repro command for each defect and the unit tests. Do not finish until the unit tests pass. If you believe a defect is wrong, do not argue in prose only: show the command output that proves it. Do not mark the story Done. Report what you changed and the commands you ran, including the unit test command, its exit code, and whether it passed. $(storyloop_secret_rule)
$(storyloop_swe_unit_test_block "$cfg")
EOF
}

storyloop_swe_ci_fix_prompt() {
  local workdir="$1" story_id="$2" story_file="$3" round="$4" defects_file="$5" cfg="$6" pr_url="$7"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block swe
  storyloop_agent_block "$cfg" swe
  cat <<EOF
Pull request CI failed for story ${story_id} (${story_file}) after CI check round ${round}.
Pull request: ${pr_url}

CI failures (JSON):
\`\`\`json
EOF
  cat "$defects_file"
  cat <<EOF

\`\`\`

Fix every CI failure at its root cause. Do not special-case the check that failed. Re-run the local unit tests and do not finish until they pass. If you believe a failure is unrelated to this story, still fix it when this branch introduced or exposed it; if it is a pre-existing failure on the base branch, show the command output that proves that and fix it only when the pull request cannot go green otherwise. Do not mark the story Done. Do not commit and do not push. Report what you changed and the commands you ran, including the unit test command, its exit code, and whether it passed. $(storyloop_secret_rule)
$(storyloop_swe_unit_test_block "$cfg")
EOF
}

storyloop_closeout_prompt() {
  local workdir="$1" story_id="$2" story_file="$3" cfg="$4" pr_url="$5" verified_sha="$6"
  local story_workdir="$7" story_branch="$8" closeout_skill="$9" pr_skill="${10:-}"
  local merge_method="${11:-squash}" merge_timeout="${12:-1800}" allow_no_checks="${13:-0}"
  local run_dir="${14:-}" qe_report="${15:-}" auto_closeout="${16:-0}"
  local instructions human_confirmed auto_flag auth_line
  instructions="$(storyloop_json_get "$cfg" finalizeInstructions)"
  instructions="${instructions//\{\{storyFile\}\}/$story_file}"
  instructions="${instructions//\{\{storyId\}\}/$story_id}"
  if [ "$auto_closeout" = 1 ]; then
    human_confirmed="false"
    auto_flag="true"
    auth_line="The user requested automatic closeout after QE PASS and CI PASS. Pass --human-confirmed false --auto-closeout true to qualify-pr.sh. Do not invent a human confirmation."
  else
    human_confirmed="true"
    auto_flag="false"
    auth_line="Human confirmation is already recorded. Pass --human-confirmed true --auto-closeout false to qualify-pr.sh. Do not invent any other confirmation."
  fi
  storyloop_workdir_header "$workdir"
  storyloop_crew_block closeout
  storyloop_agent_block "$cfg" closeout
  cat <<EOF
You close out story ${story_id} after QE PASS and CI PASS.

Follow the story-closeout skill at ${closeout_skill}/SKILL.md. Use its scripts. They load the GitHub token themselves and do not print it. Do not run gh auth login.

Asset repository: ${workdir}
Story file: ${story_file}
Implementation pull request: ${pr_url}
Verified commit: ${verified_sha}
Story worktree: ${story_workdir}
Story branch: ${story_branch}
Merge method: ${merge_method}
Merge timeout: ${merge_timeout} seconds
Run evidence: ${run_dir}
QE report: ${qe_report}
Agent communication files for this run live under agents/<role>/<nn>-<slug>/ in the run evidence directory.

The working directory above is the asset repository root. You may also run commands in the story worktree and in the status worktree named by prepare-status-worktree.sh. Do not edit any other checkout.

${auth_line}

Order:
1. Qualify the implementation pull request with qualify-pr.sh. Pass --repo ${workdir} --url ${pr_url} --sha ${verified_sha} --story-id ${story_id} --qe-passed true --ci-passed true --human-confirmed ${human_confirmed} --auto-closeout ${auto_flag} --kind implementation --workdir ${story_workdir} --branch ${story_branch}.
2. Merge it with merge.py. Pass --repo ${workdir} --url ${pr_url} --sha ${verified_sha} --method ${merge_method} --timeout ${merge_timeout}.
3. Clean up the story worktree, local branch, and remote branch with cleanup-worktree.sh. Pass --repo ${workdir} --workdir ${story_workdir} --branch ${story_branch} --merged-sha ${verified_sha}.
4. Create the status worktree with prepare-status-worktree.sh. Pass --repo ${workdir} --story-id ${story_id}. Work only there for document edits.
5. Review story documents against the QE report and these finalize instructions:

${instructions}

Touch only status and documentation records. Do not change product code.
EOF
  python3 - "$cfg" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
cmds = cfg.get("finalizeChecks") or []
if cmds:
    print("Run these finalize checks in the status worktree. Each must exit 0:")
    for c in cmds:
        print(f"- `{c}`")
PY
  cat <<EOF

6. Commit the status documents on story-status/${story_id}. Include [skip ci] in the commit message. Do not put [skip ci] on the implementation branch. Open a pull request into the default branch.
EOF
  if [ -n "$pr_skill" ]; then
    echo "Follow the raise-github-pull-request skill at ${pr_skill}/SKILL.md to open the status pull request. Use its token scripts. The title summarizes the document change."
  else
    echo "Open the status pull request with gh. Load GH_TOKEN from the story-closeout scripts. The title summarizes the document change. Never force-push, never push the default branch, never skip hooks."
  fi
  cat <<EOF
7. Qualify the status pull request with --kind status. Pass the status worktree HEAD as --sha, the status worktree as --workdir, story-status/${story_id} as --branch, --human-confirmed ${human_confirmed}, and --auto-closeout ${auto_flag}. Merge it with merge.py using that same status SHA and --skip-checks. Do not wait for status-PR CI. If merge is blocked by review, required checks, or conflicts, stop and report.
8. Clean up the status worktree, local branch, and remote branch with cleanup-worktree.sh. Pass --repo ${workdir}, the status worktree as --workdir, story-status/${story_id} as --branch, and the status SHA as --merged-sha. Run sync-base.sh --repo ${workdir}.
9. Do not merge a lesson pull request. Do not mark a round-limit story Done.

$(storyloop_secret_rule)
EOF
  if [ "$allow_no_checks" = 1 ]; then
    echo "This repository was declared to have no CI. You may pass --allow-no-checks to merge.py."
  fi
  cat <<EOF

Finish your reply with exactly one fenced json block and nothing after it, matching:
\`\`\`json
{
  "storyId": "${story_id}",
  "status": "done | failed",
  "implementationPrUrl": "${pr_url}",
  "implementationMerged": true,
  "storyWorktreeRemoved": true,
  "statusPrUrl": "https://github.com/owner/repo/pull/N",
  "statusPrMerged": true,
  "statusWorktreeRemoved": true,
  "error": "only for failed"
}
\`\`\`
EOF
}

storyloop_closeout_reformat_prompt() {
  local workdir="$1"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block closeout
  echo "Your last reply did not contain a valid report. Reply with only the single fenced json block in the required closeout schema, based on the closeout you already did. Do not run anything new."
}

storyloop_qe_prompt() {
  local workdir="$1" story_id="$2" story_file="$3" cfg="$4" base_sha="$5" round="$6" static_file="$7"
  local acc
  acc="$(storyloop_json_get "$cfg" sections.acceptance)"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block qe
  storyloop_agent_block "$cfg" qe
  cat <<EOF
You are an independent quality engineer verifying story ${story_id}. This is verification round ${round}. You did not write this code and you have no memory of earlier rounds.

Story file: ${story_file}
Base commit of the work: ${base_sha}
$(storyloop_context_block "$cfg")

Rules for you:
- Read-only on the repository. Do not edit, create, move, or delete any tracked or untracked source, test, or documentation file. You may run commands that only write to ignored build or cache directories.
- Do not trust the engineer's summary, comments, or notes. Claims count only when you reproduced them.
- Do not spend real money. Automated tests must use fakes or fixtures, not live provider calls.
- $(storyloop_secret_rule)

Procedure:
1. Read the story. Turn every observable check under "${acc}" into a numbered criterion. Add every constraint the context files impose on this story.
2. Inspect the change: \`git status\`, \`git diff ${base_sha}\`, and every untracked file.
EOF
  python3 - "$cfg" <<'PY'
import json, sys
cfg = json.load(open(sys.argv[1], encoding="utf-8"))
cmds = cfg.get("verifyCommands") or []
if cmds:
    print("3. Run these commands and record each exit code:")
    for c in cmds:
        print(f"- `{c}`")
else:
    print("3. Find the project's test, typecheck, and build commands from its manifest and run the ones relevant to this story.")
PY
  cat <<EOF
4. For each criterion, gather direct evidence: command output or file:line. Mark it pass, fail, or unverifiable. Use unverifiable only when the check needs something this environment lacks (another OS, a physical machine, real credentials). Say what is missing.
5. Check scope: flag work that belongs to a later story, and flag missing tests for logic the story adds.
6. Check that any notes or documentation the engineer wrote describe only behavior you saw.
7. Do not fail the story only because its status is not Done. Status updates happen after the implementation pull request is merged.
8. If the work depends on an open decision or gate the story says to stop at, and the engineer guessed its answer, set verdict BLOCKED_ON_GATE and name it in gateId.
$(storyloop_json_list_bullets "$cfg" qeChecks)

EOF
  if [ -s "$static_file" ] && [ "$(cat "$static_file")" != "[]" ]; then
    echo "The runner's deterministic checks already found these. Confirm or refute each, and include them in your report if they hold:"
    echo '```json'
    cat "$static_file"
    echo
    echo '```'
  else
    echo "The runner's deterministic checks found nothing."
  fi
  cat <<EOF

Severity: blocker = a criterion fails or the change is unsafe; major = wrong or missing behavior that does not fail a listed criterion; minor = style or polish. Every defect needs file and line when one exists, what you observed, what was expected, and a command or steps that reproduce it.

Verdict is PASS only when no criterion failed, no command that should pass exited non-zero, and no blocker or major defect remains.

Finish your reply with exactly one fenced json block and nothing after it, matching:
\`\`\`json
{
  "storyId": "${story_id}",
  "verdict": "PASS | FAIL | BLOCKED_ON_GATE",
  "gateId": "only for BLOCKED_ON_GATE",
  "criteria": [{ "criterion": "...", "status": "pass | fail | unverifiable", "evidence": "..." }],
  "checksRun": [{ "command": "...", "exitCode": 0, "summary": "..." }],
  "defects": [{ "id": "DEF-1", "severity": "blocker | major | minor", "source": "...", "file": "...", "line": 1, "observed": "...", "expected": "...", "repro": "..." }]
}
\`\`\`
EOF
}

storyloop_qe_reformat_prompt() {
  local workdir="$1"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block qe
  echo "Your last reply did not contain a valid report. Reply with only the single fenced json block in the required schema, based on the verification you already did. Do not run anything new."
}

storyloop_pr_prompt() {
  local workdir="$1" story_id="$2" story_file="$3" base_sha="$4" branch="$5" pr_skill="${6:-}" defects_file="${7:-}" cfg="$8"
  local qe_passed=1
  [ -n "$defects_file" ] && [ -s "$defects_file" ] && qe_passed=0
  storyloop_workdir_header "$workdir"
  storyloop_crew_block pr
  storyloop_agent_block "$cfg" pr
  if [ "$qe_passed" = 1 ]; then
    echo "You raise a GitHub pull request for story ${story_id} after an independent quality engineer passed it."
  else
    echo "You raise a GitHub pull request for story ${story_id} after the SWE/QE loop hit its round limit without a QE PASS."
  fi
  echo
  echo "Story file: ${story_file}"
  if [ -n "$branch" ]; then
    echo "Head branch: ${branch}"
  else
    echo "Head branch: the current checkout's branch."
  fi
  echo "Base commit of the work: ${base_sha}"
  if [ -n "$pr_skill" ]; then
    echo "Follow the raise-github-pull-request skill at ${pr_skill}/SKILL.md. Use its scripts (gather-pr-context.sh, git-with-token.sh, gh-with-token.sh). They load the GitHub token themselves and do not print it. Do not run gh auth login."
  else
    echo "The GitHub token is not in your environment. Use gh with GH_TOKEN loaded from .env or .env.local by a script that does not print it. Do not run gh auth login. Push with upstream set, then create the pull request. Never force-push, never push the default branch, never merge, never skip hooks, never put a token in a URL or log."
  fi
  echo
  if [ "$qe_passed" = 1 ]; then
    echo "The user invoked the SWE/QE story loop, which opens a pull request on QE PASS. That is the request to push and create the PR."
  else
    echo "The user invoked the SWE/QE story loop. QE still has open defects after the last allowed round. Open the pull request anyway with those defects listed. That is the request to push and create the PR."
  fi
  echo
  storyloop_secret_rule
  echo
  echo "Rules:"
  echo "- Do not change product code. Do not edit story status. Status updates happen after this pull request is merged."
  echo "- Do not commit .env, credentials, or key files."
  echo "- If a pull request is already open for this branch, push if needed and return that URL. Do not open a second one."
  echo "- Title and body must cover every commit since the base branch, not only the latest."
  echo "- Title summarizes what the code changes do. Do not put QE status or defects in the title."
  echo "- Do not put secrets, tokens, or local absolute paths in the title or body."
  if [ "$qe_passed" = 1 ]; then
    echo "- Mention that QE passed story ${story_id}."
  else
    echo "- Do NOT mark the story Done and do NOT claim QE passed."
    echo "- The last item in the pull request description MUST be a Remaining QE defects section that lists every item below: id, severity, file/line, observed, expected, and repro. Copy them faithfully. Do not omit, merge, or soften them."
    echo
    echo "Remaining QE defects (JSON):"
    echo '```json'
    cat "$defects_file"
    echo
    echo '```'
  fi
  cat <<EOF

Finish your reply with exactly one fenced json block and nothing after it, matching:
\`\`\`json
{
  "status": "created | existing | failed",
  "url": "https://github.com/owner/repo/pull/N",
  "title": "the pull request title",
  "error": "only for failed"
}
\`\`\`
EOF
}

storyloop_pr_reformat_prompt() {
  local workdir="$1"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block pr
  echo "Your last reply did not contain a valid report. Reply with only the single fenced json block with status, url (unless failed), and optional title/error. Do not run anything new."
}

storyloop_ci_prompt() {
  local workdir="$1" story_id="$2" story_file="$3" pr_url="$4" branch="$5" timeout="$6" cfg="$7" round="$8" pr_skill="${9:-}"
  local head_branch="${branch:-the current checkout branch}"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block ci
  storyloop_agent_block "$cfg" ci
  cat <<EOF
You check GitHub pull request CI for story ${story_id}. This is CI check round ${round}. You did not write this code.

Story file: ${story_file}
Pull request: ${pr_url}
Head branch: ${head_branch}
Wait timeout: ${timeout} seconds

EOF
  if [ -n "$pr_skill" ]; then
    echo "Use the token scripts from the raise-github-pull-request skill at ${pr_skill}. They load GH_TOKEN themselves and do not print it. Prefer \`bash ${pr_skill}/scripts/gh-with-token.sh\` for every gh command. Do not run gh auth login."
  else
    echo "The GitHub token is not in your environment. Use gh with GH_TOKEN loaded from .env or .env.local by a script that does not print it. Do not run gh auth login."
  fi
  cat <<EOF

Rules for you:
- Read-only on the repository. Do not edit, create, move, or delete any tracked or untracked source, test, or documentation file. Do not commit, push, merge, or close the pull request.
- Wait until every CI check on the pull request has finished, or until the timeout. Poll with \`gh pr checks\` and \`gh pr view --json statusCheckRollup,headRefOid,url\`. Sleep between polls. Do not treat a still-running check as a pass.
- $(storyloop_secret_rule)

Procedure:
1. Confirm the pull request URL and head branch.
2. Wait for CI. Record every check name, its latest status, and its URL.
3. A check passes only when its latest conclusion is success, neutral, or skipped. Failure, cancelled, timed out, or action required is a fail.
4. For every failed check, fetch the failed log (\`gh run view --log-failed\` or the check URL) and quote the failing assertion or error. Name the likely cause.
5. Verdict is PASS only when at least one check exists and every check is pass or skipped. If any check failed, or checks never appeared before the timeout, verdict is FAIL.

Finish your reply with exactly one fenced json block and nothing after it, matching:
\`\`\`json
{
  "storyId": "${story_id}",
  "verdict": "PASS | FAIL",
  "prUrl": "${pr_url}",
  "checks": [{ "name": "...", "status": "pass | fail | pending | skipped", "url": "..." }],
  "failures": [{ "name": "...", "conclusion": "...", "logExcerpt": "...", "likelyCause": "...", "file": "optional", "line": 1 }]
}
\`\`\`
EOF
}

storyloop_ci_reformat_prompt() {
  local workdir="$1"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block ci
  echo "Your last reply did not contain a valid report. Reply with only the single fenced json block in the required CI schema, based on the checks you already inspected. Do not run anything new."
}

storyloop_learn_prompt() {
  local workdir="$1" story_id="$2" run_dir="$3" cfg="$4"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block learn
  storyloop_agent_block "$cfg" learn
  cat <<EOF
You extract reusable lessons from the finished story run for ${story_id}.

Evidence directory: ${run_dir}
Read state.json at the evidence root. Agent communication files live under agents/<role>/<nn>-<slug>/, including prompt.txt, reply.txt, report.json, hang reports, and defect snapshots. Older runs may still keep reports at the evidence root. Read the QE reports, CI reports, the pull request report, and any hang reports. Do not invent evidence.

Rules for you:
- Do not edit any file in this step. Return the lesson proposal in your reply.
- Propose at most two lessons per role.
- Each lesson is one reusable rule, with evidence from that run.
- Reject by default: skip one-off defects, duplicates, and vague advice.
- Repo-specific lessons target the asset extension cards under .story-loop.crew/.
- Do not edit the skill repo cards.
- Do not change product code.
- Do not commit on story/${story_id}.
- Do not push or merge the default branch.
- $(storyloop_secret_rule)

role must be shared, swe, qe, pr, ci, learn, or closeout. target must be .story-loop.crew/<role>.md.

Finish your reply with exactly one fenced json block and nothing after it, matching:
\`\`\`json
{
  "storyId": "${story_id}",
  "verdict": "PROPOSE | NONE",
  "lessons": [
    {
      "role": "qe",
      "rule": "one reusable rule",
      "evidence": "what this run showed",
      "target": ".story-loop.crew/qe.md"
    }
  ]
}
\`\`\`

NONE means no lesson pull request. PROPOSE requires at least one lesson. An empty lessons list with NONE is valid.
EOF
}

storyloop_learn_reformat_prompt() {
  local workdir="$1"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block learn
  echo "Your last reply did not contain a valid lesson report. Reply with only the single fenced json block in the required learn schema, based on the run evidence you already read. Do not run anything new. Do not edit files."
}

storyloop_learn_pr_prompt() {
  local workdir="$1" story_id="$2" branch="$3" base_branch="$4" proposal_file="$5" pr_skill="${6:-}" cfg="$7"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block learn
  storyloop_agent_block "$cfg" learn
  cat <<EOF
You open a lesson pull request for story ${story_id}. The accepted lessons have already been appended to .story-loop.crew/ on this branch.

Head branch: ${branch}
Base branch: ${base_branch}
Accepted proposal: ${proposal_file}

EOF
  if [ -n "$pr_skill" ]; then
    echo "Follow the raise-github-pull-request skill at ${pr_skill}/SKILL.md. Use its scripts (gather-pr-context.sh, git-with-token.sh, gh-with-token.sh). They load the GitHub token themselves and do not print it. Do not run gh auth login."
  else
    echo "The GitHub token is not in your environment. Use gh with GH_TOKEN loaded from .env or .env.local by a script that does not print it. Do not run gh auth login. Push with upstream set, then create the pull request."
  fi
  cat <<EOF

The user invoked the SWE/QE story loop, which opens a lesson pull request after a finished feature run. That is the request to push and create the PR.

Rules:
- Edit only .story-loop.crew/ in this worktree, plus the git metadata needed to commit those files.
- Do not change product code, stories, or skill cards in the agent-skills repo.
- Do not commit on story/${story_id}.
- Never force-push, never push the default branch, never merge, never skip hooks, never put a token in a URL or log.
- If a pull request is already open for this branch, push if needed and return that URL. Do not open a second one.
- If the push is rejected because the branch diverged, stop and report the failure. Do not force-push.
- Title and body must cover every commit since the base branch. Say that a person reviews this lesson pull request.
- $(storyloop_secret_rule)

Finish your reply with exactly one fenced json block and nothing after it, matching:
\`\`\`json
{
  "status": "created | existing | failed",
  "url": "https://github.com/owner/repo/pull/N",
  "title": "the pull request title",
  "error": "only for failed"
}
\`\`\`
EOF
}

storyloop_learn_pr_reformat_prompt() {
  local workdir="$1"
  storyloop_workdir_header "$workdir"
  storyloop_crew_block learn
  echo "Your last reply did not contain a valid report. Reply with only the single fenced json block with status, url (unless failed), and optional title/error. Do not run anything new."
}

storyloop_hang_recover_prompt() {
  local workdir="$1" role="$2" hang_file="$3" original_prompt="$4"
  storyloop_workdir_header "$workdir"
  case "$role" in
    QE) storyloop_crew_block qe ;;
    CI) storyloop_crew_block ci ;;
    PR) storyloop_crew_block pr ;;
    LEARN) storyloop_crew_block learn ;;
    CLOSEOUT) storyloop_crew_block closeout ;;
    *) storyloop_crew_block swe ;;
  esac
  cat <<EOF
Your previous run on this step was stopped because it appeared stuck or looping.

Hang report:
\`\`\`json
EOF
  cat "$hang_file"
  cat <<EOF

\`\`\`

The hung process was stopped. Diagnose the cause from the report, the working tree, and any leftover command output. Fix the code, the command, or the wait strategy. Then retry the original task below. Do not repeat the same unbounded command. Do not finish while the original task is still incomplete.
EOF
  case "$role" in
    QE|CI)
      echo "Stay read-only on the repository. You may re-run verification or CI commands with a timeout. Do not edit source, tests, or documentation."
      ;;
    PR)
      echo "Do not change product code. Finish the pull request step after the hang is cleared."
      ;;
    LEARN)
      echo "Stay crew-only. You may edit only .story-loop.crew/ in this worktree. Do not change product code, stories, or skill cards. Do not push or merge the default branch."
      ;;
    CLOSEOUT)
      echo "Continue the closeout skill. Qualify before merging. Do not merge a lesson pull request. Do not invent a human confirmation."
      ;;
    *)
      echo "You may edit the working tree to fix the hang, then finish the original engineer task."
      ;;
  esac
  echo
  storyloop_secret_rule
  echo
  echo "Original task:"
  echo
  cat "$original_prompt"
}
