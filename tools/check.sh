#!/usr/bin/env bash
# Strict-typing gate: import the project, then parse every .gd under src/, tests/ and tools/.
# Prints each error as file:line, exits non-zero on any error. Run before every commit.
set -u
cd "$(dirname "$0")/.."
# Default: through the shared slot wrapper (CPU pinning, MemoryMax, max slots). CI sets GODOT explicitly and wins.
# The wrapper adds --audio-driver Dummy too; the flag twice is harmless (last one wins, same value).
# The wrapper's own default binary is ~/.local/bin/godot; without it fall back to godot from PATH.
if [ -z "${GODOT:-}" ] && [ -z "${GODOT_PATH:-}" ] && [ ! -x "$HOME/.local/bin/godot" ]; then export GODOT_PATH="$(command -v godot || true)"; fi
# The time limit covers each godot run, not the wait for a slot: the wrapper applies it once it has one. A GODOT from
# outside gets it from here.
LIMIT="${VOXELRAUM_CHECK_TIMEOUT:-120}"
RUN=(timeout "$LIMIT" "${GODOT:-}")
if [ -z "${GODOT:-}" ]; then
  export VOXELRAUM_RUN_TIMEOUT="$LIMIT"
  RUN=("$PWD/tools/slot_godot.sh")
fi
OUT="$(mktemp)"
trap 'rm -f "$OUT"' EXIT

"${RUN[@]}" --audio-driver Dummy --headless --path . --import >"$OUT" 2>&1
"${RUN[@]}" --audio-driver Dummy --headless --path . --script tools/check_scripts.gd >>"$OUT" 2>&1
rc=$?

# "SCRIPT ERROR: Parse Error: msg" is followed by "   at: GDScript::reload (res://file.gd:N)"
awk '
  /^SCRIPT ERROR: / { msg=$0; sub(/^SCRIPT ERROR: (Parse Error: )?/, "", msg); next }
  /^ +at: .*\(res:\/\// && msg != "" { loc=$0; sub(/^.*\(res:\/\//, "", loc); sub(/\)$/, "", loc); print loc ": " msg; msg="" }
' "$OUT" | sort -u > "$OUT.err"
grep -E '^(CHECK FAIL|CHECK scripts)' "$OUT" | grep -v 'failed=0' >&2
n=$(wc -l < "$OUT.err")
cat "$OUT.err"; rm -f "$OUT.err"
if [ "$rc" -ne 0 ] || [ "$n" -gt 0 ]; then
  echo "check.sh: FAILED ($n errors, godot exit $rc)" >&2
  [ "$n" -eq 0 ] && tail -20 "$OUT" >&2
  exit 1
fi
echo "check.sh: OK"
