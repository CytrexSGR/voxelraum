#!/usr/bin/env bash
# Runs godot for the scripts and tests of this project: $GODOT_PATH, else `godot` from PATH, with the dummy audio driver.
# VOXELRAUM_RUN_TIMEOUT (seconds) limits the run.
# Usage: tools/slot_godot.sh <godot args...>
set -u
GODOT="${GODOT_PATH:-$(command -v godot || echo "$HOME/.local/bin/godot")}"
TMO=()
[ -n "${VOXELRAUM_RUN_TIMEOUT:-}" ] && TMO=(timeout "$VOXELRAUM_RUN_TIMEOUT")
unset VOXELRAUM_RUN_TIMEOUT
exec "${TMO[@]}" "$GODOT" --audio-driver Dummy "$@"
