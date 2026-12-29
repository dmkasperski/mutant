---
bump: patch
section: Fixes
---
- **False survivors**: a mutant with a timeout that did not repeat could be
  reported as survived although another of its test files catches it. That file
  now runs again before the mutant counts as survived.
