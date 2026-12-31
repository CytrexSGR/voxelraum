#!/usr/bin/env bash
# Builds the native voxel core (GDExtension, C++ with godot-cpp) and puts the library into bin/.
#   tools/build_native.sh            release library  -> bin/libvoxelcore.linux.template_release.x86_64.so  (committed)
#   tools/build_native.sh --debug    debug library    -> bin/libvoxelcore.linux.template_debug.x86_64.so    (gitignored)
#   tools/build_native.sh --windows  cross build      -> bin/libvoxelcore.windows.template_release.x86_64.dll (committed)
#                                    with x86_64-w64-mingw32-g++ when installed, else with `zig cc` (ZIG=<path>, zig on
#                                    PATH or ~/.local/opt/zig-*/zig; a single unpacked download, no root needed)
#   tools/build_native.sh --clean    remove build products (keeps the committed .so)
# Needs g++ and python3. scons is installed with `pip install --user` when missing. godot-cpp is fetched at the
# pinned commit into native/godot-cpp (gitignored), nothing else is downloaded (about 30 MB). Never uses more than
# 6 jobs and runs niced. After building, run `godot --headless --import` once so Godot lists the extension, then
# `tests/test_native_core.gd`.
set -euo pipefail
cd "$(dirname "$0")/.."

# godot-cpp master of 2026-12-04 (api_version 4.7 is in its tree). Bump together with a re-run of the equality test.
GODOT_CPP_COMMIT="8f5fd84de8d5f533c5f72bb438e9e5cb8b029137"
JOBS="${JOBS:-6}"
[ "$JOBS" -gt 6 ] && JOBS=6
TARGET="template_release"
PLATFORM="linux"
export PATH="$HOME/.local/bin:$PATH"

for a in "$@"; do
  case "$a" in
    --debug) TARGET="template_debug" ;;
    --windows) PLATFORM="windows" ;;
    --clean)
      rm -rf native/godot-cpp/bin native/godot-cpp/gen native/.sconsign.dblite native/.zigwin native/src/*.os native/src/*.o
      echo "build_native.sh: cleaned"; exit 0 ;;
    *) echo "unknown option $a" >&2; exit 2 ;;
  esac
done

if ! command -v scons >/dev/null 2>&1; then
  echo "build_native.sh: installing scons with pip --user"
  python3 -m pip install --user scons 2>/dev/null || python3 -m pip install --user --break-system-packages scons
fi

if [ ! -f native/godot-cpp/SConstruct ] || [ "$(git -C native/godot-cpp rev-parse HEAD 2>/dev/null || true)" != "$GODOT_CPP_COMMIT" ]; then
  echo "build_native.sh: fetching godot-cpp $GODOT_CPP_COMMIT"
  rm -rf native/godot-cpp
  mkdir -p native/godot-cpp
  git -C native/godot-cpp init -q
  git -C native/godot-cpp remote add origin https://github.com/godotengine/godot-cpp.git
  git -C native/godot-cpp fetch -q --depth 1 origin "$GODOT_CPP_COMMIT"
  git -C native/godot-cpp checkout -q FETCH_HEAD
fi

mkdir -p bin
ARGS=(platform="$PLATFORM" arch=x86_64 target="$TARGET" build_profile=build_profile.json)
LIB="bin/libvoxelcore.${PLATFORM}.${TARGET}.x86_64.so"
if [ "$PLATFORM" = windows ]; then
  LIB="bin/libvoxelcore.windows.${TARGET}.x86_64.dll"
  ARGS+=(use_mingw=yes debug_symbols=no)
  if ! command -v x86_64-w64-mingw32-g++ >/dev/null 2>&1; then
    ZIG="${ZIG:-$(command -v zig || ls -d "$HOME"/.local/opt/zig-*/zig 2>/dev/null | sort -V | tail -1 || true)}"
    [ -n "$ZIG" ] && [ -x "$ZIG" ] || { echo "build_native.sh: neither mingw-w64 nor zig found (set ZIG=<path to zig>)" >&2; exit 1; }
    # zig cc stands in for the MinGW toolchain: small wrappers under the names godot-cpp calls. The flags that only
    # GCC's own runtime knows are dropped, -lstdc++ becomes zig's own (static) libc++: godot-cpp links with the C driver.
    W="$PWD/native/.zigwin"
    mkdir -p "$W/bin" "$W/cache"
    for t in "clang cc" "clang++ c++" "llvm-ar ar" "ranlib ranlib"; do
      read -r name sub <<<"$t"
      {
        echo '#!/usr/bin/env bash'
        printf 'export ZIG_GLOBAL_CACHE_DIR=%q ZIG_LOCAL_CACHE_DIR=%q\n' "$W/cache" "$W/cache"
        case "$sub" in
          cc|c++)
            echo 'a=(); for x in "$@"; do case "$x" in -lstdc++) a+=(-lc++) ;; -static-libgcc|-static-libstdc++|-Wl,--no-undefined) ;; *) a+=("$x") ;; esac; done'
            printf 'exec %q %s -target x86_64-windows-gnu "${a[@]}"\n' "$ZIG" "$sub" ;;
          *) printf 'exec %q %s "$@"\n' "$ZIG" "$sub" ;;
        esac
      } >"$W/bin/x86_64-w64-mingw32-$name"
      chmod +x "$W/bin/x86_64-w64-mingw32-$name"
    done
    ARGS+=(use_llvm=yes mingw_prefix="$W" lto=none)
  fi
fi
# A machine that must not be disturbed while it does something else can put its wait into tools/before_build.sh.
if [ -f tools/before_build.sh ]; then . tools/before_build.sh; fi
nice -n 19 scons -C native -j"$JOBS" "${ARGS[@]}"
rm -f bin/*.lib   # import library of the DLL, nothing links against it
ls -l "$LIB"
