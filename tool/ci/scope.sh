#!/usr/bin/env bash
# Decides what to mutate: the lines a pull request changes, an explicit base,
# or the whole package.
set -euo pipefail

out() { echo "$1" >> "$GITHUB_OUTPUT"; }

if [[ "${INPUT_ALL:-false}" == "true" ]]; then
  out "args=--all"; out "base="; exit 0
fi

base="${INPUT_BASE:-}"
if [[ -z "$base" && -n "${GITHUB_BASE_REF:-}" ]]; then
  ref="origin/$GITHUB_BASE_REF"
  git fetch --no-tags --quiet origin "+refs/heads/$GITHUB_BASE_REF:refs/remotes/$ref" || true
  if ! base=$(git merge-base HEAD "$ref" 2>/dev/null); then
    if [[ "$(git rev-parse --is-shallow-repository)" == "true" ]]; then
      echo "Shallow clone: fetching history to find the merge base"
      git fetch --no-tags --quiet --unshallow origin || true
      git fetch --no-tags --quiet origin "+refs/heads/$GITHUB_BASE_REF:refs/remotes/$ref" || true
    fi
    if ! base=$(git merge-base HEAD "$ref" 2>/dev/null); then
      echo "::warning title=mutant::No merge base with $ref; diffing against it directly. Use actions/checkout with fetch-depth: 0."
      base="$ref"
    fi
  fi
fi

if [[ -z "$base" ]]; then
  out "args=--all"; out "base="
else
  out "args=--diff $base"; out "base=$base"
fi
