# AGENTS.md

Instructions for AI coding agents working in this repo. Humans: the same rules apply.

## What this is

The `specmap` gem. It holds the Ruby tracer and its native extension. It runs inside the user's test process, for every spec.

The tool's worst failure is silently skipping a spec that should have run. Every rule below follows from that.

## Rules

1. **No code comments.** This covers every language and file, tests included, and also `TODO` or `FIXME` markers and commented-out code. Make the code self-explanatory with clear names and small functions. Put explanations in `docs/` or in the PR description.
2. **Fail toward running more.** Any uncertainty (a missing or corrupt map, an unknown version, a tracing gap, an unreachable or slow service) must widen what runs, never narrow it.
3. **Version every format.** A change to a format another repository reads (the map, the trace payload, the wire protocol, the config) bumps its version. An unknown version behaves as "no map" or "tracer unavailable", with the reason stated.
4. **End-to-end tests are the source of truth.** Where a test, a doc or a comment disagree with an end-to-end test, the end-to-end test wins. A missed failure becomes an end-to-end case before the fix lands. A feature without an end-to-end case is not done.
5. **Stay in scope.** Do not add dependencies, flags or features that were not asked for.
6. **Never raise from a tracer hook.** A tracer failure must not fail the user's specs.
7. **Keep the gem cheap and dependency-free.** It runs for every spec of every project that uses it.

## Commands

```sh
bin/ci
```

Run `bin/ci` before opening or updating a PR.

## Git and PRs

- Branch from `main`. Keep PRs to one concern.
- Commit messages and PR titles follow `type(scope): summary` (`fix(tracer): ...`, `docs: ...`, `test(e2e): ...`).
- PRs are squash-merged. Do not merge a PR unless asked.
- Do not commit secrets.
