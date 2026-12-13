#!/bin/bash
# Extract CentOS 7 glibc-2.17 patches and create a single merged patch
# CentOS uses a custom glibc-2.17-c758a686.tar.gz (includes ports directory)
set -eo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(dirname "$SCRIPT_DIR")"
PATCHES_DIR="$PROJECT_DIR/patches/glibc-2.17"
TMP_DIR=$(mktemp -d)
OUTPUT_DIR=

CENTOS_GLIBC_REPO="https://gitlab.com/CentOS/Archives/git.centos.org/rpms/glibc.git"
CENTOS_SRPM_URL="https://vault.centos.org/7.9.2009/updates/Source/SPackages/glibc-2.17-326.el7_9.src.rpm"
BRANCH="c7"
OUTPUT_FILE="$PATCHES_DIR/centos7-all.patch"

cleanup() {
  rm -rf "$TMP_DIR"
  if [ -n "$OUTPUT_DIR" ]; then rm -rf "$OUTPUT_DIR"; fi
}
trap cleanup EXIT

echo "=== CentOS 7 glibc-2.17 Patch Generator ==="

# Download SRPM to get CentOS's custom source tarball
echo "[1/5] Downloading CentOS SRPM..."
curl -fsSL "$CENTOS_SRPM_URL" -o "$TMP_DIR/glibc.src.rpm"

# Extract SRPM
echo "[2/5] Extracting SRPM..."
cd "$TMP_DIR"
rpm2cpio glibc.src.rpm | cpio -idm 2>/dev/null

# Clone CentOS repo for latest patches
echo "[3/5] Cloning CentOS glibc repository for patches..."
git clone --quiet --depth 1 -b "$BRANCH" "$CENTOS_GLIBC_REPO" "$TMP_DIR/centos"

# Copy latest patches from git (they may be newer than SRPM)
cp "$TMP_DIR/centos/SOURCES/"*.patch "$TMP_DIR/"
cp "$TMP_DIR/centos/SPECS/glibc.spec" "$TMP_DIR/"

# Extract patch list from spec - use %patch order, not Patch definition order
echo "[4/5] Extracting patch order from spec..."

# Resolve both RPM patch forms in application order. Reject unknown forms
# and missing declarations before modifying the source tree.
awk '
  function fail(message) { print message > "/dev/stderr"; exit 1 }
  /^Patch[0-9]+:/ {
    id = $1
    sub(/^Patch/, "", id)
    sub(/:$/, "", id)
    files[id + 0] = $2
  }
  /^[[:space:]]*%(patch|autopatch|autosetup)/ {
    if ($1 ~ /^%patch[0-9]+$/ && $2 == "-p1" && NF == 2)
      id = substr($1, 7)
    else if ($1 == "%patch" && $2 == "-P" && $3 ~ /^[0-9]+$/ && $4 == "-p1" && NF == 4)
      id = $3
    else
      fail("Unsupported patch directive: " $0)
    if (!((id + 0) in files))
      fail("Missing Patch declaration: " $0)
    print files[id + 0]
  }
' "$TMP_DIR/glibc.spec" >"$TMP_DIR/patch-list.txt"
if [ ! -s "$TMP_DIR/patch-list.txt" ]; then
  echo "No patch directives found in glibc.spec" >&2
  exit 1
fi

PATCH_COUNT=$(wc -l <"$TMP_DIR/patch-list.txt" | tr -d ' ')
echo "Found $PATCH_COUNT patches (in application order)"

# Extract CentOS source (main + releng which includes rtkaio). The owner
# recorded in the tarballs is not kept, so the tree belongs to whoever runs
# this: git refuses a repository owned by someone else.
echo "[5/5] Applying patches..."
tar xzf "$TMP_DIR/glibc-2.17-c758a686.tar.gz" --no-same-owner
tar xzf "$TMP_DIR/glibc-2.17-c758a686-releng.tar.gz" --no-same-owner
cp -a glibc-2.17-c758a686 glibc-2.17-c758a686.orig

cd glibc-2.17-c758a686

# Initialize git repo to handle rename patches. The garbage collection git
# starts in the background after a commit of this size would still be
# writing to .git when it is removed below.
git init -q
git add -A
git -c gc.auto=0 commit -q -m "initial"

APPLIED=0

while read -r patch_file; do
  patch_path="$TMP_DIR/$patch_file"
  if [ ! -f "$patch_path" ]; then
    echo "Missing patch: $patch_file" >&2
    exit 1
  fi
  # git apply handles renames. Older distribution patches may need patch.
  if ! git apply --whitespace=nowarn "$patch_path" 2>/dev/null &&
    ! LC_ALL=C patch -p1 --no-backup-if-mismatch -s -f <"$patch_path"; then
    echo "Failed to apply: $patch_file" >&2
    exit 1
  fi
  APPLIED=$((APPLIED + 1))
done <"$TMP_DIR/patch-list.txt"

# Generate unified diff
echo ""
echo "Generating unified diff..."
cd "$TMP_DIR"

# Remove directories not needed for diff
rm -rf glibc-2.17-c758a686/.git
rm -rf glibc-2.17-c758a686.orig/{releng,rtkaio,c_stubs}
rm -rf glibc-2.17-c758a686/{releng,rtkaio,c_stubs}

# Use empty prefix so directory names a/b become the actual prefixes
# (git diff exits with 1 when the trees differ)
mv glibc-2.17-c758a686.orig a
mv glibc-2.17-c758a686 b
OUTPUT_DIR=$(mktemp -d "$PATCHES_DIR/.centos7-aggregate.XXXXXX")
if git diff --no-index --src-prefix= --dst-prefix= a b >"$OUTPUT_DIR/aggregate"; then
  echo "Generated patch is empty" >&2
  exit 1
else
  status=$?
  [ "$status" -eq 1 ] || exit "$status"
fi
mv -f "$OUTPUT_DIR/aggregate" "$OUTPUT_FILE"

SIZE=$(du -h "$OUTPUT_FILE" | cut -f1)

# Standalone patches that the aggregate now carries itself would fail to
# apply on top of it
echo ""
echo "Checking standalone patches..."
cd b
for p in "$PATCHES_DIR"/*; do
  [ "$(basename "$p")" = "$(basename "$OUTPUT_FILE")" ] && continue
  if ! patch -p1 --dry-run -f -s <"$p" 2>/dev/null && patch -p1 --dry-run -R -f -s <"$p" 2>/dev/null; then
    echo "WARNING: $(basename "$p") is now part of $(basename "$OUTPUT_FILE"), remove it"
  fi
done

echo ""
echo "=== Done ==="
echo "Output: $OUTPUT_FILE ($SIZE)"
echo "Applied $APPLIED/$PATCH_COUNT patches"
