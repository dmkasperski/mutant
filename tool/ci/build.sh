#!/usr/bin/env bash
# Builds the mutant executable with a standalone Dart SDK, so the tool
# works whatever Dart version the project's Flutter ships.
set -euo pipefail

: "${ACTION_PATH:?}" "${BIN_DIR:?}" "${DART_VERSION:?}"
mkdir -p "$BIN_DIR"
echo "skill-dir=$ACTION_PATH/skills/mutant-testing" >> "$GITHUB_OUTPUT"

if [[ "${CACHE_HIT:-}" == "true" && -x "$BIN_DIR/mutant" ]]; then
  echo "$BIN_DIR" >> "$GITHUB_PATH"
  exit 0
fi

case "${RUNNER_OS:-$(uname -s)}" in
  Linux) os=linux ;;
  macOS | Darwin) os=macos ;;
  *) echo "::error::mutant supports Linux and macOS runners only."; exit 1 ;;
esac
case "${RUNNER_ARCH:-$(uname -m)}" in
  X64 | x86_64) arch=x64 ;;
  ARM64 | arm64 | aarch64) arch=arm64 ;;
  *) echo "::error::Unsupported runner architecture ${RUNNER_ARCH:-}."; exit 1 ;;
esac

work="${RUNNER_TEMP:-/tmp}/mutant_dart"
rm -rf "$work" && mkdir -p "$work"
url="https://storage.googleapis.com/dart-archive/channels/stable/release/$DART_VERSION/sdk/dartsdk-$os-$arch-release.zip"
echo "Downloading Dart $DART_VERSION ($os-$arch) to build mutant"
curl -fsSL --retry 3 "$url" -o "$work/sdk.zip"
unzip -q "$work/sdk.zip" -d "$work"
dart="$work/dart-sdk/bin/dart"

cd "$ACTION_PATH"
"$dart" pub get --no-precompile >/dev/null
"$dart" compile exe bin/mutant.dart -o "$BIN_DIR/mutant"
rm -rf "$work"
echo "$BIN_DIR" >> "$GITHUB_PATH"
