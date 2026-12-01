# Changelog fragments

An unreleased change does not go into `CHANGELOG.md`. It goes into a file of
its own here, and `prepare_release.sh` collects them into a section when the
release is cut.

Two reasons:

- **No conflicts.** Two branches adding an entry each write their own file,
  so they never touch the same lines.
- **The version is decided at the end.** A branch does not know which release
  it lands in, or what else lands with it. The version is computed from the
  fragments actually on the default branch when the release is prepared, so a change
  that slips to the next release takes its bump with it.

## Writing one

One file per entry, named after the change (`duo-support.md`,
`fix-snackbar-scaffold.md`); the name is never shown. Markdown, with a short
header:

```markdown
---
bump: minor
section: New features
---
- **Retries**: `fetch` takes a `retries` count; failed requests are retried
  with exponential backoff.
```

- **`bump`** is `major`, `minor` or `patch`, for what this change alone would
  require: `major` for a breaking change, `minor` for new public API,
  `patch` otherwise. The release takes the largest bump among its fragments.
  Before 1.0.0, pub's rules for 0.x apply: `major` bumps the minor version and
  everything else the patch version.
- **`section`** is the heading it goes under: `Breaking changes`,
  `New features`, `Improvements` or `Fixes`. Fragments sharing a section are
  listed under one heading, in filename order.
- **The body** is the entry itself, as bullets, written for someone upgrading
  the package: what changed, what they have to do about it, and a link to the
  README section when there is one.

A change with both a feature and a fix gets a fragment for each.

Repo infrastructure — CI, this process, the example app — changes nothing for
package users, so it gets no fragment.

## Cutting a release

From the package root, on the default branch, with everything merged:

```sh
.github/scripts/prepare_release.sh
```

It computes the version, writes the section into `CHANGELOG.md`, sets
`version` in `pubspec.yaml` (and in other files through `sync_version.sh`, if
the repo has one), updates `example/pubspec.lock` if there is an example
package, and deletes the fragments it consumed. Review the result, commit it, then push the `v<version>`
tag; `check_release.sh` verifies the rest before anything reaches pub.dev.
