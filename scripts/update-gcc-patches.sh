#!/bin/bash
# Automatic GCC patch extraction script
# Writes the tracker of a GCC release: the changes of the upstream release
# branch after that release, in the parts of the tree that this project
# builds

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
PATCHES_DIR="$PROJECT_DIR/patches"
SOURCES_DIR="${SOURCES:-$PROJECT_DIR/sources}"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/gcc-patches-$$")"

UPSTREAM_REPO="https://gcc.gnu.org/git/gcc.git"
# The targets of the tree; the directories of the other targets stay out
TRACKED_TARGETS="aarch64 arm i386 riscv loongarch"
# Front ends the tree does not build, and the library built from gcc/jit
OTHER_FRONTENDS="ada cobol d fortran go m2 objc objcp rust jit"

cleanup() {
  if [ -d "$TMP_DIR" ]; then
    rm -rf "$TMP_DIR"
  fi
}

trap cleanup EXIT

usage() {
  cat <<EOF
Usage: $0 <version>...

Writes patches/gcc-<version>/git-updates.patch: every commit of the release
branch after that release, in the order of the branch, with the part of its
change that lies in the C and C++ front ends, the middle end, the targets
$TRACKED_TARGETS, libstdc++ and libgcc. A commit whose change a standalone
patch of the directory already carries is left out.

Environment:
  GCC_GIT   a clone that has the tag and the branch; without it both are
            fetched into a temporary clone
  SOURCES   directory of the source archives (default: sources/)

Examples:
  $0 16.2.0
  GCC_GIT=../gcc $0 16.2.0

EOF
}

# The paths of the tracker, one pathspec per line: gcc, libstdc++-v3 and
# libgcc without the other front ends and targets, testsuites, manuals,
# message catalogs and the generated files of the version.
# The argument is the commit of the release.
tracker_paths() {
  local release="$1"
  local d f

  git -C "$GCC_GIT" ls-tree -d --name-only "$release:gcc/config" | while read -r d; do    case " $TRACKED_TARGETS " in
      *" $d "*) ;;
      *) echo ":(exclude)gcc/config/$d/" ;;
    esac
  done
  cat <<EOF
gcc
libstdc++-v3
libgcc
:(exclude)gcc/testsuite
:(exclude)libstdc++-v3/testsuite
:(exclude)gcc/doc
:(exclude)libstdc++-v3/doc
:(exclude,glob)**/*.texi
:(exclude,glob)**/*.rst
:(exclude,glob)**/ChangeLog
:(exclude)gcc/po
:(exclude)libstdc++-v3/po
:(exclude)gcc/DATESTAMP
:(exclude)gcc/REVISION
:(exclude)gcc/BASE-VER
:(exclude)gcc/DEV-PHASE
EOF
  for f in $OTHER_FRONTENDS; do
    echo ":(exclude)gcc/$f"
  done
}

# Fetches the tag at depth one and the branch as deep as is needed to reach
# the release.
fetch_repo() {
  local version="$1"
  local major="${version%%.*}"
  local depth=1000

  mkdir -p "$TMP_DIR/gcc"
  git -C "$TMP_DIR/gcc" init -q
  git -C "$TMP_DIR/gcc" remote add origin "$UPSTREAM_REPO"
  echo "[INFO] Fetching the tag releases/gcc-$version and the branch releases/gcc-$major..."
  git -C "$TMP_DIR/gcc" fetch -q --depth=1 origin \
    "+refs/tags/releases/gcc-$version:refs/tags/releases/gcc-$version"
  while ! git -C "$TMP_DIR/gcc" merge-base --is-ancestor \
      "refs/tags/releases/gcc-$version^{commit}" "refs/heads/releases/gcc-$major" 2>/dev/null; do
    if [ "$depth" -gt 16000 ]; then
      echo "[ERROR] releases/gcc-$major does not contain releases/gcc-$version"
      return 1
    fi
    git -C "$TMP_DIR/gcc" fetch -q "--depth=$depth" origin \
      "+refs/heads/releases/gcc-$major:refs/heads/releases/gcc-$major"
    depth=$((depth * 2))
  done
}

# Extracts the release and applies the standalone patches of the directory
# the way the Makefile does for a glibc-based target.
prepare_tree() {
  local version="$1"
  local target_dir="$PATCHES_DIR/gcc-$version"
  local archive="" e p

  for e in tar.xz tar.gz tar.bz2; do
    [ -f "$SOURCES_DIR/gcc-$version.$e" ] && archive="$SOURCES_DIR/gcc-$version.$e"
  done
  if [ -z "$archive" ]; then
    echo "[ERROR] $SOURCES_DIR/gcc-$version.tar.xz not found; run 'make download-sources' first"
    return 1
  fi
  mkdir -p "$TMP_DIR/tree"
  tar -xf "$archive" -C "$TMP_DIR/tree" --strip-components=1
  ls "$target_dir" | LC_ALL=C sort | grep -Ev \
    '^(git-updates\.patch$)|-(mingw|musl|freebsd|netbsd|nongnu)\.diff$' > "$TMP_DIR/standalone"
  : > "$TMP_DIR/standalone.patch"
  while read -r p; do
    cat "$target_dir/$p" >> "$TMP_DIR/standalone.patch"
  done < "$TMP_DIR/standalone"
  patch -p1 -s -N -d "$TMP_DIR/tree" -i "$TMP_DIR/standalone.patch" </dev/null
}

# The reverse applies cleanly: the tree carries the change already
has_change() {
  patch -p1 -s -N -R -F0 -d "$TMP_DIR/tree" -i "$1" --dry-run </dev/null >/dev/null 2>&1
}

# The forward applies without fuzz
takes_change() {
  patch -p1 -s -N -F0 -d "$TMP_DIR/tree" -i "$1" --dry-run </dev/null 2>"$TMP_DIR/rejects"
}

apply_change() {
  patch -p1 -s -N -F0 -d "$TMP_DIR/tree" -i "$1" </dev/null >/dev/null 2>&1
}

build_tracker() {
  local version="$1"
  local major="${version%%.*}"
  local target_dir="$PATCHES_DIR/gcc-$version"
  local tag="refs/tags/releases/gcc-$version"
  local branch="refs/heads/releases/gcc-$major"
  local release=""
  local out="$TMP_DIR/git-updates.patch"
  local head="" c subject
  local paths=()
  local n=0 carried=0 missing=0

  release=$(git -C "$GCC_GIT" rev-parse --verify "$tag^{commit}")
  while IFS= read -r p; do
    paths+=("$p")
  done < <(tracker_paths "$release")

  git -C "$GCC_GIT" log --reverse --format=%H "$tag..$branch" -- "${paths[@]}" > "$TMP_DIR/commits"
  echo "[INFO] gcc-$version: $(wc -l < "$TMP_DIR/commits" | tr -d ' ') commits of releases/gcc-$major after the release touch the tracked parts"

  head=$(git -C "$GCC_GIT" log -1 --abbrev=9 --format="%h (%ad)" --date=short "$branch")
  : > "$TMP_DIR/body"
  : > "$TMP_DIR/list"
  : > "$TMP_DIR/carried"
  : > "$TMP_DIR/missing"
  while read -r c; do
    git -C "$GCC_GIT" format-patch --no-signature -1 --stdout "$c" -- "${paths[@]}" > "$TMP_DIR/section" 2>/dev/null
    subject=$(git -C "$GCC_GIT" log -1 --format=%s "$c")
    if ! grep -q '^diff --git' "$TMP_DIR/section"; then
      continue
    fi
    if has_change "$TMP_DIR/section"; then
      carried=$((carried + 1))
      echo "$c $subject" >> "$TMP_DIR/carried"
      continue
    fi
    if ! takes_change "$TMP_DIR/section"; then
      missing=$((missing + 1))
      echo "$c $subject" >> "$TMP_DIR/missing"
      continue
    fi
    apply_change "$TMP_DIR/section"
    { cat "$TMP_DIR/section"; echo; } >> "$TMP_DIR/body"
    n=$((n + 1))
    printf '# %3d %s %s\n' "$n" "$c" "$(echo "$subject" | cut -c1-110)" >> "$TMP_DIR/list"
  done < "$TMP_DIR/commits"

  {
    echo "# Fixes of the GCC $major branch that the $version release lacks, as of branch head $head."
    echo "# One section per commit, in the order of the branch: the message of the commit and"
    echo "# its code part in the C and C++ front ends, the middle end, aarch64, arm, x86, riscv"
    echo "# and LoongArch, libstdc++ and libgcc.  docs/dependency-maintenance.md, section 3.3,"
    echo "# says how the list is kept."
    echo "#"
    cat "$TMP_DIR/list"
    cat "$TMP_DIR/body"
  } > "$out"
  cp "$out" "$target_dir/git-updates.patch"

  echo "[SUCCESS] gcc-$version: $n sections in $target_dir/git-updates.patch ($(du -h "$out" | awk '{print $1}'))"
  if [ "$carried" -gt 0 ]; then
    echo "[INFO] gcc-$version: left out, a standalone patch of the directory carries the change ($carried):"
    sed 's/^\([0-9a-f]\{10\}\)[0-9a-f]* /   \1 /' "$TMP_DIR/carried"
  fi
  if [ "$missing" -gt 0 ]; then
    echo "[WARNING] gcc-$version: left out, does not apply without fuzz ($missing); read each one:"
    sed 's/^\([0-9a-f]\{10\}\)[0-9a-f]* /   \1 /' "$TMP_DIR/missing"
    return 1
  fi
}

process_version() {
  local version="$1"
  local target_dir="$PATCHES_DIR/gcc-$version"

  echo "========================================"
  echo "Processing gcc-$version"
  echo "========================================"

  if [ ! -d "$target_dir" ]; then
    echo "[ERROR] $target_dir does not exist"
    return 1
  fi
  if [ -z "$GCC_GIT" ]; then
    fetch_repo "$version"
    GCC_GIT="$TMP_DIR/gcc"
  fi
  git -C "$GCC_GIT" rev-parse -q --verify "refs/tags/releases/gcc-$version" >/dev/null || {
    echo "[ERROR] $GCC_GIT has no tag releases/gcc-$version"
    return 1
  }
  prepare_tree "$version"
  build_tracker "$version" || FAILED="$FAILED $version"
}

main() {
  local VERSIONS="" FAILED=""
  local version

  while [ $# -gt 0 ]; do
    case "$1" in
    -h | --help)
      usage
      exit 0
      ;;
    -*)
      echo "[ERROR] Unknown option: $1"
      usage
      exit 1
      ;;
    *)
      VERSIONS="$VERSIONS $1"
      shift
      ;;
    esac
  done

  if [ -z "$VERSIONS" ]; then
    usage
    exit 1
  fi

  echo "========================================"
  echo "GCC Patch Update Script"
  echo "========================================"
  echo ""
  echo "[INFO] Project directory: $PROJECT_DIR"
  echo "[INFO] Patches directory: $PATCHES_DIR"
  echo "[INFO] Target versions: $VERSIONS"
  echo ""

  for version in $VERSIONS; do
    process_version "$version"
  done

  if [ -n "$FAILED" ]; then
    echo "[ERROR] Commits were left out for:$FAILED"
    exit 1
  fi
  echo "[SUCCESS] All trackers updated!"
}

GCC_GIT="${GCC_GIT:-}"
main "$@"
