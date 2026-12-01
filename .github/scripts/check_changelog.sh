#!/usr/bin/env bash
# Fails a pull request that changes the package's public behaviour without
# adding a fragment to changelog.d/.
#
# Reads BASE (the sha the PR is merging into) and LABELS (its labels, comma
# separated). A PR labelled `skip changelog` is let through: use it for a
# change package users cannot observe.
set -euo pipefail

cd "$(dirname "$0")/../.."

base=${BASE:?}
labels=${LABELS:-}

# Paths whose changes users observe: the CLI, the Agent Skill and the
# GitHub Action (action.yml and the scripts it runs).
user_facing='^(lib|bin|skills|tool/ci)/|^action\.yml$'

if [[ ,$labels, == *,skip\ changelog,* ]]; then
  echo "Labelled 'skip changelog'."
  exit 0
fi

changed=$(git diff --name-only --diff-filter=d "$base"...HEAD)

# Only user_facing paths reach package users. The example, the tests, CI and
# this process itself change nothing they can observe.
if ! grep -Eq "$user_facing" <<<"$changed"; then
  echo "No change under $user_facing, so no fragment is needed."
  exit 0
fi

if grep '^changelog\.d/.*\.md$' <<<"$changed" | grep -qvx 'changelog.d/README.md'; then
  echo "Fragment found."
  exit 0
fi

cat >&2 <<'MESSAGE'
::error::This pull request changes what package users get but adds no changelog fragment.

Add one file under changelog.d/ describing the change for package users;
changelog.d/README.md says how. If users cannot observe this change, label
the pull request `skip changelog` instead.
MESSAGE
exit 1
