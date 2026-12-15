#!/usr/bin/env bash
# Keeps every file that carries the package version in step with pubspec.yaml.
# prepare_release.sh calls it to write the new version; check_release.sh calls
# it with --check before publishing.
#
#   .github/scripts/sync_version.sh <version>          write it
#   .github/scripts/sync_version.sh <version> --check  fail if a file differs
set -euo pipefail

cd "$(dirname "$0")/../.."

version=${1:?usage: sync_version.sh <version> [--check]}
check=false
[[ ${2:-} == --check ]] && check=true
status=0

# Replaces the first line of $1 matching the extended regex $2 with $3.
sync() {
  local file=$1 regex=$2 line=$3
  if $check; then
    grep -qxF -- "$line" "$file" || {
      echo "::error::$file does not contain: $line"
      status=1
    }
    return
  fi
  awk -v re="$regex" -v line="$line" '
    !done && $0 ~ re { print line; done = 1; next }
    { print }
  ' "$file" >"$file.tmp" && mv "$file.tmp" "$file"
}

# Printed by `mutant --version` and written into reports.
sync lib/src/engine.dart '^const toolVersion = ' "const toolVersion = '$version';"
# The Claude Code plugin.
sync .claude-plugin/plugin.json '^  "version": ' "  \"version\": \"$version\","

exit $status
