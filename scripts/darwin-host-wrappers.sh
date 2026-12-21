#!/bin/bash
# Makes a compiler for a macOS host out of the tools of Xcode: in <dir>/bin,
# <host>-gcc, <host>-g++, <host>-ld, <host>-as and the binutils of macOS
# under the name of the host.
#
#   darwin-host-wrappers.sh <host> <dir>
#
# The host is a triplet ending in -apple-darwin, or universal-apple-darwin
# for a compiler that builds both architectures into one file. The clang of
# Xcode builds for either architecture of macOS itself (-arch), so an arm64
# Mac compiles the host side of a toolchain for x86_64 without a cross
# toolchain of its own, and the clang package for macOS x86_64 as a universal
# build: its clang runs on the machine during the build and on both
# architectures afterwards. Nothing runs under an emulator: a Canadian build
# runs the compiler of the target alone, which is the one of the machine.
#
# The C++ dialect is the default of GCC (gnu++20): the clang of Xcode
# defaults to C++14, and the isl tests of the GCC tree need C++17.
# -print-multi-os-directory, which the clang of Xcode does not know, is
# answered like a GCC without multilibs.
set -euo pipefail

Usage() {
  sed -n '/^# Makes a compiler/,/^# answered like/p' "$0" | sed -e 's/^# \{0,1\}//' >&2
  exit 2
}

HOST="${1:-}"
DIR="${2:-}"
[ -n "$HOST" ] && [ -n "$DIR" ] || Usage
[[ "$HOST" =~ ^[a-z0-9_]+-apple-darwin$ ]] || { echo "::error::$HOST is not a triplet ending in -apple-darwin" >&2; exit 1; }
[ "$(uname -s)" = Darwin ] || { echo "::error::the wrappers for $HOST need macOS with Xcode" >&2; exit 1; }

case "${HOST%%-*}" in
  x86_64) ARCHES=x86_64 ;;
  aarch64 | arm64) ARCHES=arm64 ;;
  universal) ARCHES="arm64 x86_64" ;;
  *) echo "::error::$HOST names no architecture the wrappers know" >&2; exit 1 ;;
esac
ARCHFLAGS=""
for a in $ARCHES; do ARCHFLAGS="$ARCHFLAGS -arch $a"; done
MINOS="${MACOSX_DEPLOYMENT_TARGET:-11.0}"
SDK=$(xcrun --show-sdk-path)
CC=$(xcrun --find clang)
CXX=$(xcrun --find clang++)

mkdir -p "$DIR/bin"

# wrapper <tool> <command>: a shell script that runs the command with its arguments
wrapper() {
  {
    echo "#!/bin/sh"
    # the same answer as a GCC without multilibs, the compiler a configure expects
    if [ "$1" = gcc ] || [ "$1" = g++ ]; then
      echo 'if [ "$1" = -print-multi-os-directory ]; then echo .; exit 0; fi'
    fi
    echo "exec $2 \"\$@\""
  } >"$DIR/bin/$HOST-$1"
  chmod +x "$DIR/bin/$HOST-$1"
}

wrapper gcc "$CC$ARCHFLAGS -mmacosx-version-min=$MINOS -isysroot $SDK"
wrapper g++ "$CXX$ARCHFLAGS -mmacosx-version-min=$MINOS -isysroot $SDK -std=gnu++20"
wrapper ld "$(xcrun --find ld)$ARCHFLAGS -syslibroot $SDK"
wrapper as "$(xcrun --find as)$ARCHFLAGS"
# the tools of macOS read every architecture
for tool in ar ranlib strip nm objdump size otool lipo; do
  wrapper "$tool" "/usr/bin/$tool"
done

echo "wrappers for $HOST in $DIR/bin: $(ls "$DIR/bin" | sed "s/^$HOST-//" | tr '\n' ' ')"
echo "$HOST-gcc is $($CC --version | head -1) for $ARCHES, SDK $SDK"
