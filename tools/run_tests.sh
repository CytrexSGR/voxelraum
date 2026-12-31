#!/usr/bin/env bash
# tools/check.sh, then every tests/test_*.gd headless, each with an empty user folder of its own, so no real save is
# touched. A run is red on a non-zero exit code or on a script error in its log. Several tests hold wall-clock limits
# that a busy machine misses, so a run that fails without a script error is run once more on its own after the others;
# the second result counts. Needs bash, python3 (two tests) and Godot (GODOT_PATH or PATH).
# The full set takes long (an hour or more on a desktop with the default two jobs).
# Usage: tools/run_tests.sh [name-filter ...]     e.g. tools/run_tests.sh voxel build
# Env: VOXELRAUM_GATE_JOBS (2), VOXELRAUM_GATE_TIMEOUT (seconds per test, 1800), VOXELRAUM_GATE_OUT (log folder).
set -u
cd "$(dirname "$0")/.."
JOBS="${VOXELRAUM_GATE_JOBS:-2}"
TMO="${VOXELRAUM_GATE_TIMEOUT:-1800}"
OUT="${VOXELRAUM_GATE_OUT:-$(mktemp -d /tmp/voxelraum-tests.XXXXXX)}"
mkdir -p "$OUT"
# Needs wall-clock time, so no --fixed-fps.
WALL_TESTS=" test_native_core "
ERR_RE='^(USER )?SCRIPT ERROR|^(USER )?ERROR: .*Parse Error|^ERROR: Error calling from signal'

tools/check.sh || exit 1

JOBLIST=()
for f in tests/test_*.gd; do
	n="$(basename "$f" .gd)"
	if [ $# -gt 0 ]; then
		hit=0; for p in "$@"; do [[ "$n" == *"$p"* ]] && hit=1; done
		[ $hit -eq 1 ] || continue
	fi
	case "$n" in
		test_native_core) JOBLIST+=("$n|VOXELRAUM_NATIVE=1|native" "$n|VOXELRAUM_NATIVE=0|gdscript") ;;
		test_sim_missions) JOBLIST+=("$n|VOXELRAUM_ECON=0|no-econ" "$n|VOXELRAUM_ECON=1|econ") ;;
		*) JOBLIST+=("$n||") ;;
	esac
done

run_one() {   # <name> <env> <label>
	local name="$1" envset="$2" label="$3" log="$OUT/$3.log"
	local fps=(--fixed-fps 60)
	[[ "$WALL_TESTS" == *" $name "* ]] && fps=()
	env ${envset:+"$envset"} XDG_DATA_HOME="$OUT/xdg_$label" timeout "$TMO" \
		tools/slot_godot.sh --headless "${fps[@]}" --path . --script "tests/$name.gd" >"$log" 2>&1
	local rc=$? errors
	errors=$(grep -cE "$ERR_RE" "$log")
	rm -rf "$OUT/xdg_$label"
	echo "$rc $errors" >"$OUT/$label.res"
}

echo "== ${#JOBLIST[@]} test runs, $JOBS in parallel, logs in $OUT"
START=$(date +%s)
running=0
for j in "${JOBLIST[@]+"${JOBLIST[@]}"}"; do
	IFS='|' read -r name envset variant <<<"$j"
	label="$name${variant:+-$variant}"
	(
		t0=$(date +%s)
		run_one "$name" "$envset" "$label"
		read -r rc errors <"$OUT/$label.res"
		echo "$label: exit $rc, script errors $errors, $(( $(date +%s) - t0 )) s"
	) &
	running=$((running + 1))
	if [ "$running" -ge "$JOBS" ]; then wait -n; running=$((running - 1)); fi
done
wait

# Second go, one at a time, with nothing else running.
for j in "${JOBLIST[@]+"${JOBLIST[@]}"}"; do
	IFS='|' read -r name envset variant <<<"$j"
	label="$name${variant:+-$variant}"
	read -r rc errors <"$OUT/$label.res" 2>/dev/null || continue
	{ [ "$rc" != 0 ] && [ "$errors" = 0 ]; } || continue
	echo "$label: failed, running it once more on its own (first log: $OUT/$label.first.log)"
	cp "$OUT/$label.log" "$OUT/$label.first.log"
	run_one "$name" "$envset" "$label"
	read -r rc errors <"$OUT/$label.res"
	echo "$label: exit $rc, script errors $errors"
done

fails=0
for j in "${JOBLIST[@]+"${JOBLIST[@]}"}"; do
	IFS='|' read -r name _ variant <<<"$j"
	label="$name${variant:+-$variant}"
	read -r rc errors <"$OUT/$label.res" 2>/dev/null || { rc=missing; errors=-; }
	if [ "$rc" != 0 ] || [ "$errors" != 0 ]; then
		fails=$((fails + 1))
		echo "FAILED: $label (exit $rc, script errors $errors): $OUT/$label.log"
	fi
done
echo "== $(( ${#JOBLIST[@]} - fails ))/${#JOBLIST[@]} test runs green, $fails failed, $(( $(date +%s) - START )) s"
[ "$fails" -eq 0 ]
