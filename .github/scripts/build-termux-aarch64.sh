#!/data/data/com.termux/files/usr/bin/bash
# Build WeiDU inside the termux/termux-docker:aarch64 image.
# Expects /work/weidu, /work/elkhound and, when OCaml isn't cached yet,
# /work/ocaml-src. Installs OCaml into /work/ocaml-termux (cached by CI)
# and copies the finished binaries to /work/dist.
set -euxo pipefail

W=/work
OCAML_PREFIX="$W/ocaml-termux"

apt-get update
apt-get -y -o Dpkg::Options::=--force-confnew install \
  clang make cmake flex bison perl which file llvm termux-exec

# Termux has no /bin/sh and no /tmp. On a phone, the Termux app preloads
# termux-exec, which redirects "#!/bin/sh"-style scripts to Termux's own
# shell; the Docker container doesn't, so set it (and TMPDIR) up here.
TERMUX_PREFIX=/data/data/com.termux/files/usr
export TMPDIR="$TERMUX_PREFIX/tmp"
mkdir -p "$TMPDIR"
export CONFIG_SHELL="$TERMUX_PREFIX/bin/sh" SHELL="$TERMUX_PREFIX/bin/sh"
for lib in libtermux-exec-ld-preload.so libtermux-exec.so; do
  if [ -f "$TERMUX_PREFIX/lib/$lib" ]; then
    export LD_PRELOAD="$TERMUX_PREFIX/lib/$lib"
    break
  fi
done
echo "LD_PRELOAD=${LD_PRELOAD:-<termux-exec not found>}"
test -n "${LD_PRELOAD:-}"

# --- Elkhound -----------------------------------------------------------------
# Termux ships CMake 4.x, which rejects Elkhound's old cmake_minimum_required
# unless a policy minimum is set explicitly.
cmake -S "$W/elkhound/src" -B "$W/elkhound/build" \
  -DCMAKE_BUILD_TYPE=Release -DEXTRAS=OFF -DOCAML=OFF \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5
cmake --build "$W/elkhound/build" -j"$(nproc)"
ELKHOUND=$(find "$W/elkhound/build" -type f -name elkhound -perm -u+x | head -n 1)
test -n "$ELKHOUND"
export PATH="$(dirname "$ELKHOUND"):$PATH"

# --- OCaml 4.14 without forced safe strings (built once, then cached) ---------
if [ ! -x "$OCAML_PREFIX/bin/ocamlopt.opt" ]; then
  cd "$W/ocaml-src"
  # Termux has no GNU `as`; use clang's integrated assembler.
  "$CONFIG_SHELL" ./configure --prefix="$OCAML_PREFIX" \
    --disable-force-safe-string DEFAULT_STRING=unsafe \
    CC=clang AS="clang -c" ASPP="clang -c"
  make world.opt
  make install
fi
export PATH="$OCAML_PREFIX/bin:$PATH"
ocamlopt -version
ocamlopt -config | grep -E '^(architecture|system|safe_string|default_safe_string):'
ocamlopt -config | grep -q '^safe_string: false'

# --- WeiDU ----------------------------------------------------------------------
cd "$W/weidu"
make weidu weinstall tolower

mkdir -p "$W/dist"
for bin in weidu weinstall tolower; do
  if [ -f "$bin.asm.exe" ]; then
    cp "$bin.asm.exe" "$bin"
  else
    found=$(find obj -type f -name "$bin.asm.exe" | head -n 1)
    test -n "$found"
    cp "$found" "$bin"
  fi
  file "$bin"

  # Position-independent executable (ELF type DYN) ...
  llvm-readelf -hW "$bin" | grep -q 'Type:.*DYN'
  # ... with the program header and loader Android's linker64 expects ...
  llvm-readelf -lW "$bin" | grep -E '^ *(PHDR|INTERP) '
  llvm-readelf -lW "$bin" | grep -q '^ *PHDR '
  llvm-readelf -lW "$bin" | grep -q '/system/bin/linker64'
  # ... depending only on libraries every Android device has, so it runs on
  # any Termux install without extra packages.
  for lib in $(llvm-readelf -dW "$bin" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p'); do
    case "$lib" in
      libc.so|libm.so|libdl.so) echo "needs $lib (Android system library)" ;;
      *) echo "ERROR: $bin needs $lib, which is not an Android system library" >&2
         exit 1 ;;
    esac
  done

  llvm-strip "$bin"
  cp "$bin" "$W/dist/"
done

# Smoke test under the real bionic loader.
"$W/dist/weidu" --version || "$W/dist/weidu" --help | head -n 5

ls -l "$W/dist"
