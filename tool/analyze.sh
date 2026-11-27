#!/usr/bin/env bash
# Run `flutter analyze` for this project when its real path contains non-ASCII
# characters (the Flutter analysis server crashes on those with
# "FormatException: Unexpected end of input").
#
# Usage: tool/analyze.sh [flutter analyze args / paths relative to the repo root]
#   tool/analyze.sh
#   tool/analyze.sh lib/memory test/memory
#   tool/analyze.sh --no-fatal-infos lib
# Exit code is the one returned by `flutter analyze`.
#
# How: creates a symlink to the repo under an ASCII temp dir and runs flutter
# from that temp dir (cwd must not be inside the real path, because getcwd
# resolves symlinks) passing the symlink path as the target. Removed on exit.
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
TMP="$(mktemp -d /tmp/flutter_analyze.XXXXXX)" || exit 1
trap 'rm -rf "$TMP"' EXIT INT TERM
ln -s "$ROOT" "$TMP/proj"

args=()
has_path=0
for a in "$@"; do
  case "$a" in
    -*) args+=("$a") ;;
    "$ROOT"/*) args+=("$TMP/proj/${a#"$ROOT"/}"); has_path=1 ;;
    /*) args+=("$a"); has_path=1 ;;
    *) args+=("$TMP/proj/${a#./}"); has_path=1 ;;
  esac
done
[ "$has_path" -eq 0 ] && args+=("$TMP/proj")

cd "$TMP" || exit 1
flutter analyze ${args[@]+"${args[@]}"} 2>&1 | sed "s#\.\./\.\./tmp/${TMP##*/}/proj/##g; s#$TMP/proj/##g"
exit "${PIPESTATUS[0]}"
