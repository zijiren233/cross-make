#!/bin/bash
# Says whether the asset of a target is in its release already.
#
#   ci-released.sh --tag <version> --target <target> [--platform <platform>]
#
# Prints released=true or released=false. The release is the one that holds
# the target (scripts/release-name.sh): the release of the version for clang,
# and for a toolchain the release of its host platform and system, of the
# native builds when there is no platform. The asset of a cross toolchain is
# <target>-cross.tgz or .zip, of a native build <target>-native*, of clang
# clang-<platform>*, the package of the platform; an asset split into numbered
# parts counts by them.
# Without a tag, on a ref that is no tag, nothing is released. A release
# that cannot be read counts as empty: the target is built again and its
# upload replaces the asset.
set -euo pipefail

REPO="${GITHUB_REPOSITORY:-}"
REF="${GITHUB_REF:-}"

TAG="" TARGET="" PLATFORM=""
while [ $# -gt 0 ]; do
  case "$1" in
    --tag) TAG="$2"; shift 2 ;;
    --target) TARGET="$2"; shift 2 ;;
    --platform) PLATFORM="$2"; shift 2 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done
[ -n "$TARGET" ] || { echo "::error::no target given" >&2; exit 2; }
if [ -z "$TAG" ]; then
  if [[ "$REF" == refs/tags/* ]]; then TAG="${REF#refs/tags/}"; else echo "released=false"; exit 0; fi
fi

RELEASE="$TAG"
PREFIX="$TARGET-cross."
case "$TARGET" in
  clang)
    # the package of a platform is clang-<platform>, Windows as win and its
    # arm64 as aarch64; without a platform any package counts
    case "$PLATFORM" in
      "") PREFIX="clang-" ;;
      windows-x86_64) PREFIX="clang-win-x86_64." ;;
      windows-arm64) PREFIX="clang-win-aarch64." ;;
      *) PREFIX="clang-$PLATFORM." ;;
    esac
    ;;
  *-native) PREFIX="$TARGET" ;;
esac
# the release of a target depends on its system too
RELEASE=$(bash "${0%/*}/release-name.sh" --tag "$TAG" --target "$TARGET" ${PLATFORM:+--platform "$PLATFORM"})

assets=$(gh release view "$RELEASE" --repo "$REPO" --json assets --jq '.assets[].name' 2>/dev/null) || assets=""
found=$(awk -v p="$PREFIX" 'index($0, p) == 1' <<<"$assets")
if [ -n "$found" ]; then
  echo "in $RELEASE: $(echo "$found" | tr '\n' ' ')" >&2
  echo "released=true"
else
  echo "not in $RELEASE: $PREFIX*" >&2
  echo "released=false"
fi
