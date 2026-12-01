## 0.1.0

- First release.
- Analyzer-based, type-aware mutants; mutation schemata (one compile, mutants switched at runtime).
- Tests per mutant chosen by recording which tests actually execute it.
- Golden test support: golden kills reported separately, UI operators only where goldens look,
  local re-baseline when goldens fail on clean code from pixel diffs, golden files never modified.
- `--diff`, `--files`, `--all`, `--only`, `--threshold`, `--github` (annotations, job summary, outputs).
- `--test-package` to count tests from another package (e.g. `example/`) that exercises this one.
- GitHub Action (`action.yml`) and an Agent Skill for Claude Code, Codex, Cursor and Copilot.
