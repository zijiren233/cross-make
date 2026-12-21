#!/bin/bash
# Names the release that holds the asset of a target.
#
#   release-name.sh --tag <version> --target <target> [--platform <platform>]
#   release-name.sh --tag <version> [--platform <platform>]   with targets on stdin
#   release-name.sh platforms
#
# With a target it prints the release tag. With the targets on stdin, one
# per line, it prints "<target> <release tag>" for each. platforms prints
# the host platforms of a release: those of the starters that a tag push
# runs, the release platforms of the Canadian hosts, and native.
#
# The release of a version holds the clang packages: <version>. The
# toolchains that run on a host platform are spread over the releases of
# that platform, one per system, named after the system of the target:
#
#   aarch64-linux-gnu, arm-linux-gnueabihf    <version>-<platform>-glibc
#   aarch64-linux-gnu-2.31                    <version>-<platform>-glibc-2.31
#   aarch64-linux-musl                        <version>-<platform>-musl
#   x86_64-w64-mingw32                        <version>-<platform>-mingw
#   x86_64-unknown-freebsd14                  <version>-<platform>-freebsd
#   x86_64-unknown-netbsd                     <version>-<platform>-netbsd
#
# A toolchain without a glibc version takes the default one and is in the
# release named glibc alone. A native build runs on the target itself and
# has no platform: its releases are <version>-native with the same suffixes.
set -euo pipefail

Usage() {
  sed -n '/^#   release-name.sh/,/^# per line/p' "$0" | sed -e 's/^# \{0,1\}//' >&2
  exit 2
}

# release_name <version> <target> <platform>
release_name() {
  local version=$1 target=$2 platform=${3:-} base class
  target=${target%-native}
  if [ "$target" = clang ]; then
    echo "$version"
    return
  fi
  if [ -n "$platform" ]; then base="$version-$platform"; else base="$version-native"; fi
  if [[ "$target" =~ -linux-gnu[a-z0-9]*-([0-9]+\.[0-9]+)$ ]]; then
    class="glibc-${BASH_REMATCH[1]}"
  elif [[ "$target" == *-linux-gnu* ]]; then
    class=glibc
  elif [[ "$target" == *-linux-musl* ]]; then
    class=musl
  elif [[ "$target" == *-mingw* ]]; then
    class=mingw
  elif [[ "$target" == *-freebsd* ]]; then
    class=freebsd
  elif [[ "$target" == *-netbsd* ]]; then
    class=netbsd
  else
    echo "::error::$target names no system that the releases know" >&2
    return 1
  fi
  echo "$base-$class"
}

# The host platforms of a release: those of the starters that a tag push
# runs, the release platforms of the Canadian hosts they name (DEFAULT_HOSTS),
# and native.
host_platforms() {
  local f host
  local workflows="${0%/*}/../.github/workflows"
  for f in "$workflows"/build-on-*.yml; do
    # the clang starter covers the clang platforms, none of them its own
    if [ "$(yq '.on.push.tags[0] // ""' "$f")" != "" ] && [ "${f##*/}" != "build-on-clang.yml" ]; then
      basename "$f" .yml | sed 's/^build-on-//'
      for host in $(yq '.env.DEFAULT_HOSTS // ""' "$f"); do
        "${0%/*}"/ci-chain.sh release-platform "$host"
      done
    fi
  done
  echo native
}

if [ "${1:-}" = platforms ]; then
  host_platforms
  exit 0
fi

TAG="" TARGET="" PLATFORM=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tag) TAG="$2"; shift 2 ;;
    --target) TARGET="$2"; shift 2 ;;
    --platform) PLATFORM="$2"; shift 2 ;;
    *) echo "unknown option $1" >&2; Usage ;;
  esac
done
[ -n "$TAG" ] || Usage

if [ -n "$TARGET" ]; then
  release_name "$TAG" "$TARGET" "$PLATFORM"
else
  while read -r target; do
    if [ -n "$target" ]; then echo "$target $(release_name "$TAG" "$target" "$PLATFORM")"; fi
  done
fi
