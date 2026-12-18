#!/bin/bash
# Generate the notes of a release from targets.yaml.
# Usage: ./generate-release-notes.sh <release tag>
#
# The release of a version carries everything: the versions of the tree, the
# clang packages, and where the toolchains are. The toolchains are spread
# over the releases of the host platforms (scripts/release-name.sh), and the
# notes of such a release list the targets in it alone. A version alone,
# v1.0.0 or v1.0.0-rc1, gives the notes of its own release.

set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TARGETS_FILE="${SCRIPT_DIR}/targets.yaml"
WORKFLOWS="${SCRIPT_DIR}/../.github/workflows"
RELEASE="${1:?release tag}"
REPO="${GITHUB_REPOSITORY:-}"

if [ ! -f "$TARGETS_FILE" ]; then
  echo "Error: targets.yaml not found at $TARGETS_FILE" >&2
  exit 1
fi

if ! command -v yq &>/dev/null; then
  echo "Error: yq is required but not installed" >&2
  exit 1
fi

# The tree once: the tables are cut out of it.
DATA=$(yq -o=json -I=0 "." "$TARGETS_FILE")
default() { jq -r --arg k "$1" '.defaults[$k] // ""' <<<"$DATA"; }

GCC_VER=$(default GCC_VER)
BINUTILS_VER=$(default BINUTILS_VER)
GMP_VER=$(default GMP_VER)
MPC_VER=$(default MPC_VER)
MPFR_VER=$(default MPFR_VER)
ISL_VER=$(default ISL_VER)
ZSTD_VER=$(default ZSTD_VER)
LINUX_VER=$(default LINUX_VER)

# The version, the host platform and the system of a release tag. The
# version alone gives the notes of the release of the version. The pattern
# has no nested groups: the shell has no groups that do not capture.
PLATFORM="" CLASS=""
if [[ "$RELEASE" =~ ^(.*-(linux-[a-z0-9_]+|darwin-[a-z0-9_]+|windows-[a-z0-9_]+|native))(-glibc-[0-9]+\.[0-9]+|-musl|-mingw|-freebsd|-netbsd)?$ ]]; then
  CLASS=${BASH_REMATCH[3]#-}
  [[ "${BASH_REMATCH[1]}" =~ ^(.*)-(linux-[a-z0-9_]+|darwin-[a-z0-9_]+|windows-[a-z0-9_]+|native)$ ]]
  VERSION=${BASH_REMATCH[1]}
  PLATFORM=${BASH_REMATCH[2]}
else
  VERSION=$RELEASE
fi

# The host platforms of a release: those of the starters that a tag push
# runs, and the release platforms of the Canadian hosts.
host_platforms() {
  local f host
  for f in "$WORKFLOWS"/build-on-*.yml; do
    # the clang starter covers five platforms, none of them its own
    if [ "$(yq '.on.push.tags[0] // ""' "$f")" != "" ] && [ "${f##*/}" != "build-on-clang.yml" ]; then
      basename "$f" .yml | sed 's/^build-on-//'
    fi
  done
  for host in $(yq '.env.DEFAULT_HOSTS // ""' "$WORKFLOWS/build-on-linux-aarch64.yml"); do
    "$SCRIPT_DIR/ci-chain.sh" release-platform "$host"
  done
  echo native
}

glibc_versions() {
  jq -r '[.targets[] | select((.ID // "") | test("-[0-9]+\\.[0-9]+$")) | .ID | sub("^.*-"; "")] | unique | join(", ")' <<<"$DATA"
}

link() { # link <tag>
  if [ -n "$REPO" ]; then
    echo "[$1](https://github.com/$REPO/releases/tag/$1)"
  else
    echo "\`$1\`"
  fi
}

host_words() { # host_words <platform>
  local os=${1%%-*} arch=${1#*-}
  case "$os" in
    linux) echo "Linux $arch" ;;
    darwin) echo "macOS $arch" ;;
    windows) echo "Windows $arch" ;;
    native) echo "the target itself" ;;
  esac
}

dashes() { printf '%*s' "$((${#1} + 2))" '' | tr ' ' '-'; }

# The table of one system: its targets with the versions of the tree and the
# version of the system. system_table <title> <column> <pattern> <variable>
# [<last column> <its value>]
system_table() {
  local title=$1 column=$2 pattern=$3 variable=$4
  echo "## $title"
  echo ""
  if [ $# -ge 6 ]; then
    echo "| Target | GCC | Binutils | GMP | MPC | MPFR | ISL | zstd | $column | $5 |"
    echo "|--------|-----|----------|-----|-----|------|-----|------|$(dashes "$column")|$(dashes "$5")|"
  else
    echo "| Target | GCC | Binutils | GMP | MPC | MPFR | ISL | zstd | $column |"
    echo "|--------|-----|----------|-----|-----|------|-----|------|$(dashes "$column")|"
  fi
  jq -r --arg k "$variable" --arg p "$pattern" \
    '.targets[] | select(.TARGET | test($p)) | [.TARGET, (.[$k] // .defaults[$k])] | @tsv' <<<"$DATA" \
    | while IFS=$'\t' read -r target ver; do
        echo "| \`$target\` | $GCC_VER | $BINUTILS_VER | $GMP_VER | $MPC_VER | $MPFR_VER | $ISL_VER | $ZSTD_VER | $ver |${5:+ $6 |}"
      done
  echo ""
}

# glibc_table <version>, "default" for the toolchains without one, "all"
glibc_table() {
  local targets
  case "$1" in
    all) targets=$(jq -r '.targets[] | select(.TARGET | test("linux-gnu")) | [(.ID // .TARGET), (.GLIBC_VER // .defaults.GLIBC_VER)] | @tsv' <<<"$DATA") ;;
    default) targets=$(jq -r '.targets[] | select((.TARGET | test("linux-gnu")) and (has("ID") | not)) | [.TARGET, (.GLIBC_VER // .defaults.GLIBC_VER)] | @tsv' <<<"$DATA") ;;
    *) targets=$(jq -r --arg v "-$1" '.targets[] | select((.ID // "") | endswith($v)) | [.ID, (.GLIBC_VER // .defaults.GLIBC_VER)] | @tsv' <<<"$DATA") ;;
  esac
  echo "## Linux glibc Targets"
  echo ""
  echo "| Target | GCC | Binutils | GMP | MPC | MPFR | ISL | zstd | glibc | Linux Headers |"
  echo "|--------|-----|----------|-----|-----|------|-----|------|-------|---------------|"
  while IFS=$'\t' read -r target ver; do
    echo "| \`$target\` | $GCC_VER | $BINUTILS_VER | $GMP_VER | $MPC_VER | $MPFR_VER | $ISL_VER | $ZSTD_VER | $ver | $LINUX_VER |"
  done <<<"$targets"
  echo ""
}

clang_table() {
  echo "## Clang"
  echo ""
  echo "The clang packages are in this release."
  echo ""
  echo "| Asset | Runs on |"
  echo "|-------|---------|"
  echo "| \`clang-linux-x86_64.tgz\` | Linux x86_64 |"
  echo "| \`clang-linux-aarch64.tgz\` | Linux aarch64 |"
  echo "| \`clang-darwin-aarch64.tgz\` | macOS aarch64 |"
  echo "| \`clang-win-x86_64.zip\` | Windows x86_64 |"
  echo "| \`clang-win-aarch64.zip\` | Windows aarch64 |"
  echo ""
}

where_section() {
  local platform p
  echo "## Where the Toolchains Are"
  echo ""
  echo "Every host platform has a release per system, named after the target, by the part that follows the architecture:"
  echo ""
  echo "| Release | Holds |"
  echo "|---------|-------|"
  echo "| \`$VERSION-<platform>\` | the toolchains without a glibc version, which take the default glibc |"
  echo "| \`$VERSION-<platform>-glibc-<version>\` | the toolchains for a glibc version |"
  echo "| \`$VERSION-<platform>-musl\` | the musl toolchains |"
  echo "| \`$VERSION-<platform>-mingw\` | the MinGW toolchains |"
  echo "| \`$VERSION-<platform>-freebsd\` | the FreeBSD toolchains |"
  echo "| \`$VERSION-<platform>-netbsd\` | the NetBSD toolchains |"
  echo ""
  echo "The glibc versions are $(glibc_versions). A cross toolchain is \`<target>-cross.tgz\`, \`.zip\` on Windows. Native toolchains run on the target itself: they are in the releases with \`native\` for the platform, as \`<target>-native.tgz\`."
  echo ""
  echo "| Host platform | Default glibc | Other systems |"
  echo "|---------------|---------------|---------------|"
  for platform in $(host_platforms | sort -u); do
    p="$VERSION-$platform"
    echo "| $(host_words "$platform") | $(link "$p") | \`-glibc-<version>\`, $(link "$p-musl"), $(link "$p-mingw"), $(link "$p-freebsd"), $(link "$p-netbsd") |"
  done
  echo ""
}

# The notes of the release of the version: everything.
if [ -z "$PLATFORM" ]; then
  echo "# Release $VERSION"
  echo ""
  clang_table
  where_section
  system_table "Linux musl Targets" musl linux-musl MUSL_VER "Linux Headers" "$LINUX_VER"
  glibc_table all
  system_table "Windows MinGW Targets" MinGW mingw MINGW_VER
  system_table "FreeBSD Targets" FreeBSD freebsd FREEBSD_VER
  system_table "NetBSD Targets" NetBSD netbsd NETBSD_VER
  echo "## Host Platforms"
  echo ""
  echo "| Platform | Architecture |"
  echo "|----------|--------------|"
  echo "| Linux | x86_64, aarch64, armv7, loongarch64, s390x, powerpc64, powerpc64le, mips64, mips64el, riscv64 |"
  echo "| macOS | aarch64 |"
  echo "| Windows | x86_64 |"
  echo ""
  exit 0
fi

# The notes of a release of one host platform and system: its targets alone.
PREFIX="$VERSION-$PLATFORM"
ASSET="<target>-cross.tgz"
KIND="Cross toolchains that run on $(host_words "$PLATFORM")"
case "$PLATFORM" in
  native) ASSET="<target>-native.tgz"; KIND="Native toolchains that run on the target itself" ;;
  windows-*) ASSET="<target>-cross.zip" ;;
esac
case "$CLASS" in
  "") WHAT="the toolchains without a glibc version, which take the default glibc" ;;
  glibc-*) WHAT="the toolchains for glibc ${CLASS#glibc-}" ;;
  mingw) WHAT="the MinGW toolchains" ;;
  freebsd) WHAT="the FreeBSD toolchains" ;;
  netbsd) WHAT="the NetBSD toolchains" ;;
  *) WHAT="the $CLASS toolchains" ;;
esac

echo "# $RELEASE"
echo ""
echo "$KIND: $WHAT. The assets are named \`$ASSET\`."
echo ""
echo "\`$PREFIX\` holds the toolchains that take the default glibc; \`$PREFIX-glibc-<version>\`, \`$PREFIX-musl\`, \`$PREFIX-mingw\`, \`$PREFIX-freebsd\` and \`$PREFIX-netbsd\` the others. The versions of the tree and the changes of this release are in $(link "$VERSION")."
echo ""
case "$CLASS" in
  "") glibc_table default ;;
  glibc-*) glibc_table "${CLASS#glibc-}" ;;
  musl) system_table "Linux musl Targets" musl linux-musl MUSL_VER "Linux Headers" "$LINUX_VER" ;;
  mingw) system_table "Windows MinGW Targets" MinGW mingw MINGW_VER ;;
  freebsd) system_table "FreeBSD Targets" FreeBSD freebsd FREEBSD_VER ;;
  netbsd) system_table "NetBSD Targets" NetBSD netbsd NETBSD_VER ;;
esac
