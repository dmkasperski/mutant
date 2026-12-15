---
bump: patch
section: Fixes
---
- **fvm in monorepos**: fvm is now detected when `.fvmrc` (or the legacy
  `.fvm/fvm_config.json`) is in a parent directory of the package, as fvm
  itself resolves it, so mutant runs `fvm flutter` instead of the global
  `flutter` ([#2](https://github.com/dmkasperski/mutant/issues/2)).
