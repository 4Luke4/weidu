#!/bin/sh
# Build static aarch64 WeiDU binaries inside an Alpine (musl) container.
# Expects /work/weidu (WeiDU sources) and /work/elkhound (Elkhound sources),
# plus OPAMROOT and OCAML_PACKAGES in the environment.
# Results are copied to /work/dist.
set -eux

apk add --no-cache \
  build-base cmake flex flex-dev bison perl m4 \
  opam git curl unzip patch rsync bash \
  file binutils

# --- Elkhound (parser generator WeiDU's build calls by name) ---------------
cmake -S /work/elkhound/src -B /work/elkhound/build \
  -DCMAKE_BUILD_TYPE=Release -DEXTRAS=OFF -DOCAML=OFF
cmake --build /work/elkhound/build -j"$(nproc)"
ELKHOUND=$(find /work/elkhound/build -type f -name elkhound -perm -u+x | head -n 1)
test -n "$ELKHOUND"
export PATH="$(dirname "$ELKHOUND"):$PATH"
elkhound --help >/dev/null 2>&1 || true

# --- OCaml 4.14 without forced safe strings ---------------------------------
if [ ! -d "$OPAMROOT/weidu" ]; then
  opam init --bare --disable-sandboxing --no-setup --yes
  opam switch create weidu --packages="$OCAML_PACKAGES" --yes
fi
eval "$(opam env --root="$OPAMROOT" --switch=weidu --set-switch)"
ocamlopt -version
# Fails early if the compiler still forces safe strings.
ocamlopt -config | grep -E '^(safe_string|force_safe_string|default_safe_string):'
# OCaml 4.14 reports this as "safe_string: false" (no force_safe_string key).
ocamlopt -config | grep -q '^safe_string: false'

# --- WeiDU -------------------------------------------------------------------
cd /work/weidu
# -static-pie: fully static (no libc dependency), but position-independent.
# Termux launches programs through Android's /system/bin/linker64 (to get
# around Android's no-exec rule for app data), and that loader rejects
# fixed-address executables ("unexpected e_type: 2"). A static-pie binary
# is ET_DYN, which it accepts.
make LINKFLAGS="-ccopt -static-pie" weidu weinstall tolower

mkdir -p /work/dist
for bin in weidu weinstall tolower; do
  # The Makefile copies e.g. obj/x86_LINUX/weidu.asm.exe to ./weidu.asm.exe.
  if [ -f "$bin.asm.exe" ]; then
    cp "$bin.asm.exe" "$bin"
  elif [ ! -f "$bin" ]; then
    found=$(find obj -type f -name "$bin.asm.exe" | head -n 1)
    test -n "$found"
    cp "$found" "$bin"
  fi
  file "$bin"
  file "$bin" | grep -q 'static-pie linked'
  # ELF e_type must be 3 (ET_DYN), not 2 (ET_EXEC).
  readelf -h "$bin" | grep -q 'Type:.*DYN'
  strip "$bin"
  cp "$bin" /work/dist/
done

# Smoke test on the aarch64 runner.
/work/dist/weidu --version || /work/dist/weidu --help | head -n 5

cp /work/weidu/README* /work/dist/ 2>/dev/null || true
ls -l /work/dist
