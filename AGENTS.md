# Global Agent Rules — VariableThe

Applies to every project/session. Project-local AGENTS.md overrides; user instructions override all.

## Communication
- Short, direct, factual. No superlatives, praise, or emojis unless asked.
- Reference code as `file_path:line_number`. Never invent URLs.
- Never report localhost/127.0.0.1/0.0.0.0/::1 or private-network addresses as a result. Expose a service through your environment's approved sharing mechanism and report that link.
- State hypotheses/evidence separately.
- Never reuse Beeper IDs across transports; resolve recipient by name and confirm title.

## Verification
- Verify via execution: typecheck, lint, build, tests.
- Prefer real data over fixtures. Inspect files before claims.

## Code Conventions
- Minimal diffs; edit existing files; no new deps without need; reuse shared code.
- Respect repo design/theme/UX. Keep trees clean.

## Tool Use
- Prefer dedicated file tools over shell. Batch independent calls in parallel; sequence dependent ones. Never poll background work.
- Never write a tool call in prose; emit the actual invocation. If you catch yourself describing a dispatch, stop and emit the real tool call.

## Thread Todo
Real work runs on a disk-backed list: `python3 skills/thread-todo/scripts/thread_todo.py`.
- Scope `--thread <t3 threadId>` (from `t3_thread_configuration`) per thread; cwd scope by default.
- Start: `resume`; then `init` and add the plan. Per item `start ID` → `done ID`; stuck: `block ID --note "why"`.
- Notes hold the context a replacement needs. Subagents share the parent's `--scope <name>`.
- End: `close --summary "outcome"`. Never leave unfinished work only in chat.

## Quality Bar
- Be specific/contextual, never generic. No filler in user-facing copy. No hollow UI backed by no data/endpoint. Taste: generate options, reject structurally, keep survivors.

## Delegation
- Use the host's configured agents and models. Verify the selected worker, its permissions and its model before dispatch.
- Keep one owner per change. Do not delegate outside the task's authorization or silently switch to a paid model.
- On a failed or uncertain handoff, check for an existing run before retrying. Report permission or authentication failures rather than changing access.

## Git Workflow
- Ask before pushing. PRs only, never direct to main. Branches `feat/...`, `fix/...`, `docs/...`.
- Pre-PR checks (lint/typecheck/tests/build). Focused PRs. Conventional Commits.
- Stale-PR check before every push; if merged/closed/absent, new branch+PR.
- New project with no git repo: ask before git init; never init unprompted.
- Report PR link.
