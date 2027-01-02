# Agent Skills

A collection of skills for AI coding agents. Skills are packaged instructions and scripts that extend agent capabilities.

Skills follow the [Agent Skills](https://agentskills.io/) format.

[![skills.sh](https://skills.sh/b/vercel-labs/agent-skills)](https://skills.sh/vercel-labs/agent-skills)

## Available Skills

### vercel-optimize

Audits a Vercel project for cost, performance, reliability, caching, function usage, and billing opportunities. It collects Vercel metrics first, then investigates only the routes and files those metrics point to.

**Use when:**

- Optimizing a deployed Vercel project
- Reducing Vercel costs or function usage
- Investigating slow or expensive routes
- Finding caching, ISR, middleware, image, or build-minute issues
- Producing a ranked cost and performance report

### react-best-practices

React and Next.js performance optimization guidelines from Vercel Engineering. Contains 40+ rules across 8 categories, prioritized by impact.

**Use when:**

- Writing new React components or Next.js pages
- Implementing data fetching (client or server-side)
- Reviewing code for performance issues
- Optimizing bundle size or load times

**Categories covered:**

- Eliminating waterfalls (Critical)
- Bundle size optimization (Critical)
- Server-side performance (High)
- Client-side data fetching (Medium-High)
- Re-render optimization (Medium)
- Rendering performance (Medium)
- JavaScript micro-optimizations (Low-Medium)

### web-design-guidelines

Review UI code for compliance with web interface best practices. Audits your code for 100+ rules covering accessibility, performance, and UX.

**Use when:**

- "Review my UI"
- "Check accessibility"
- "Audit design"
- "Review UX"
- "Check my site against best practices"

**Categories covered:**

- Accessibility (aria-labels, semantic HTML, keyboard handlers)
- Focus States (visible focus, focus-visible patterns)
- Forms (autocomplete, validation, error handling)
- Animation (prefers-reduced-motion, compositor-friendly transforms)
- Typography (curly quotes, ellipsis, tabular-nums)
- Images (dimensions, lazy loading, alt text)
- Performance (virtualization, layout thrashing, preconnect)
- Navigation & State (URL reflects state, deep-linking)
- Dark Mode & Theming (color-scheme, theme-color meta)
- Touch & Interaction (touch-action, tap-highlight)
- Locale & i18n (Intl.DateTimeFormat, Intl.NumberFormat)

### writing-guidelines

Review docs and prose for compliance with the Vercel writing handbook. Audits your pages for 80+ rules covering voice, structure, content types, code samples, typography, and AI workflow.

**Use when:**

- "Review my docs"
- "Check writing style"
- "Audit prose"
- "Review docs voice and tone"
- "Check this page against the writing handbook"

**Categories covered:**

- Planning (content plan, content type, user-shaped titles)
- Voice & tone (active voice, direct address, banned words like `easy`/`simple`/`quick`)
- Tone by content type (tutorial, how-to, reference, conceptual, troubleshooting)
- Headings & structure (sentence case, descriptive subheadings, TL;DR opens)
- Lists (when to use, bold/description format)
- Code (language tags, TypeScript first, `<Steps/>`, 80-col / 25-line limits)
- Placeholders, units, & numbers (`snake_case` text, count-up numbers, `64 KB`/`200 ms`)
- Typography (no em dashes as punctuation, curly quotes, ellipsis character, non-breaking spaces)
- Source formatting (no hard-wrap, no `---` rules, blank line discipline)
- Pricing & money pages (tables, uncompromising detail)
- AI workflow (accountability, enterprise models, plan first, disclose AI use)
- Review (PR description discipline, author accountability)

### react-native-guidelines

React Native best practices optimized for AI agents. Contains 16 rules across 7 sections covering performance, architecture, and platform-specific patterns.

**Use when:**

- Building React Native or Expo apps
- Optimizing mobile performance
- Implementing animations or gestures
- Working with native modules or platform APIs

**Categories covered:**

- Performance (Critical) - FlashList, memoization, heavy computation
- Layout (High) - flex patterns, safe areas, keyboard handling
- Animation (High) - Reanimated, gesture handling
- Images (Medium) - expo-image, caching, lazy loading
- State Management (Medium) - Zustand patterns, React Compiler
- Architecture (Medium) - monorepo structure, imports
- Platform (Medium) - iOS/Android specific patterns

### react-view-transitions

Implement smooth, native-feeling animations using React's View Transition API. Covers the `<ViewTransition>` component, `addTransitionType`, transition types, and Next.js integration including the `transitionTypes` prop on `next/link`.

**Use when:**

- Adding page transitions or route animations
- Animating enter/exit of components
- Creating shared element transitions (list-to-detail morphing)
- Implementing directional (forward/back) navigation animations
- Integrating view transitions in Next.js App Router
- Animating list reorder or Suspense fallback reveals

**Topics covered:**

- `<ViewTransition>` component (enter, exit, update, share triggers)
- `addTransitionType` for directional/context-specific animations
- View Transition Classes and CSS pseudo-elements
- Shared element transitions with the `name` prop
- JavaScript animations via Web Animations API
- Next.js `transitionTypes` prop on `next/link`
- Ready-to-use CSS animation recipes (fade, slide, scale, flip)
- Accessibility (`prefers-reduced-motion`)

### composition-patterns

React composition patterns that scale. Helps avoid boolean prop proliferation through compound components, state lifting, and internal composition.

**Use when:**

- Refactoring components with many boolean props
- Building reusable component libraries
- Designing flexible APIs
- Reviewing component architecture

**Patterns covered:**

- Extracting compound components
- Lifting state to reduce props
- Composing internals for flexibility
- Avoiding prop drilling

### swe-qe-story-loop

Implement a user story with a software-engineer agent, verify it with a fresh quality-engineer agent, loop defects back until QE passes, then open a GitHub pull request with a dedicated agent (`gemini-3-flash`), check CI with a dedicated agent, and fix CI failures. After QE PASS and CI PASS, wait for a human to confirm the merge, or start closeout immediately when the user asked to close out automatically, then start a closeout agent that follows `story-closeout`. If QE still fails at the round limit, the PR is opened anyway with remaining defects listed, CI is still checked, and the PR is not merged. After a finished feature run, a lesson agent may propose reusable crew lessons and open a separate pull request into the default branch. Bash driver; the parent Cursor chat starts each agent with the Task tool.

**Use when:**

- "Implement US-07 and have QE verify it"
- "Run the SWE/QE loop on this story"
- "Verify this story's implementation, then fix what fails"

**Features:**

- Preflight on story status, open gates, "needs no code", and unfinished dependencies before spending tokens
- Isolated git worktree on `story/<id>`, so your editor checkout stays untouched
- Fresh read-only QE agent each round that returns a validated JSON report; QE edits to tracked files fail the round
- Deterministic static checks for secrets and project-specific forbidden patterns
- Same SWE session fixes defects; resumable after Ctrl-C, a gate, or the round limit
- SWE writes unit tests and does not finish implementation or a fix until those tests pass
- Running Task agents are checked on an interval; a hung or looping command is stopped, the same agent fixes the cause, and the step is retried
- After QE PASS, a new PR agent pushes the story branch and opens a GitHub pull request (`--no-pr` to skip)
- After the round limit without a pass, skip Done status and open a PR that lists remaining defects
- After the PR, a new CI agent waits until every check finishes; CI failures go back to SWE, then the PR is updated and CI is checked again
- After QE PASS and CI PASS, stops and asks a human to confirm merge; after `--resume --confirm-merge`, a CLOSEOUT agent merges the implementation PR, updates story status on a separate PR, and cleans up both worktrees and their local and remote branches (`--no-merge` to stop after CI is green). `--auto-closeout` starts that CLOSEOUT agent as soon as QE and CI pass
- Repo rules live in `.story-loop.json` (example included for a docs-driven Electron project)
- The crew roster (`crew/roster.yaml`) sets each role's model, session, and write policy; `.story-loop.roster.yaml` can overlay models for one repo; an optional `.story-loop.agents.yaml` can add persona, instructions, extra context, or skills
- Asset repos may extend every crew card from committed `.story-loop.crew/` files; after a finished run, LEARN can open a lesson pull request into the default branch (`--no-learn` to skip)

**Requires:** Python 3 and `GH_TOKEN` when opening a PR. Install `story-closeout` and `raise-github-pull-request` next to this skill. Each run spends Cursor usage; use `--dry-run` first.

### story-closeout

Merge a qualified story implementation pull request, clean up the story worktree and its local and remote branches, update story status in the asset repository on a separate pull request, then merge that status pull request and clean up its worktree and branches.

**Use when:**
- The SWE/QE story loop has QE PASS and CI PASS and a human confirmed the merge
- The user asked to close out automatically after QE PASS and CI PASS
- "Close out US-07"
- "Merge the story PR and mark it Done"
- "Clean up the story worktree after merge"

**Features:**
- Qualify refuses a round-limit PR, a dirty worktree, a missing closeout authorization, or a head SHA QE did not verify
- `--auto-closeout` authorizes qualify when the user asked to close out automatically after QE and CI pass
- Merge waits for checks and mergeability, uses `--match-head-commit`, and never uses `--admin`
- Status updates happen on `story-status/<id>` after the implementation PR is merged; the status commit uses `[skip ci]` and the status merge uses `--skip-checks`
- Cleanup never discards local work; after merge it removes the worktree and deletes the matching local and remote branches when the tip is the merged commit

**Requires:** `git`, `gh`, `python3`, and a GitHub token in `GH_TOKEN` (environment or `.env`). No `gh auth login`.

### raise-github-pull-request

Open a GitHub pull request for the current branch with the GitHub CLI. Gathers branch, base, commits, and auth first, then pushes and opens the pull request only when the user asked.

**Use when:**
- "Raise a pull request"
- "Open a PR"
- "Create a PR for this branch"

**Features:**
- Read-only context script (branch vs default, dirty files, existing PR, secret-like paths)
- Refuses to push the default branch, force-push, or include credential files
- Title and body cover every commit since the base branch
- Returns the existing pull request URL when the branch already has one

**Requires:** `git`, `gh`, `python3`, and a GitHub token in `GH_TOKEN` (environment or `.env`). No `gh auth login`.

### github-agent-comms

Ask a human for a blocking decision on a GitHub pull request or issue, then watch that thread until they reply from GitHub mobile. The reply is `continue`, `drop`, `wait`, or a free-text answer.

**Use when:**
- The agent is blocked on a question, an unresolved dependency, or a choice to continue, drop, or wait
- The user is away from the laptop and still has GitHub mobile
- "Ping me on GitHub"
- "Ask me on the PR"
- "Watch for my reply"

**Features:**
- Posts an @mention comment on the current open pull request, or on a reused `[agent-inbox]` issue
- Watch loop polls the thread every 2 minutes until an allowed author replies, or until the timeout
- Parses only a decision token and a capped answer; comment text is treated as untrusted
- Accepts replies only from the mentioned login, the token user, and any `--from` logins

**Requires:** `git`, `gh`, `python3`, and `openssl`. For iPhone mention notifications, fill the GitHub App placeholders in the skill `.env` and `github-app.private-key.pem`. `GH_TOKEN` is a fallback when those placeholders are still unset. No `gh auth login`.

### vercel-deploy-claimable

Deploy applications and websites to Vercel. Prefers git-push deploys on a linked project, falls back to the Vercel CLI, and uses `vercel deploy --temporary` when no login is available. Temporary deployments return a claim URL so users can keep them.

**Use when:**

- "Deploy my app"
- "Push this live"
- "Deploy and give me the link"
- "Create a preview deployment"

## Installation

```bash
npx skills add vercel-labs/agent-skills
```

### From a local checkout

`scripts/skills.sh` installs and updates skills from this checkout for Cursor, Claude Code, or any skills directory. It needs `bash`, and `rsync` for copy installs.

```bash
scripts/skills.sh list                                  # skills and where each is installed
scripts/skills.sh install deploy-to-vercel              # copy into ~/.cursor/skills
scripts/skills.sh install --all -t cursor -t claude     # several targets
scripts/skills.sh install --all --link                  # symlink: `git pull` alone updates it
scripts/skills.sh update                                # git pull --ff-only, then refresh installed copies
scripts/skills.sh status                                # current / outdated / linked, per target
scripts/skills.sh uninstall swe-qe-story-loop
```

Targets: `cursor` (`~/.cursor/skills`, the default for `install`), `claude` (`~/.claude/skills`), `agents` (`~/.agents/skills`), `project` (`./.cursor/skills`), or any path starting with `/`, `./`, `../` or `~`. `update`, `status`, and `uninstall` look in the first three unless you pass `--target`.

Safety rules:
- Copies carry a `.agent-skills-install` marker. `update` and `uninstall` touch only marked copies and symlinks into this checkout, never skills you installed some other way.
- `install` skips an existing unmarked skill. `--force` moves it to `.agent-skills-backup/` next to the skills directory (not inside it, so it is not loaded as a duplicate), then installs.
- `update` stops if `git pull --ff-only` fails. Fix the checkout, or pass `--no-pull` to refresh from what is on disk.
- Installed `node_modules` are kept across updates, and removed only when a skill's `package.json` or lockfile changed.
- `--dry-run` prints every change without making it.

## Usage

Skills are automatically available once installed. The agent will use them when relevant tasks are detected.

**Examples:**

```
Deploy my app
```

```
Review this React component for performance issues
```

```
Help me optimize this Next.js page
```

## Discovery index

Every change to a skill on `main` publishes an immutable GitHub release with
an Agent Skills discovery index and one artifact per skill. Build the same
artifacts locally with:

```bash
npm ci --ignore-scripts
node scripts/build-discovery-index.mjs https://example.com/skills
```

## Skill Structure

Each skill contains:

- `SKILL.md` - Instructions for the agent
- `scripts/` - Helper scripts for automation (optional)
- `references/` - Supporting documentation (optional)

## License

MIT
