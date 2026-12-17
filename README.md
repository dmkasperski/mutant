# mutant

Mutation testing for Flutter and Dart packages. `mutant` makes small, deliberate bugs in
your code — `<` becomes `<=`, a call disappears, `true` turns into `false` — runs your tests against
each one and tells you which ones **no test noticed**. Those are the places where a real regression
would sail through CI.

Coverage tells you which lines ran. Mutation testing tells you whether your tests would catch a
change to them. That matters more than ever when an AI writes both the code and the tests: a test
that only restates what the code does passes coverage, and fails here.

```
$ mutant run --diff origin/main
Mutation score: 81.8% (killed 18, timeout 0, survived 4, no coverage 0, no tests 0) in 13s
Surviving mutants:
  lib/cart.dart:23  >= → >  [3b9c80943a]
  lib/cart.dart:23  100 → 101  [9676a0b1c8]
```

*An order of exactly 100 gets no test: nothing pins the discount boundary.*

## Features

- **Flutter-native.** Runs `flutter test` — unit, widget and golden tests.
- **Golden tests are first-class.** Kills by goldens are reported separately; UI mutants (remove a
  child, empty a `Text`, zero a padding) are only made where goldens can see them; when goldens fail
  on clean code because of pixel differences between machines, they are re-baselined for the run and
  restored afterwards. Your golden files are never changed.
- **Fast.** All mutants are compiled in once (mutation schemata) and switched at runtime; each mutant
  runs only against the test files that actually execute it; with `--diff`, only the lines you
  changed are mutated.
- **Type-aware.** Mutants come from the Dart analyzer, so they compile — no wasted runs on syntax
  noise.
- **Safe.** Sources are restored and hash-checked after every run, also on Ctrl+C;
  `mutant restore` undoes an interrupted one.
- **CI-ready.** A GitHub Action with annotations on the PR diff, a job summary, a score threshold
  and outputs.
- **Agent-ready.** Ships an [Agent Skill](https://agentskills.io) for Claude Code, Codex, Cursor and
  Copilot that triages survivors, writes the missing tests and re-verifies them with the CLI.

## Install

> **Preview.** `mutant` is not on pub.dev yet. Install it from GitHub:

```bash
dart pub global activate --source git https://github.com/dmkasperski/mutant
```

Once it is published: `dart pub global activate mutant`.

This needs Dart ≥ 3.13 (Flutter ≥ 3.47) *to run the tool*. Your project can be on an older Flutter:
the tool runs your tests with your project's own Flutter. If your `dart` is older, build it with any
Dart ≥ 3.13 (`dart compile exe bin/mutant.dart -o mutant`) and put the binary on your `PATH`, or
use the GitHub Action, which builds the tool itself.

Linux and macOS are supported. Windows is not (yet).

## Usage

Run from the package root (the directory with `pubspec.yaml`):

| What | Command |
|---|---|
| Lines changed on your branch | `mutant run --diff $(git merge-base HEAD origin/main)` |
| Uncommitted changes | `mutant run --diff HEAD` |
| Some files | `mutant run --files lib/cart.dart` |
| The whole package (an audit) | `mutant run --all` |
| List mutants without running | `mutant run --all --dry-run` |
| Re-check mutants after adding tests | `mutant run --all --only 3b9c80943a --only 9676a0b1c8` |
| Finish a run that was stopped | `mutant run --all --resume .dart_tool/mutant/reports/<report>.json` |
| Fail below a score | `mutant run --diff origin/main --threshold 80` |
| A library whose `example/` app tests it too | `mutant run --all --test-package example` |

The project's Flutter is used for tests: `fvm` is detected; anything else via
`--flutter "<command>"`. `mutant --help` lists every option.

The report is saved as results come in, so a run that is stopped keeps the mutants it finished.
`--resume` with that report and the same options runs only the rest; a mutant whose code changed
since then gets a new key and runs again.

**Don't edit the package while a run is in progress** — mutants are written into `lib/` in place
and restored at the end.

### Reading the result

| Status | Meaning |
|---|---|
| `killed` / `timeout` | A test failed or hung with the mutant — the tests caught it. |
| `survived` | Tests ran that code and still passed. **A bug in your tests.** |
| `noCoverage` | No test executes that code. |
| `noTests` | No test file imports that file at all. |
| `invalid` | The mutant does not compile; not counted. |

Score = (killed + timeout) / (killed + timeout + survived + no coverage).

The full JSON report (one entry per mutant, which test killed it, timings) is written to
`.dart_tool/mutant/reports/` — or `--report-dir`.

### Ignoring code

```dart
log.fine('cache miss'); // mutant:ignore
```

`// mutant:ignore` on the line or the line above; `// mutant:ignore-file` anywhere in a file.
Generated files (`*.g.dart`, `*.freezed.dart`, …), `toString`, `hashCode`, `debugFillProperties`,
`dispose`, asserts, logging calls and `debugLabel` arguments are skipped automatically. More:
`--exclude <regex>`.

## GitHub Actions

```yaml
on: pull_request

jobs:
  mutation:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
      - uses: subosito/flutter-action@v2
        with:
          channel: stable
      - run: flutter pub get
      - uses: dmkasperski/mutant@master
        with:
          threshold: 80
```

Until the first release, use `@master`; after it, pin a version tag.

On a pull request only the lines it changes are mutated, so this takes minutes, not hours. Every
surviving mutant becomes a warning on the PR diff, and the job summary lists them all.

| Input | Default | |
|---|---|---|
| `working-directory` | `.` | Package root, for monorepos. |
| `base` | PR merge base | Git ref to diff against. Outside PRs the whole package is mutated. |
| `all` | `false` | Mutate the whole package. |
| `threshold` | | Fail the step below this score. |
| `annotations` | `true` | PR annotations and job summary. |
| `args` | | Extra `mutant run` arguments. |
| `flutter` | `flutter` | e.g. `fvm flutter`. |

Outputs: `score`, `survived`, `no-coverage`, `report` (JSON path), `base`, `skill-dir`. The JSON
report is also uploaded as an artifact.

The action builds the tool with its own Dart, so it works with any Flutter version your project
uses. Full example: [`doc/workflows/mutation.yml`](doc/workflows/mutation.yml).

### Let Claude write the missing tests

[`doc/workflows/mutation-fix-with-claude.yml`](doc/workflows/mutation-fix-with-claude.yml): label a
PR `mutation-fix`, and [Claude Code Action](https://github.com/anthropics/claude-code-action) takes
the report, writes tests for the survivors following the skill, re-verifies each one with
`mutant --only`, pushes them to the PR and comments the before/after score. The CLI stays
the judge: a mutant only counts as fixed when `mutant` says it is killed.

## AI agents

The skill in [`skills/mutant-testing`](skills/mutant-testing/SKILL.md) teaches an
agent the whole loop: pick the scope, run, triage each survivor (bug in the tests / equivalent / not
worth it), write behaviour-level tests in the project's style, re-verify with `--only`, report.

| Agent | Install |
|---|---|
| Claude Code | `/plugin marketplace add dmkasperski/mutant` then `/plugin install mutant@mutant` |
| Claude Code, per project | `dart run skills@ add https://github.com/dmkasperski/mutant --agent claude` |
| Codex | `dart run skills@ add https://github.com/dmkasperski/mutant --agent codex` |
| Cursor | `dart run skills@ add https://github.com/dmkasperski/mutant --agent cursor` |
| GitHub Copilot | `dart run skills@ add https://github.com/dmkasperski/mutant --agent copilot` |

With `mutant` as a dev dependency, `dart run skills@ get --agent <agent>` installs it too
([Dart package skills](https://dart.dev/ai/package-skills)). Any other agent: copy the
`skills/mutant-testing` folder to wherever it reads skills from.

Then ask: *"run mutation testing on this branch and fix what it finds"*.

## How it works

1. **Scope** — `--diff` maps changed lines (`git diff -U0`), `--files` / `--all` take whole files.
2. **Mutants** — the analyzer's resolved AST yields type-preserving mutations: relational, equality,
   logical and arithmetic operators, boundaries, boolean literals, negated conditions, return values,
   removed calls and assignments, `??` fallbacks, and (where goldens look) UI mutations. Mutations
   that would break null-safety promotion are not generated.
3. **Schemata** — every mutant is spliced in behind a runtime switch
   (`__mutant.hit(id) ? mutated : original`) and the result is type-checked; mutants that do not compile
   are bisected out and tried one at a time instead.
4. **Baseline** — your tests run once with every mutant off, recording which mutants each test file
   executes. Tests that fail on clean code are excluded (goldens are re-baselined first).
5. **Mutants** — for each mutant, a tiny wrapper next to each relevant test file switches it on; the
   wrappers run in a few `flutter test` invocations. Hangs are detected and killed per process;
   timeouts are confirmed in isolation, so a busy machine does not produce false kills.
6. **Restore** — sources, goldens and generated files are put back and verified.

## Limitations

- One package is mutated per run. Tests from other packages are used only when you name them with
  `--test-package` (they must depend on the mutated package, e.g. with `path: ..`).
- Tests that depend on wall-clock timing can make a mutant look killed on one run and survive on
  the next.
- Windows is not supported.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) — development setup, changelog fragments and how releases
are cut and published.

## License

BSD 3-Clause — see [LICENSE](LICENSE).
