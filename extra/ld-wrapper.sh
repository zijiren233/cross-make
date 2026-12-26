#!/bin/sh
# The ld alias of the mingw targets on a unix host, where bin/ holds symlinks:
# a symlink cannot give ld.lld an argument. lld links ELF unless its first
# arguments name a COFF emulation, which the architecture in the name of the
# alias picks (llvm-mingw's wrappers/ld-wrapper.sh). On hosts of Windows the
# launcher gives the same argument (win-launcher.c).
case "$0" in
*i[3-9]86-*) emulation=i386pe ;;
*x86_64-*) emulation=i386pep ;;
*arm-*) emulation=thumb2pe ;;
*aarch64-*) emulation=arm64pe ;;
*)
  echo "ld-wrapper: no COFF emulation for $0" >&2
  exit 1
  ;;
esac
# the alias may have been reached through symlinks of its own
target="$0"
while [ -L "$target" ]; do
  dir=$(cd "$(dirname "$target")" && pwd)
  target=$(readlink "$target")
  case "$target" in
  /*) ;;
  *) target="$dir/$target" ;;
  esac
done
dir=$(cd "$(dirname "$target")" && pwd)
exec "$dir/../clang/bin/ld.lld" -m "$emulation" "$@"
