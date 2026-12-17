---
bump: minor
section: New features
---
- **Resume a stopped run**: the JSON report is saved as results come in, and
  when the run is interrupted. `mutant run --resume <report>` takes over the
  mutants that report finished and runs only the rest.
