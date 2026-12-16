---
name: mutant-testing
description: Mutation testing for Flutter/Dart packages with mutant — finds code changes the tests do not notice (including in widget and golden tests), writes tests that catch them, and re-verifies with the CLI. Use when asked for mutation testing, whether tests actually catch bugs, to harden tests on a branch or PR, or to fix surviving mutants reported by CI.
---

# Mutation testing with mutant

A deterministic CLI does the mutating and test running; you triage, write tests and re-verify.
**The CLI is the judge**: never call a mutant killed without a CLI result, and never call one
equivalent without a one-line argument the user can check.

## 0. Before you start

- Find the CLI: `mutant --version`. If it is missing, install it:
  `dart pub global activate mutant`, or before it is on pub.dev
  `dart pub global activate --source git https://github.com/dmkasperski/mutant` (needs Dart ≥ 3.13).
  Below, `$FM` means that command.
- `cd` to the **package root** (the directory with `pubspec.yaml`; in a monorepo, the package
  being changed).
- If `.dart_tool/mutant/manifest.json` exists, a previous run was interrupted: run
  `$FM restore` first and tell the user.
- The tool edits `lib/` files **in place** while it runs (restored and hash-verified at the end,
  also on Ctrl+C). Tell the user not to edit the package or hot-reload it meanwhile, and do not
  edit `lib/` or `test/` yourself while a run is in progress.
- If the project pins Flutter with fvm or asdf, the CLI detects fvm; otherwise pass
  `--flutter "<command>"`.

## 1. Pick the scope

| Situation | Flags |
|---|---|
| Default: the current branch / PR | `--diff $(git merge-base HEAD origin/main)` (use the repo's real default branch) |
| Uncommitted work only | `--diff HEAD` |
| Specific files | `--files lib/a.dart --files lib/b.dart` |
| Whole package (slow — only if asked) | `--all` |

If the package is a library tested also from another package (typically an `example/` app with a
`path: ..` dependency), add `--test-package example` so those tests count.

Useful flags: `--ui auto|all|none` (UI operators; `auto` = only files reachable from golden
tests), `--exclude <regex>`, `-j <n>`, `--dry-run` (list mutants only), `--no-golden-rebaseline`.
`$FM --help` lists everything. Code can opt out with `// mutant:ignore` (same or previous line) or
`// mutant:ignore-file`.

If `--dry-run` shows more than ~300 mutants, tell the user the estimate (about 1 s per mutant and
test file) and offer to narrow the scope first.

## 2. Run

```bash
$FM run <scope flags>
```

Run it in the background when it may take more than ~2 minutes. The last stdout line is JSON with
`report` (path of the full JSON report), `summary`, `durationMs` and `aborted`. Progress and a short
summary go to stderr.

**In CI** (e.g. a GitHub workflow that already ran the mutant action) the report path is
given to you: skip this step and read that report.

## 3. Read the result

Load the JSON report. Key fields: `summary` (`score`, `scoreCovered`, counts), `phasesMs`,
`baseline.excludedTestFiles`, `hygiene`, `warnings`, and `mutants[]` with `key`, `file`, `line`,
`operator`, `description`, `status`, `killedBy`, `testFiles`, `reason`.

Statuses: `killed` / `timeout` (caught) · `survived` (tests ran the code and did not notice) ·
`noCoverage` (no test executes it) · `noTests` (no test imports the file) · `invalid` (does not
compile; not counted) · `skipped` (direct-mode cap).

If `aborted` is true or a warning mentions RESTORE MISMATCH: stop, run `git status`, and tell the
user exactly what is affected before anything else.

## 4. Triage survivors and uncovered mutants

For each `survived` and `noCoverage` mutant, read the code around it and classify:

- **bug in the tests** — meaningful behaviour nothing verifies → write a test.
- **equivalent** — the change cannot alter observable behaviour (say why in one line).
- **not worth it** — logging, debug output, platform checks, pure styling without goldens (say why).

`noTests` mutants: list the files and suggest tests; write a whole new test file only if the user
asked for full coverage.

With more than ~15 bugs, start with logic outside widgets, then UI, and check with the user before
going past the first batch.

## 5. Write tests

- Put tests in the mirror file (`lib/x/y.dart` → `test/x/y_test.dart`) or the file that already
  tests that unit; follow the project's style, helpers and mocking library.
- Assert **behaviour**, not implementation: the test fails for the mutant because the observable
  result is wrong.
- Never wait with `Future.delayed` (not even `Duration.zero`): real delays make tests slow and
  flaky under load, which also makes mutation results unstable. Use `await pumpEventQueue()` for
  microtasks and zero-delay timers, and fake time for real durations (debounce, timeouts):
  `testWidgets` + `tester.pump(duration)`, or `fakeAsync` if the project already depends on it.
  Under fake time, capture a future's result with `.then` instead of awaiting it.
- Never change `lib/` to make a mutant die. Never run `--update-goldens` on existing goldens. Add
  golden tests only if the project already uses goldens, and list the new PNG files.
- Run each new or changed test file first: `flutter test <file>`, or `dart test <file>` in a package
  without Flutter — it must pass on the current code.
  If it fails, you found a **bug in the code**: stop and report it instead of bending the test.

## 6. Re-verify

Re-run only the targeted mutants with the **same scope flags** (keys are stable while `lib/` is
unchanged). Each key needs its own `--only`; build the list as an array so the shell does not pass
it as one string:

```bash
args=(); for k in $(jq -r '.mutants[] | select(.status=="survived") | .key' report.json); do args+=(--only "$k"); done
$FM run <same scope flags> "${args[@]}"
```

A mutant is fixed only when this run reports it `killed` or `timeout`. Try at most twice per
mutant, then record it as still surviving with what you tried.

## 7. Wrap up

If another skill for mutation-testing reports is available, follow it now.

Otherwise summarise: score before → after, tests added (file and what each pins down), bugs in the
code if any, mutants still surviving with your verdict, and the JSON report path. Do not commit
unless asked (in CI, follow the workflow's instructions).
