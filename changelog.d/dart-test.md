---
bump: minor
section: New features
---
- **Packages without Flutter**: a package that doesn't depend on the Flutter SDK
  now runs its tests with `dart test` (through fvm when the project pins it), so
  no Flutter install is needed. A test that loops forever is killed with its
  `dart test` run, instead of stalling it for five minutes per retry. `--flutter`
  still forces `flutter test`.
