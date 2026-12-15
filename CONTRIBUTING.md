# Contributing

## Development

```bash
dart pub get
dart test                          # unit tests
dart analyze --fatal-infos
dart format lib bin test
```

End to end, on the fixture app with deliberate test gaps:

```bash
cd e2e/sample_app && flutter pub get
dart run ../../bin/mutant.dart run --all
```

CI runs the unit tests, `pana`, and the GitHub Action itself on the fixture on Linux and macOS.

## Changes users notice

A pull request that changes the CLI (`lib/`, `bin/`), the Agent Skill (`skills/`) or the GitHub
Action (`action.yml`, `tool/ci/`) adds a changelog fragment — see
[`changelog.d/README.md`](changelog.d/README.md). Anything else is labelled `skip changelog`.

## Releasing
Releases are published to pub.dev by GitHub Actions, not from a local machine.

A change does not pick its own version. Each pull request adds a fragment to [`changelog.d/`](changelog.d/README.md) saying what it changed and what bump it alone would need, and leaves `version` in `pubspec.yaml` alone. The release then takes the largest bump among the fragments that actually landed, so a change that slips to the next release takes its bump with it, and two branches never conflict over the same `CHANGELOG.md` lines.

1. On the default branch, with everything for the release merged, collect the fragments:
   ```bash
   .github/scripts/prepare_release.sh          # --dry-run to see it first
   ```
   It computes the version, writes the `CHANGELOG.md` section, sets `version` in `pubspec.yaml` (and every other file `sync_version.sh` keeps in step, if there is one), refreshes `example/pubspec.lock` if there is an example package, and deletes the fragments it consumed. Review the diff and merge it as a pull request of its own.
2. Tag that commit on the default branch with `v` and the version, and push the tag:
   ```bash
   git tag v1.2.0 origin/master
   git push origin v1.2.0
   ```
3. The **Publish** workflow runs the full CI suite on the tag and checks the version: it must be the next release on its major line, `CHANGELOG.md` must start with its section, `changelog.d/` must hold no fragment left over, and the public API change must fit the bump. The run's summary shows what kind of release it is.
4. It then waits in the `pub.dev` environment for a maintainer to approve the deployment on the run's page. Once approved, it publishes and turns the `CHANGELOG.md` section into a GitHub release.

A release for an older major line, such as `1.1.3` after `2.1.0`, is tagged on that line's branch (`1.x`) and needs one more approval, in the `pub.dev-maintenance` environment. The branch needs these workflows for that, minus the `pana` job in `ci.yml`: pub.dev shows the score of the latest version only, so it shouldn't hold back a fix for an older line.

Running **Publish** by hand from the Actions tab builds and checks the package archive without publishing. It also needs the approval.

### First release

pub.dev turns on automated publishing only for a package that already exists, so the first version goes up by hand:

1. Cut it as above (`prepare_release.sh`, merge, tag). The Publish run checks it but cannot publish yet.
2. From the tagged commit: `dart pub publish` (or `flutter pub publish`).
3. On pub.dev, package **Admin** tab → **Automated publishing**: enable publishing from GitHub Actions for this repository, tag pattern `v{{version}}`, required environment `pub.dev`.

### One-time repository setup

- Environments `pub.dev` (and `pub.dev-maintenance` once there is an older major line) with required reviewers: repository **Settings → Environments**.
- A `skip changelog` label for pull requests that change nothing package users see.

### Specific to this repository

- `.github/scripts/sync_version.sh` keeps the version in `lib/src/engine.dart` (`mutant --version`)
  and `.claude-plugin/plugin.json` in step with `pubspec.yaml`.
- Every release on the latest major line moves the `v<major>` tag (`v0` for now), which
  `uses: dmkasperski/mutant@v0` follows, and attaches standalone binaries to the GitHub release.
- `master` is already prepared as 0.1.0, so the first release is just tagging `v0.1.0` and
  publishing it by hand as described above.
