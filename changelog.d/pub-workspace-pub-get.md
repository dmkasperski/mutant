---
bump: patch
section: Fixes
---
- **pub workspaces**: a workspace member (`resolution: workspace`) no longer
  runs `flutter pub get` on every run. Its package config is at the workspace
  root, not in the package, so mutant took it as unresolved and re-ran pub,
  which also regenerated plugin files in the workspace's apps.
