#!/usr/bin/env bash
# Exports the game as a zip for another computer.
#   tools/export_game.sh <linux|windows|all> <target folder>
#   -> <target folder>/voxelraum-<version>-<platform>-x86_64.zip; the version is application/config/version in project.godot.
# Needs: godot 4.7.2 (GODOT=<binary>, else tools/slot_godot.sh), zip, python3, and the official release templates in
# ~/.local/share/godot/export_templates/4.7.2.stable/ (VOXELRAUM_TEMPLATES=<the export_templates folder> elsewhere):
# version.txt, linux_release.x86_64, windows_release_x86_64.exe.
#
# The export runs on a staged copy that holds only what the game needs (project.godot, export_presets.cfg, src, data,
# assets, bin), without the editor plugins and autoloads of development tools, with its own user, config and cache
# folders: no save game, editor setting or running tool of this machine is read or written, and the project folder stays
# untouched. The result is checked: tools/probe_export.gd must load the same from the package as from the project, and the
# export log must be free of errors.
set -euo pipefail
usage() { echo "usage: tools/export_game.sh <linux|windows|all> <target folder>" >&2; exit 2; }
[ $# -eq 2 ] || usage
case "$1" in linux) PLATFORMS=(linux) ;; windows) PLATFORMS=(windows) ;; all) PLATFORMS=(linux windows) ;; *) usage ;; esac
mkdir -p "$2"
OUT="$(cd "$2" && pwd)"
cd "$(dirname "$0")/.."
REPO="$PWD"
VERSION="$(sed -n 's/^config\/version="\(.*\)"$/\1/p' project.godot)"
[ -n "$VERSION" ] || { echo "export_game.sh: no config/version in project.godot" >&2; exit 1; }
TEMPLATES="${VOXELRAUM_TEMPLATES:-$HOME/.local/share/godot/export_templates}"
[ -f "$TEMPLATES/4.7.2.stable/version.txt" ] || { echo "export_game.sh: no export templates in $TEMPLATES/4.7.2.stable" >&2; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
STAGE="$WORK/project"
mkdir -p "$STAGE" "$WORK/data/godot" "$WORK/config" "$WORK/cache"
ln -s "$TEMPLATES" "$WORK/data/godot/export_templates"
tar -C "$REPO" --exclude='assets/source' --exclude='*.template_debug.*' --exclude='__pycache__' \
  -cf - project.godot export_presets.cfg src data assets bin | tar -C "$STAGE" -xf -
# Development tools reach into project.godot as editor plugins and autoloads; none of that belongs into a build.
awk '/^\[/ { section=$0 }
     section=="[editor_plugins]" { next }
     section=="[autoload]" && /res:\/\/(addons|gdharness)\// { next }
     { print }' "$REPO/project.godot" >"$STAGE/project.godot"
if grep -Eq 'res://(addons|gdharness|tools|tests|agents)/' "$STAGE/project.godot"; then
  echo "export_game.sh: project.godot still names a file that is not part of the build:" >&2
  grep -En 'res://(addons|gdharness|tools|tests|agents)/' "$STAGE/project.godot" >&2
  exit 1
fi

# Godot with the folders of this run only. The run time limit of the wrapper is not wanted here.
godot_run() {
  XDG_DATA_HOME="$WORK/data" XDG_CONFIG_HOME="$WORK/config" XDG_CACHE_HOME="$WORK/cache" \
    nice "${GODOT:-$REPO/tools/slot_godot.sh}" --audio-driver Dummy --headless "$@"
}
# Engine errors leave the exit code at 0, so the log decides.
check_log() {
  if grep -E '^(ERROR|SCRIPT ERROR|USER ERROR|USER SCRIPT ERROR):' "$1" >/dev/null; then
    echo "export_game.sh: errors during $2:" >&2
    grep -E -A3 '^(ERROR|SCRIPT ERROR|USER ERROR|USER SCRIPT ERROR):' "$1" | head -40 >&2
    exit 1
  fi
}

echo "export_game.sh: voxelraum $VERSION, import"
godot_run --path "$STAGE" --import >"$WORK/import.log" 2>&1 || { tail -30 "$WORK/import.log" >&2; exit 1; }
check_log "$WORK/import.log" import

# What the project folder loads: the yardstick for the package.
godot_run --path "$STAGE" --script "$REPO/tools/probe_export.gd" >"$WORK/probe.project.log" 2>&1 \
  || { tail -30 "$WORK/probe.project.log" >&2; exit 1; }
check_log "$WORK/probe.project.log" "the probe of the project"
grep '^PROBE ' "$WORK/probe.project.log" >"$WORK/probe.project"

# A release template cannot compress images: the tile layers are built here and packed instead of the PNG tiles.
godot_run --path "$STAGE" --script "$REPO/tools/bake_tile_arrays.gd" >"$WORK/bake.log" 2>&1 || { tail -30 "$WORK/bake.log" >&2; exit 1; }
check_log "$WORK/bake.log" "the tile bake"
rm -rf "$STAGE/assets/tiles"
godot_run --path "$STAGE" --import >"$WORK/reimport.log" 2>&1 || { tail -30 "$WORK/reimport.log" >&2; exit 1; }
check_log "$WORK/reimport.log" "the second import"

# The package's content as a .pck of its own, probed from outside: the same data as inside both binaries.
godot_run --path "$STAGE" --export-pack Linux "$WORK/game.pck" >"$WORK/pack.log" 2>&1 || { tail -30 "$WORK/pack.log" >&2; exit 1; }
check_log "$WORK/pack.log" "the pack export"
# The Linux native library lies next to a game binary; next to this probe's working folder stands in for that.
mkdir -p "$WORK/empty/bin"
cp "$STAGE"/bin/*template_release*.so "$WORK/empty/bin/"
( cd "$WORK/empty" && godot_run --main-pack "$WORK/game.pck" --script "$REPO/tools/probe_export.gd" -- --packed ) \
  >"$WORK/probe.pack.log" 2>&1 || { tail -30 "$WORK/probe.pack.log" >&2; exit 1; }
grep '^PROBE ' "$WORK/probe.pack.log" >"$WORK/probe.pack" || true
if ! diff "$WORK/probe.project" "$WORK/probe.pack" >"$WORK/probe.diff"; then
  echo "export_game.sh: the package does not load what the project loads (< project, > package):" >&2
  cat "$WORK/probe.diff" >&2
  grep -E -A3 '^(ERROR|SCRIPT ERROR)' "$WORK/probe.pack.log" | head -20 >&2
  exit 1
fi
check_log "$WORK/probe.pack.log" "the probe of the package"
sed 's/^PROBE /  /' "$WORK/probe.pack"

for p in "${PLATFORMS[@]}"; do
  name="voxelraum-$VERSION-$p-x86_64"
  dir="$WORK/out/$name"
  mkdir -p "$dir"
  case "$p" in
    linux) preset="Linux"; bin="voxelraum.x86_64"; lib="libvoxelcore.linux.template_release.x86_64.so" ;;
    windows) preset="Windows"; bin="voxelraum.exe"; lib="libvoxelcore.windows.template_release.x86_64.dll" ;;
  esac
  echo "export_game.sh: export $p"
  godot_run --path "$STAGE" --export-release "$preset" "$dir/$bin" >"$WORK/$p.log" 2>&1 || { tail -30 "$WORK/$p.log" >&2; exit 1; }
  check_log "$WORK/$p.log" "the $p export"
  [ -s "$dir/$bin" ] || { echo "export_game.sh: no $bin" >&2; tail -30 "$WORK/$p.log" >&2; exit 1; }
  [ -s "$dir/$lib" ] || { echo "export_game.sh: the native library $lib is missing (tools/build_native.sh)" >&2; exit 1; }
  [ "$p" = linux ] && chmod +x "$dir/$bin"
  rm -f "$OUT/$name.zip"
  # The release binary itself: what only a release template cannot do shows up here and nowhere else.
  if [ "$p" = linux ]; then
    echo "export_game.sh: start the linux build headless"
    ( cd "$dir" && GODOT_PATH="$dir/$bin" XDG_DATA_HOME="$WORK/smoke" XDG_CONFIG_HOME="$WORK/config" XDG_CACHE_HOME="$WORK/cache" \
        nice "$REPO/tools/slot_godot.sh" --headless --fixed-fps 60 --quit-after 600 ) >"$WORK/smoke.log" 2>&1 \
      || { tail -30 "$WORK/smoke.log" >&2; exit 1; }
    check_log "$WORK/smoke.log" "the start of the linux build"
  fi
  ( cd "$WORK/out" && zip -q -9 -r "$OUT/$name.zip" "$name" )
  ( cd "$dir" && ls -l | tail -n +2 | awk '{print "  "$5"\t"$NF}' )
  echo "export_game.sh: $OUT/$name.zip ($(stat -c %s "$OUT/$name.zip") bytes)"
done
