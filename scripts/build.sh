#!/bin/bash

set -e

function ChToScriptFileDir() {
  cd "$(dirname "$0")"
}

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TARGETS_YAML="${SCRIPT_DIR}/targets.yaml"

XWIN_VER="0.10.0"

# Provision the Windows SDK headers/libs (build-time only, never shipped in
# the artifacts) with xwin, for the windows-msvc cpu_model builtins and the
# clang-cl link smoke test. Idempotent: a directory with .lc_ready is reused.
# Usage: GetWinSDK <sdk_dir>
function Sha256File() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d' ' -f1
  else
    shasum -a 256 "$1" | cut -d' ' -f1
  fi
}

function GetWinSDK() {
  local SDK_DIR="$1"
  if [ -e "${SDK_DIR}/.lc_ready" ]; then
    echo "windows sdk already provisioned: ${SDK_DIR}"
    return 0
  fi

  local XWIN=""
  if command -v xwin >/dev/null 2>&1; then
    XWIN="$(command -v xwin)"
  else
    mkdir -p "${SDK_DIR}/dl"
    local ASSET=""
    case "$(uname -s)/$(uname -m)" in
    Linux/x86_64) ASSET="xwin-${XWIN_VER}-x86_64-unknown-linux-musl.tar.gz" ;;
    Linux/aarch64) ASSET="xwin-${XWIN_VER}-aarch64-unknown-linux-musl.tar.gz" ;;
    esac
    if [ -n "${ASSET}" ]; then
      local URL="https://github.com/Jake-Shadle/xwin/releases/download/${XWIN_VER}"
      # A release asset answers 403 now and then; --retry alone tries again
      # after a timeout and after 408, 429 and 5xx only.
      curl -sSfL --retry 5 --retry-all-errors -o "${SDK_DIR}/dl/${ASSET}" "${URL}/${ASSET}"
      curl -sSfL --retry 5 --retry-all-errors -o "${SDK_DIR}/dl/${ASSET}.sha256" "${URL}/${ASSET}.sha256"
      local WANT GOT
      WANT="$(awk '{print $1}' "${SDK_DIR}/dl/${ASSET}.sha256")"
      GOT="$(Sha256File "${SDK_DIR}/dl/${ASSET}")"
      if [ "${WANT}" != "${GOT}" ]; then
        echo "error: xwin checksum mismatch for ${ASSET} (want ${WANT}, got ${GOT})"
        return 1
      fi
      tar -xzf "${SDK_DIR}/dl/${ASSET}" -C "${SDK_DIR}/dl"
      XWIN="$(find "${SDK_DIR}/dl" -type f -name xwin | head -n1)"
    elif command -v cargo >/dev/null 2>&1; then
      # no prebuilt for this host (darwin, other linux arches); build it once
      # into the sdk dir
      echo "installing xwin ${XWIN_VER} via cargo (one-time)"
      cargo install --root "${SDK_DIR}/cargo-root" --version "${XWIN_VER}" --locked xwin
      XWIN="${SDK_DIR}/cargo-root/bin/xwin"
    fi
    if [ -n "${XWIN}" ]; then
      chmod +x "${XWIN}"
    fi
  fi
  if [ -z "${XWIN}" ] || [ ! -x "${XWIN}" ]; then
    echo "error: xwin unavailable on this host; install xwin or cargo, or pre-provision a splat and export XWIN_SDK at it"
    return 1
  fi

  # x86_64+aarch64: headers are shared; libs are needed for the clang-cl
  # link smoke and cpu_model on both arches
  "${XWIN}" --accept-license --arch aarch64 --arch x86_64 -t 300 --http-retry 5 \
    --cache-dir "${SDK_DIR}/cache" splat --output "${SDK_DIR}/splat"
  rm -rf "${SDK_DIR}/cache" "${SDK_DIR}/dl"
  touch "${SDK_DIR}/.lc_ready"
  echo "windows sdk provisioned: ${SDK_DIR}"
}

# Standalone provisioning entry for the makefiles: scripts/build.sh --winsdk <dir>
if [ "$1" = "--winsdk" ]; then
  ChToScriptFileDir
  cd ..
  GetWinSDK "$2"
  exit $?
fi

# Parse YAML defaults section to get a default value
# Usage: GetYamlDefault KEY
function GetYamlDefault() {
  local key="$1"
  yq -r ".defaults.${key} // \"\"" "$TARGETS_YAML"
}

# Get target-specific config from YAML by ID or TARGET
# Usage: GetTargetConfig ID_OR_TARGET KEY
function GetTargetConfig() {
  local id_or_target="$1"
  local key="$2"
  # First try to find by ID, then by TARGET (use first match only)
  local result
  result=$(yq -r "[.targets[] | select(.ID == \"${id_or_target}\")] | .[0] | .${key} // \"\"" "$TARGETS_YAML")
  if [ -z "$result" ]; then
    result=$(yq -r "[.targets[] | select(.TARGET == \"${id_or_target}\")] | .[0] | .${key} // \"\"" "$TARGETS_YAML")
  fi
  echo "$result"
}

# Get TARGET from ID (returns the input if it's already a TARGET or if ID not found)
# Usage: GetTargetFromId ID_OR_TARGET
function GetTargetFromId() {
  local id_or_target="$1"
  local target
  # First try to find TARGET by ID
  target=$(yq -r ".targets[] | select(.ID == \"${id_or_target}\") | .TARGET // \"\"" "$TARGETS_YAML")
  if [ -n "$target" ]; then
    echo "$target"
  else
    # Assume it's already a TARGET
    echo "$id_or_target"
  fi
}

# Get all targets from YAML (returns ID if present, otherwise TARGET)
function GetAllTargets() {
  yq -r '.targets[] | .ID // .TARGET' "$TARGETS_YAML"
}

function Init() {
  cd ..
  DIST="dist"
  mkdir -p "$DIST"
  OIFS="$IFS"
  IFS=$'\n\t, '

  if [ "$(uname)" == "Darwin" ]; then
    MAKE="gmake"
    TMP_BIN_DIR="$(mktemp -d)"
    PATH="$TMP_BIN_DIR:$PATH"

    # clang and Homebrew GCC default the deployment target to the macOS release
    # of the build host, which keeps the host tools from loading on older systems
    export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-11.0}"

    # Create symlink for gmake/gnumake to ensure glibc configure finds the right version
    if [ -x "$(command -v gmake)" ]; then
      GMAKE_PATH="$(command -v gmake)"
      ln -s "$GMAKE_PATH" "$TMP_BIN_DIR/gnumake"
      ln -s "$GMAKE_PATH" "$TMP_BIN_DIR/make"
    fi

    if [ -x "$(command -v gsed)" ]; then
      SED_PATH="$(command -v gsed)"
      ln -s "$SED_PATH" "$TMP_BIN_DIR/sed"
    else
      echo "Warn: gsed not found"
      echo "Warn: when sed is not gnu version, it may cause build error"
      echo "Warn: you can install gsed with brew"
      echo "Warn: brew install gnu-sed"
      sleep 3
    fi

    if [ -x "$(command -v glibtool)" ]; then
      LIBTOOL_PATH="$(command -v glibtool)"
      ln -s "$LIBTOOL_PATH" "$TMP_BIN_DIR/libtool"
    else
      echo "Warn: glibtool not found"
      echo "Warn: when libtool is not gnu version, it may cause build error"
      echo "Warn: you can install libtool with brew"
      echo "Warn: brew install libtool"
      sleep 3
    fi

    if [ -x "$(command -v greadlink)" ]; then
      READLINK_PATH="$(command -v greadlink)"
      ln -s "$READLINK_PATH" "$TMP_BIN_DIR/readlink"
    else
      echo "Warn: greadlink not found"
      echo "Warn: when readlink is not gnu version, it may cause build error"
      echo "Warn: you can install coreutils with brew"
      echo "Warn: brew install coreutils"
      sleep 3
    fi

    if [ -x "$(command -v gfind)" ]; then
      FIND_PATH="$(command -v gfind)"
      ln -s "$FIND_PATH" "$TMP_BIN_DIR/find"
    else
      echo "Warn: gfind not found"
      echo "Warn: when find is not gnu version, it may cause build error"
      echo "Warn: you can install findutils with brew"
      echo "Warn: brew install findutils"
      sleep 3
    fi

    if [ -x "$(command -v gawk)" ]; then
      AWK_PATH="$(command -v gawk)"
      ln -s "$AWK_PATH" "$TMP_BIN_DIR/awk"
    else
      echo "Warn: gawk not found"
      echo "Warn: when awk is not gnu version, it may cause build error"
      echo "Warn: you can install gawk with brew"
      echo "Warn: brew install gawk"
      sleep 3
    fi

    if [ -x "$(command -v gpatch)" ]; then
      PATCH_PATH="$(command -v gpatch)"
      ln -s "$PATCH_PATH" "$TMP_BIN_DIR/patch"
    else
      echo "Warn: gpatch not found"
      echo "Warn: when patch is not gnu version, it may cause build error"
      echo "Warn: you can install gpatch with brew"
      echo "Warn: brew install gpatch"
      sleep 3
    fi

    # Check for bison version - glibc 2.40 requires bison >= 2.7
    BISON_PATH=""
    BISON_VERSION=""

    # First check Homebrew bison (usually newer)
    brew --prefix bison
    if [ -x "$(brew --prefix bison)/bin/bison" ]; then
      BISON_PATH="$(brew --prefix bison)/bin/bison"
      BISON_VERSION=$("$BISON_PATH" --version | head -n1 | grep -oE '[0-9]+\.[0-9]+' | head -n1)
    elif [ -x "$(command -v bison)" ]; then
      BISON_PATH="$(command -v bison)"
      BISON_VERSION=$("$BISON_PATH" --version | head -n1 | grep -oE '[0-9]+\.[0-9]+' | head -n1)
    fi

    if [ -n "$BISON_PATH" ] && [ -n "$BISON_VERSION" ]; then
      # Extract major and minor version
      BISON_MAJOR=$(echo "$BISON_VERSION" | cut -d. -f1)
      BISON_MINOR=$(echo "$BISON_VERSION" | cut -d. -f2)

      # Check if version is >= 2.7
      if [ "$BISON_MAJOR" -gt 2 ] || ([ "$BISON_MAJOR" -eq 2 ] && [ "$BISON_MINOR" -ge 7 ]); then
        ln -s "$BISON_PATH" "$TMP_BIN_DIR/bison"
        echo "Info: Using bison $BISON_VERSION from $BISON_PATH"
      else
        echo "Warn: bison version $BISON_VERSION is too old (need >= 2.7)"
        echo "Warn: glibc build requires bison >= 2.7"
        echo "Warn: Please manually install: brew install bison"
        echo "Warn: Then add to PATH: export PATH=\"/opt/homebrew/opt/bison/bin:\$PATH\""
        sleep 3
      fi
    else
      echo "Warn: bison not found"
      echo "Warn: glibc build requires bison >= 2.7"
      echo "Warn: Please manually install: brew install bison"
      echo "Warn: Then add to PATH: export PATH=\"/opt/homebrew/opt/bison/bin:\$PATH\""
      sleep 3
    fi

  else
    MAKE="make"
  fi

  # Read default values from targets.yaml
  {
    DEFAULT_CONFIG_SUB_REV="428664896cf9"
    DEFAULT_GCC_VER="$(GetYamlDefault GCC_VER)"
    DEFAULT_MUSL_VER="$(GetYamlDefault MUSL_VER)"
    DEFAULT_GLIBC_VER="$(GetYamlDefault GLIBC_VER)"
    DEFAULT_BINUTILS_VER="$(GetYamlDefault BINUTILS_VER)"
    DEFAULT_GMP_VER="$(GetYamlDefault GMP_VER)"
    DEFAULT_MPC_VER="$(GetYamlDefault MPC_VER)"
    DEFAULT_MPFR_VER="$(GetYamlDefault MPFR_VER)"
    DEFAULT_ISL_VER="$(GetYamlDefault ISL_VER)"
    DEFAULT_ZSTD_VER="$(GetYamlDefault ZSTD_VER)"
    DEFAULT_LINUX_VER="$(GetYamlDefault LINUX_VER)"
    DEFAULT_MINGW_VER="$(GetYamlDefault MINGW_VER)"
    DEFAULT_FREEBSD_VER="$(GetYamlDefault FREEBSD_VER)"
    DEFAULT_NETBSD_VER="$(GetYamlDefault NETBSD_VER)"
    DEFAULT_LLVM_VER="$(GetYamlDefault LLVM_VER)"
    DEFAULT_ZLIB_VER="$(GetYamlDefault ZLIB_VER)"
    DEFAULT_LIBXML2_VER="$(GetYamlDefault LIBXML2_VER)"

    if [ ! "$CONFIG_SUB_REV" ]; then
      CONFIG_SUB_REV="$DEFAULT_CONFIG_SUB_REV"
    fi
    if [ ! "$GCC_VER" ]; then
      GCC_VER="$DEFAULT_GCC_VER"
    fi
    if [ -z "${MUSL_VER+x}" ]; then
      MUSL_VER="$DEFAULT_MUSL_VER"
    fi
    if [ -z "${GLIBC_VER+x}" ]; then
      GLIBC_VER="$DEFAULT_GLIBC_VER"
    fi
    if [ ! "$BINUTILS_VER" ]; then
      BINUTILS_VER="$DEFAULT_BINUTILS_VER"
    fi
    if [ ! "$GMP_VER" ]; then
      GMP_VER="$DEFAULT_GMP_VER"
    fi
    if [ ! "$MPC_VER" ]; then
      MPC_VER="$DEFAULT_MPC_VER"
    fi
    if [ ! "$MPFR_VER" ]; then
      MPFR_VER="$DEFAULT_MPFR_VER"
    fi
    if [ -z "${ISL_VER+x}" ]; then
      ISL_VER="$DEFAULT_ISL_VER"
    fi
    if [ -z "${ZSTD_VER+x}" ]; then
      ZSTD_VER="$DEFAULT_ZSTD_VER"
    fi
    if [ -z "${LINUX_VER+x}" ]; then
      LINUX_VER="$DEFAULT_LINUX_VER"
    fi
    if [ -z "${MINGW_VER+x}" ]; then
      MINGW_VER="$DEFAULT_MINGW_VER"
    fi
    if [ -z "${FREEBSD_VER+x}" ]; then
      FREEBSD_VER="$DEFAULT_FREEBSD_VER"
    fi
    if [ -z "${NETBSD_VER+x}" ]; then
      NETBSD_VER="$DEFAULT_NETBSD_VER"
    fi
    if [ -z "${LLVM_VER+x}" ]; then
      LLVM_VER="$DEFAULT_LLVM_VER"
    fi
    if [ -z "${ZLIB_VER+x}" ]; then
      ZLIB_VER="$DEFAULT_ZLIB_VER"
    fi
    if [ -z "${LIBXML2_VER+x}" ]; then
      LIBXML2_VER="$DEFAULT_LIBXML2_VER"
    fi
  }
}

function Help() {
  echo "-h: help"
  echo "-a: enable archive"
  echo "-e: set compiler (gcc/clang; clang builds the LLVM toolchain)"
  echo "--winsdk <dir>: provision the build-time windows sdk via xwin and exit"
  echo "-T: targets file path or targets string"
  echo "-S: sources directory path"
  echo "-o: output dist directory path"
  echo "-I: use symlink mode for source extraction (faster, less disk usage, WARNING: may cause issues with glibc builds)"
  echo "-R: directory for storing .orig source files (useful when working dir is on tmpfs)"
  echo "-C: use china mirror"
  echo "-c: set CC"
  echo "-x: set CXX"
  echo "-d: set linker (e.g., mold, lld, gold)"
  echo "-n: with native build"
  echo "-N: only native build"
  echo "-H: HOST triplet for Canadian Cross build (e.g., x86_64-linux-musl)"
  echo "    Builds a cross-compiler that runs on HOST and targets TARGET"
  echo "    Requires HOST-gcc and TARGET-gcc in PATH (will auto-build if missing)"
  echo "-K: Canadian Cross only mode (require cross compilers in PATH, error if missing)"
  echo "-L: log to std"
  echo "-l: disable log to file"
  echo "-O: set optimize level"
  echo "-j: set job number"
  echo "-D: disable log print date prefix"
  echo "-P: disable log print target prefix"
  echo "-b: enable ccache"
  echo "CMAKE_OSX_ARCHITECTURES in the environment: the architectures of the clang tools on macOS,"
  echo "    as arm64;x86_64 for a universal build (the clang package of darwin-x86_64)"
}

function ParseArgs() {
  while getopts "hae:T:S:o:IR:Cc:x:d:nNH:KLlO:j:DPb" arg; do
    case $arg in
    h)
      Help
      exit 0
      ;;
    a)
      ENABLE_ARCHIVE="true"
      ;;
    e)
      COMPILER_MODE="$OPTARG"
      ;;
    T)
      TARGETS_FILE="$OPTARG"
      ;;
    S)
      SOURCES_DIR="$OPTARG"
      ;;
    o)
      DIST_DIR="$OPTARG"
      ;;
    I)
      COWPATCH_SYMLINK="true"
      ;;
    R)
      ORIG_DIR="$OPTARG"
      ;;
    C)
      USE_CHINA_MIRROR="true"
      ;;
    c)
      CC="$OPTARG"
      ;;
    x)
      CXX="$OPTARG"
      ;;
    d)
      LINKER="$OPTARG"
      ;;
    n)
      NATIVE_BUILD="true"
      ;;
    N)
      NATIVE_BUILD="true"
      ONLY_NATIVE_BUILD="true"
      ;;
    H)
      CANADIAN_HOST="$OPTARG"
      ;;
    K)
      CANADIAN_ONLY="true"
      ;;
    L)
      LOG_TO_STD="true"
      ;;
    l)
      DISABLE_LOG_TO_FILE="true"
      ;;
    O)
      OPTIMIZE_LEVEL="$OPTARG"
      ;;
    j)
      if [ "$OPTARG" -eq "$OPTARG" ] 2>/dev/null; then
        CPU_NUM="$OPTARG"
      else
        echo "cpu number must be number"
        exit 1
      fi
      ;;
    D)
      DISABLE_LOG_PRINT_DATE_PREFIX="true"
      ;;
    P)
      DISABLE_LOG_PRINT_TARGET_PREFIX="true"
      ;;
    b)
      CCACHE="ccache"
      ;;
    ?)
      echo "unkonw argument"
      exit 1
      ;;
    esac
  done
  shift $((OPTIND - 1))
  MORE_ARGS="$@"
}

function FixArgs() {
  # Check for conflicting options
  if [ -n "$CANADIAN_HOST" ] && [ -n "$NATIVE_BUILD" ]; then
    echo "Error: Cannot use both Canadian Cross (-H) and Native build (-n/-N) at the same time"
    exit 1
  fi

  if [ -n "$DIST_DIR" ]; then
    DIST="$DIST_DIR"
  fi
  mkdir -p "${DIST}"
  DIST="$(cd "$DIST" && pwd)"

  if [ ! "$CPU_NUM" ]; then
    CPU_NUM=$(nproc)
    if [ $? -ne 0 ]; then
      CPU_NUM=2
    fi
  fi

  echo "job nums: $CPU_NUM"

  # only support O2 and Os Oz
  case "$OPTIMIZE_LEVEL" in
  "s" | "z") ;;
  *)
    OPTIMIZE_LEVEL="2"
    ;;
  esac
}

function Date() {
  if [ "$DISABLE_LOG_PRINT_DATE_PREFIX" ]; then
    return
  fi
  echo "[$(date '+%H:%M:%S')] "
}

function WriteConfig() {
  # Read target-specific configuration from targets.yaml
  local USE_MUSL=""
  local USE_GLIBC=""
  local USE_FREEBSD=""
  local USE_NETBSD=""
  local USE_MINGW=""
  local USE_LINUX=""

  # Try to get target-specific values from YAML using BUILD_ID
  local YAML_MUSL_VER="$(GetTargetConfig "$BUILD_ID" MUSL_VER)"
  local YAML_GLIBC_VER="$(GetTargetConfig "$BUILD_ID" GLIBC_VER)"
  local YAML_FREEBSD_VER="$(GetTargetConfig "$BUILD_ID" FREEBSD_VER)"
  local YAML_NETBSD_VER="$(GetTargetConfig "$BUILD_ID" NETBSD_VER)"
  local YAML_MINGW_VER="$(GetTargetConfig "$BUILD_ID" MINGW_VER)"
  local YAML_GCC_VER="$(GetTargetConfig "$BUILD_ID" GCC_VER)"

  # Per-target GCC version override (takes precedence over default/CLI).
  # Kept in a local: mutating GCC_VER here would leak into every later
  # target of a multi-target run (and into the outer canadian config).
  local CFG_GCC_VER="$GCC_VER"
  if [ -n "$YAML_GCC_VER" ]; then
    CFG_GCC_VER="$YAML_GCC_VER"
  fi

  # Use YAML values if available, otherwise use defaults based on target type
  if [ -n "$YAML_MUSL_VER" ]; then
    USE_MUSL="$YAML_MUSL_VER"
    USE_LINUX="${LINUX_VER}"
  elif [ -n "$YAML_GLIBC_VER" ]; then
    USE_GLIBC="$YAML_GLIBC_VER"
    USE_LINUX="${LINUX_VER}"
  elif [ -n "$YAML_FREEBSD_VER" ]; then
    USE_FREEBSD="$YAML_FREEBSD_VER"
  elif [ -n "$YAML_NETBSD_VER" ]; then
    USE_NETBSD="$YAML_NETBSD_VER"
  elif [ -n "$YAML_MINGW_VER" ]; then
    USE_MINGW="$YAML_MINGW_VER"
  else
    # Fallback: determine libc type from target name
    if [[ "$TARGET" == *"mingw"* ]]; then
      USE_MINGW="${MINGW_VER}"
    elif [[ "$TARGET" == *"freebsd"* ]]; then
      USE_FREEBSD="${FREEBSD_VER}"
    elif [[ "$TARGET" == *"netbsd"* ]]; then
      USE_NETBSD="${NETBSD_VER}"
    elif [[ "$TARGET" == *"gnu"* ]] || [[ "$TARGET" == *"glibc"* ]]; then
      USE_GLIBC="${GLIBC_VER}"
      USE_LINUX="${LINUX_VER}"
    else
      USE_MUSL="${MUSL_VER}"
      USE_LINUX="${LINUX_VER}"
    fi
  fi

  cat >config.mak <<EOF
CONFIG_SUB_REV = ${CONFIG_SUB_REV}
TARGET = ${TARGET}
$(if [ -n "$HOST" ]; then echo "HOST = ${HOST}"; fi)
NATIVE = ${NATIVE}
OUTPUT = ${OUTPUT}
$(if [ -n "$SOURCES_DIR" ]; then echo "SOURCES = ${SOURCES_DIR}"; fi)
GCC_VER = ${CFG_GCC_VER}
MUSL_VER = ${USE_MUSL}
GLIBC_VER = ${USE_GLIBC}
FREEBSD_VER = ${USE_FREEBSD}
NETBSD_VER = ${USE_NETBSD}
MINGW_VER = ${USE_MINGW}
BINUTILS_VER = ${BINUTILS_VER}

GMP_VER = ${GMP_VER}
MPC_VER = ${MPC_VER}
MPFR_VER = ${MPFR_VER}
ISL_VER = ${ISL_VER}
ZSTD_VER = ${ZSTD_VER}
LINUX_VER = ${USE_LINUX}

# only work in cross build
# native build will find ${TARGET}-gcc ${TARGET}-g++ in env to build
ifneq (${CC}${CXX},)
CC = ${CC}
CXX = ${CXX}
endif

CHINA = ${USE_CHINA_MIRROR}

$(if [ -n "$OPTIMIZE_LEVEL" ] && [ "$OPTIMIZE_LEVEL" != "2" ]; then
    echo "COMMON_FLAGS += -O${OPTIMIZE_LEVEL}"
  fi)

$(if [ -n "$LINKER" ] && [ -z "$NATIVE" ] && [ -z "$HOST" ]; then
    echo "# Use custom linker for cross build only"
    echo "LDFLAGS += -fuse-ld=${LINKER}"
  fi)

CCACHE = ${CCACHE}

$(if [ -n "$COWPATCH_SYMLINK" ]; then echo "COWPATCH_EXTRACT = -I"; fi)
$(if [ -n "$ORIG_DIR" ]; then echo "ORIG_DIR = ${ORIG_DIR}"; fi)

EOF
  for arg in "$@"; do
    echo "$arg" >>config.mak
  done
}

# Write config.mak for the clang (LLVM) toolchain build.
# Clang mode is multi-target: the root Makefile nulls TARGET/GCC_VER/... when
# COMPILER=clang, so only the LLVM-side versions matter here.
function WriteClangConfig() {
  cat >config.mak <<EOF
COMPILER = clang
CONFIG_SUB_REV = ${CONFIG_SUB_REV}
OUTPUT = ${OUTPUT}
$(if [ -n "$SOURCES_DIR" ]; then echo "SOURCES = ${SOURCES_DIR}"; fi)
LLVM_VER = ${LLVM_VER}
MUSL_VER = ${MUSL_VER}
MINGW_VER = ${MINGW_VER}
$(if [ -n "$CANADIAN_HOST" ]; then echo "CLANG_HOST_TRIPLE = ${CANADIAN_HOST}"; fi)
$(if [ -n "$CMAKE_OSX_ARCHITECTURES" ]; then echo "CMAKE_OSX_ARCHITECTURES = ${CMAKE_OSX_ARCHITECTURES}"; fi)
LINUX_VER = ${LINUX_VER}
ZSTD_VER = ${ZSTD_VER}
ZLIB_VER = ${ZLIB_VER}
LIBXML2_VER = ${LIBXML2_VER}

# only work in cross build
# native build will find ${TARGET}-gcc ${TARGET}-g++ in env to build
ifneq (${CC}${CXX},)
CC = ${CC}
CXX = ${CXX}
endif

CHINA = ${USE_CHINA_MIRROR}

$(if [ -n "$OPTIMIZE_LEVEL" ] && [ "$OPTIMIZE_LEVEL" != "2" ]; then
    echo "COMMON_FLAGS += -O${OPTIMIZE_LEVEL}"
  fi)

CCACHE = ${CCACHE}

$(if [ -n "$COWPATCH_SYMLINK" ]; then echo "COWPATCH_EXTRACT = -I"; fi)
$(if [ -n "$ORIG_DIR" ]; then echo "ORIG_DIR = ${ORIG_DIR}"; fi)

EOF
  for arg in "$@"; do
    echo "$arg" >>config.mak
  done
}

# Check if cross compiler exists for given ID or TARGET
# Usage: CheckCrossCompiler ID_OR_TARGET
# Returns: 0 if found, 1 if not found
# A toolchain in the dist directory comes before one in PATH, as in the
# native build; it is added to PATH when found there.
function CheckCrossCompiler() {
  local ID_OR_TARGET="$1"
  local TRIPLET="$(GetTargetFromId "$ID_OR_TARGET")"
  local GCC_NAME="${TRIPLET}-gcc"

  # Check if exists in dist directory
  local CROSS_OUTPUT="${DIST}/${DIST_NAME_PREFIX}${ID_OR_TARGET}-cross${CROSS_DIST_NAME_SUFFIX}"
  if [ -x "$CROSS_OUTPUT/bin/$GCC_NAME" ]; then
    export PATH="$CROSS_OUTPUT/bin:$PATH"
    echo "Found cross compiler in dist: $CROSS_OUTPUT/bin/$GCC_NAME"
    return 0
  fi

  # Then check if already in PATH
  if command -v "$GCC_NAME" &>/dev/null; then
    echo "Found cross compiler in PATH: $GCC_NAME"
    return 0
  fi

  echo "Cross compiler not found: $GCC_NAME"
  return 1
}

# The target libraries of a native or a Canadian toolchain are compiled by
# the cross compiler of the target. Say so when it is another GCC version
# than the one being built: libgcc of x86 targets needs bits that the
# cpuid.h of a newer compiler dropped, and the build stops there.
# Usage: NoteTargetCompilerVersion <cross compiler of the target>
function NoteTargetCompilerVersion() {
  local GCC_BIN="$1"
  local TRIPLET="$(GetTargetFromId "$BUILD_ID")"
  local WANTED_VER="$(GetTargetConfig "$BUILD_ID" GCC_VER)"
  [ -n "$WANTED_VER" ] || WANTED_VER="$GCC_VER"
  # GCC 7 and later print the full version to -dumpfullversion only
  local FOUND_VER="$("$GCC_BIN" -dumpfullversion 2>/dev/null || true)"
  [ -n "$FOUND_VER" ] || FOUND_VER="$("$GCC_BIN" -dumpversion 2>/dev/null || true)"
  if [ -n "$FOUND_VER" ] && [ "$FOUND_VER" != "$WANTED_VER" ]; then
    echo "WARNING: ${TRIPLET}-gcc is GCC ${FOUND_VER}, and GCC ${WANTED_VER} is being built."
    echo "         The target libraries are compiled by that compiler. Build the cross"
    echo "         toolchain of GCC ${WANTED_VER} first and give this build the"
    echo "         CROSS_DIST_NAME_SUFFIX of it."
  fi
}

# Build a cross compiler for the given ID or TARGET
# Usage: BuildCrossCompiler ID_OR_TARGET
function BuildCrossCompiler() {
  local ID_OR_TARGET="$1"
  local TRIPLET="$(GetTargetFromId "$ID_OR_TARGET")"
  local CROSS_OUTPUT="${DIST}/${DIST_NAME_PREFIX}${ID_OR_TARGET}-cross${CROSS_DIST_NAME_SUFFIX}"

  echo "========================================"
  echo "Auto-building cross compiler for: $ID_OR_TARGET (TARGET=$TRIPLET)"
  echo "========================================"

  # Save current state
  local SAVED_CANADIAN_HOST="$CANADIAN_HOST"
  local SAVED_NATIVE_BUILD="$NATIVE_BUILD"
  local SAVED_ONLY_NATIVE_BUILD="$ONLY_NATIVE_BUILD"

  # Clear Canadian mode for this build
  CANADIAN_HOST=""
  NATIVE_BUILD=""
  ONLY_NATIVE_BUILD=""

  # Build the cross compiler using the same logic as normal cross build
  Build "$ID_OR_TARGET"

  # Restore state
  CANADIAN_HOST="$SAVED_CANADIAN_HOST"
  NATIVE_BUILD="$SAVED_NATIVE_BUILD"
  ONLY_NATIVE_BUILD="$SAVED_ONLY_NATIVE_BUILD"

  # Add to PATH
  if [ -d "$CROSS_OUTPUT/bin" ]; then
    export PATH="$CROSS_OUTPUT/bin:$PATH"
    echo "Added $CROSS_OUTPUT/bin to PATH"
    return 0
  else
    echo "Failed to build cross compiler for $ID_OR_TARGET"
    return 1
  fi
}

# Ensure cross compiler exists, build if missing
# Usage: EnsureCrossCompiler ID_OR_TARGET
function EnsureCrossCompiler() {
  local ID_OR_TARGET="$1"

  if CheckCrossCompiler "$ID_OR_TARGET"; then
    return 0
  fi

  echo "Cross compiler for $ID_OR_TARGET not found, attempting to build..."
  BuildCrossCompiler "$ID_OR_TARGET"
}

function TestCrossCC() {
  COMPILER="$@"
  if [ -z "$COMPILER" ]; then
    echo "no compiler"
    return 1
  fi
  echo "test cross compiler: $COMPILER"
  if ! echo '#include <stdio.h>
int main()
{
    printf("hello world\\n");
    return 0;
}
' | $COMPILER -x c - -o buildtest; then
    echo "test cross compiler error"
    return 1
  else
    rm buildtest*
    echo "test cross compiler success"
    return
  fi
}

# gcc-mode smoke: the shipped <target>-gcc must compile and link a program
# (mingw output must be a PE executable). Cross dists only: canadian dists
# are host-foreign binaries and cannot run here.
# Usage: GccSmoke <dist_dir>
function GccSmoke() {
  local SMOKE_CC="$1/bin/${TARGET}-gcc"
  if [ ! -x "$SMOKE_CC" ]; then
    echo "gcc smoke: ${SMOKE_CC} not found, skipping"
    return 0
  fi
  if ! echo 'int main(void){return 0;}' | "$SMOKE_CC" -x c - -o gcc-smoke.out; then
    echo "gcc smoke error: ${TARGET}-gcc cannot compile and link"
    rm -f gcc-smoke.out
    return 1
  fi
  case "$TARGET" in
  *-w64-mingw32)
    if ! file gcc-smoke.out | grep -q "PE.*Windows"; then
      echo "gcc smoke error: ${TARGET} output is not a PE executable"
      rm -f gcc-smoke.out
      return 1
    fi
    ;;
  esac
  rm -f gcc-smoke.out
  echo "gcc smoke OK (${TARGET})"
}

# The Mach-O files of a dist for a macOS host must be of the architecture of
# the host alone: a Canadian build compiles the host side with the wrappers
# over the tools of Xcode (scripts/darwin-host-wrappers.sh), and a tool they
# do not cover turns out a file of the machine. The compiler cannot run here,
# so this is all a build for a macOS host checks. A host that is not macOS
# has no Mach-O file, whatever its architecture: the Linux and mingw hosts
# of x86_64 and aarch64 are left alone.
# Usage: MachOArchSmoke <dist_dir> <host>
function MachOArchSmoke() {
  local arch
  case "$2" in
    x86_64-*darwin*) arch=x86_64 ;;
    aarch64-*darwin* | arm64-*darwin*) arch=arm64 ;;
    *) return 0 ;;
  esac
  local macho bad
  macho=$(find "$1" -type f -exec file {} + | grep 'Mach-O' || true)
  if [ -z "$macho" ]; then
    echo "macos host smoke error: no Mach-O file in $1"
    return 1
  fi
  # a line of file ends with the architecture; a universal file names more than one
  bad=$({ grep -v -E " ${arch}\$" <<<"$macho"; grep 'universal' <<<"$macho"; } | grep . || true)
  if [ -n "$bad" ]; then
    echo "macos host smoke error: Mach-O files that are not $arch alone:"
    echo "$bad"
    return 1
  fi
  echo "macos host smoke OK ($arch, $(wc -l <<<"$macho" | tr -d ' ') Mach-O files)"
}

function TestCrossCXX() {
  COMPILER="$@"
  if [ -z "$COMPILER" ]; then
    echo "no compiler"
    return 1
  fi
  echo "test cross compiler: $COMPILER"
  if ! echo '#include <iostream>
int main()
{
    std::cout << "hello world" << std::endl;
    return 0;
}
' | $COMPILER -x c++ - -o buildtest; then
    echo "test cross compiler error"
    return 1
  else
    rm buildtest*
    echo "test cross compiler success"
    return
  fi
}

# Run make with logging
# Usage: RunMake <dist_name> <log_file> <log_prefix>
function RunMake() {
  local DIST_NAME="$1"
  local LOG_FILE="$2"
  local LOG_PREFIX="$3"
  local EXIT_CODE

  $MAKE clean
  rm -rf "${DIST_NAME}" "${LOG_FILE}"

  # Fast path: when output is just passed through unchanged, skip the pipe
  if [ "$LOG_TO_STD" ] && [ "$DISABLE_LOG_TO_FILE" ] && [ "$DISABLE_LOG_PRINT_TARGET_PREFIX" ] && [ "$DISABLE_LOG_PRINT_DATE_PREFIX" ]; then
    set +e
    $MAKE -j${CPU_NUM} $MORE_ARGS 2>&1 && $MAKE $MORE_ARGS -j1 install 2>&1
    EXIT_CODE=$?
    set -e
  else
    while IFS= read -r line; do
      local CURRENT_DATE=$(Date)
      if [ "$LOG_TO_STD" ]; then
        if [ "$DISABLE_LOG_PRINT_TARGET_PREFIX" ]; then
          echo "${CURRENT_DATE}$line"
        else
          echo "${CURRENT_DATE}${LOG_PREFIX}: $line"
        fi
      fi
      if [ ! "$DISABLE_LOG_TO_FILE" ]; then
        echo "${CURRENT_DATE}$line" >>"${LOG_FILE}"
      fi
    done < <(
      set +e
      $MAKE -j${CPU_NUM} $MORE_ARGS 2>&1 && $MAKE $MORE_ARGS -j1 install 2>&1
      echo $? >"${DIST_NAME}.exit"
      set -e
    )
    read EXIT_CODE <"${DIST_NAME}.exit"
    rm "${DIST_NAME}.exit"
  fi

  return $EXIT_CODE
}

function Build() {
  local BUILD_ID="$1"
  local TARGET="$(GetTargetFromId "$BUILD_ID")"

  # Warn about -I mode with glibc targets
  if [ -n "$COWPATCH_SYMLINK" ]; then
    local YAML_GLIBC_VER="$(GetTargetConfig "$BUILD_ID" GLIBC_VER)"
    if [ -n "$YAML_GLIBC_VER" ] || [[ "$TARGET" == *"gnu"* ]] || [[ "$TARGET" == *"glibc"* ]]; then
      echo "WARNING: -I (symlink) mode may cause build issues with glibc targets due to"
      echo "         timestamp handling in glibc's tunable generation. Consider using -C (copy) mode instead."
      sleep 2
    fi
  fi

  local DIST_NAME="${DIST}/${DIST_NAME_PREFIX}${BUILD_ID}"
  local CROSS_DIST_NAME="${DIST_NAME}-cross${CROSS_DIST_NAME_SUFFIX}"
  local NATIVE_DIST_NAME="${DIST_NAME}-native${NATIVE_DIST_NAME_SUFFIX}"
  local CANADIAN_DIST_NAME="${DIST_NAME}-canadian-${CANADIAN_HOST}${CANADIAN_DIST_NAME_SUFFIX}"

  # Canadian Cross build
  if [ -n "$CANADIAN_HOST" ]; then
    # CANADIAN_HOST can be an ID (e.g., s390x-linux-gnu-2.31) or a TARGET triplet
    local HOST_ID="$CANADIAN_HOST"
    local HOST_TARGET="$(GetTargetFromId "$CANADIAN_HOST")"

    echo "========================================"
    echo "Canadian Cross Build"
    echo "  HOST:   $HOST_ID -> $HOST_TARGET (compiler runs on this)"
    echo "  TARGET: $BUILD_ID -> $TARGET (compiler outputs for this)"
    echo "========================================"

    # Check/build required cross compilers
    # 1. HOST cross compiler (BUILD -> HOST)
    # a macOS host has no cross toolchain of its own on a Mac: the wrappers
    # over the tools of Xcode stand in for it
    if ! CheckCrossCompiler "$HOST_ID" && [[ "$HOST_TARGET" == *-apple-darwin ]]; then
      echo "No cross compiler for the macOS host $HOST_TARGET: making the wrappers over the tools of Xcode"
      bash "${SCRIPT_DIR}/darwin-host-wrappers.sh" "$HOST_TARGET" \
        "${DIST}/${DIST_NAME_PREFIX}${HOST_ID}-cross${CROSS_DIST_NAME_SUFFIX}"
    fi
    if ! CheckCrossCompiler "$HOST_ID"; then
      if [ -n "$CANADIAN_ONLY" ]; then
        echo "Error: HOST cross compiler not found: ${HOST_TARGET}-gcc"
        echo "Canadian-only mode (-K) requires cross compilers in PATH"
        exit 1
      fi
      echo "Need to build HOST cross compiler first..."
      BuildCrossCompiler "$HOST_ID" || {
        echo "Failed to build HOST cross compiler"
        exit 1
      }
    fi

    # 2. TARGET cross compiler (BUILD -> TARGET)
    if ! CheckCrossCompiler "$BUILD_ID"; then
      if [ -n "$CANADIAN_ONLY" ]; then
        echo "Error: TARGET cross compiler not found: ${TARGET}-gcc"
        echo "Canadian-only mode (-K) requires cross compilers in PATH"
        exit 1
      fi
      echo "Need to build TARGET cross compiler first..."
      BuildCrossCompiler "$BUILD_ID" || {
        echo "Failed to build TARGET cross compiler"
        exit 1
      }
    fi

    echo "build canadian cross ${DIST_NAME_PREFIX}${BUILD_ID} (HOST=${HOST_TARGET}, TARGET=${TARGET}) to ${CANADIAN_DIST_NAME}"
    NoteTargetCompilerVersion "${CROSS_DIST_NAME}/bin/${TARGET}-gcc"
    # Pass the actual HOST triplet (not the ID) to Makefile
    OUTPUT="${CANADIAN_DIST_NAME}" HOST="${HOST_TARGET}" NATIVE="" WriteConfig "export PATH=$PATH"

    if RunMake "${CANADIAN_DIST_NAME}" "${CANADIAN_DIST_NAME}.log" "${DIST_NAME_PREFIX}${TARGET}-canadian"; then
      MachOArchSmoke "${CANADIAN_DIST_NAME}" "${HOST_TARGET}" || exit 1
      echo "build canadian cross ${DIST_NAME_PREFIX}${TARGET} success"
      echo "Note: The produced compiler runs on ${HOST_TARGET} and targets ${TARGET}"
    else
      local EXIT_CODE=$?
      if [ ! "$LOG_TO_STD" ]; then
        tail -n 3000 "${CANADIAN_DIST_NAME}.log"
        echo "full build log: ${CANADIAN_DIST_NAME}.log"
      fi
      echo "build canadian cross ${DIST_NAME_PREFIX}${TARGET} error"
      exit $EXIT_CODE
    fi

    if [ "$ENABLE_ARCHIVE" ]; then
      tar -zcf "${CANADIAN_DIST_NAME}.tgz" -C "${CANADIAN_DIST_NAME}" .
      echo "package ${CANADIAN_DIST_NAME} to ${CANADIAN_DIST_NAME}.tgz success"
      if [[ $HOST_TARGET =~ mingw ]]; then
        # Remove circular symlinks (e.g., usr -> .) before zip
        find "${CANADIAN_DIST_NAME}" -type l -lname '.' -delete
        (cd "${CANADIAN_DIST_NAME}" && zip -rq "${CANADIAN_DIST_NAME}.zip" .)
        echo "package ${CANADIAN_DIST_NAME} to ${CANADIAN_DIST_NAME}.zip success"
      fi
    fi

    return 0
  fi

  # Cross build
  if [ ! "$ONLY_NATIVE_BUILD" ]; then
    echo "build cross ${DIST_NAME_PREFIX}${BUILD_ID} (TARGET=${TARGET}) to ${CROSS_DIST_NAME}"
    OUTPUT="${CROSS_DIST_NAME}" HOST="" NATIVE="" WriteConfig "export PATH=$PATH"

    if RunMake "${CROSS_DIST_NAME}" "${CROSS_DIST_NAME}.log" "${DIST_NAME_PREFIX}${TARGET}-cross"; then
      echo "build cross ${DIST_NAME_PREFIX}${TARGET} success"
      GccSmoke "${CROSS_DIST_NAME}"
      TestCrossCC "${CROSS_DIST_NAME}/bin/${TARGET}-gcc"
      TestCrossCXX "${CROSS_DIST_NAME}/bin/${TARGET}-g++"
      TestCrossCC "${CROSS_DIST_NAME}/bin/${TARGET}-gcc -static --static"
      TestCrossCXX "${CROSS_DIST_NAME}/bin/${TARGET}-g++ -static --static"
    else
      local EXIT_CODE=$?
      if [ ! "$LOG_TO_STD" ]; then
        tail -n 3000 "${CROSS_DIST_NAME}.log"
        echo "full build log: ${CROSS_DIST_NAME}.log"
      fi
      echo "build cross ${DIST_NAME_PREFIX}${TARGET} error"
      exit $EXIT_CODE
    fi

    if [ "$ENABLE_ARCHIVE" ]; then
      tar -zcf "${CROSS_DIST_NAME}.tgz" -C "${CROSS_DIST_NAME}" .
      echo "package ${CROSS_DIST_NAME} to ${CROSS_DIST_NAME}.tgz success"
    fi
  fi

  # Native build
  if [ "$NATIVE_BUILD" ]; then
    echo "build native ${DIST_NAME_PREFIX}${TARGET} to ${NATIVE_DIST_NAME}"
    NoteTargetCompilerVersion "${CROSS_DIST_NAME}/bin/${TARGET}-gcc"
    OUTPUT="${NATIVE_DIST_NAME}" HOST="" NATIVE="true" WriteConfig "export PATH=${CROSS_DIST_NAME}/bin:$PATH"

    if RunMake "${NATIVE_DIST_NAME}" "${NATIVE_DIST_NAME}.log" "${DIST_NAME_PREFIX}${TARGET}-native"; then
      echo "build native ${DIST_NAME_PREFIX}${TARGET} success"
    else
      local EXIT_CODE=$?
      if [ ! "$LOG_TO_STD" ]; then
        tail -n 3000 "${NATIVE_DIST_NAME}.log"
        echo "full build log: ${NATIVE_DIST_NAME}.log"
      fi
      echo "build native ${DIST_NAME_PREFIX}${TARGET} error"
      exit $EXIT_CODE
    fi

    if [ "$ENABLE_ARCHIVE" ]; then
      tar -zcf "${NATIVE_DIST_NAME}.tgz" -C "${NATIVE_DIST_NAME}" .
      echo "package ${NATIVE_DIST_NAME} to ${NATIVE_DIST_NAME}.tgz success"
      if [[ $TARGET =~ mingw ]]; then
        # Remove circular symlinks (e.g., usr -> .) before zip
        find "${NATIVE_DIST_NAME}" -type l -lname '.' -delete
        (cd "${NATIVE_DIST_NAME}" && zip -rq "${NATIVE_DIST_NAME}.zip" .)
        echo "package ${NATIVE_DIST_NAME} to ${NATIVE_DIST_NAME}.zip success"
      fi
    fi
  fi
}

# Build the multi-target LLVM/clang toolchain (COMPILER=clang).
# The artifact carries clang-cl/lld-link (MSVC ABI capable) plus the
# per-target musl sysroots and llvm binutils symlinks.
function BuildClang() {
  local DIST_NAME="${DIST}/clang"

  # -H selects the windows host for the cross-compiled distribution
  if [ -n "$CANADIAN_HOST" ]; then
    case "$CANADIAN_HOST" in
    x86_64-w64-mingw32 | aarch64-w64-mingw32) ;;
    *)
      echo "error: clang mode -H must be a mingw host (x86_64-w64-mingw32 or aarch64-w64-mingw32), got: ${CANADIAN_HOST}"
      exit 1
      ;;
    esac
  fi
  # a compiler for both architectures of macOS (scripts/darwin-host-wrappers.sh
  # with universal-apple-darwin) builds LLVM for the architectures cmake is
  # told of; without them the package would run on the machine alone
  case "${CC}" in
    universal-apple-darwin-*)
      if [ -z "$CMAKE_OSX_ARCHITECTURES" ]; then
        echo "error: the compiler ${CC} is universal, but CMAKE_OSX_ARCHITECTURES names no architecture"
        exit 1
      fi
      ;;
  esac

  echo "========================================"
  echo "Clang Toolchain Build (LLVM ${LLVM_VER})"
  echo "========================================"
  echo "build clang toolchain to ${DIST_NAME}"
  OUTPUT="${DIST_NAME}" WriteClangConfig "export PATH=$PATH"

  # Windows SDK (headers + import libs) for the msvc-target cpu_model
  # builtins and the clang-cl link smoke; used at build time only. A
  # pre-provisioned XWIN_SDK (e.g. for hosts without an xwin prebuilt) is
  # honored as-is.
  export XWIN_SDK="${XWIN_SDK:-${PWD}/xwin-sdk}"
  GetWinSDK "${XWIN_SDK}"

  if RunMake "${DIST_NAME}" "${DIST_NAME}.log" "clang"; then
    echo "build clang toolchain success"
    # a universal build: every tool carries each architecture cmake was asked for
    if [ -n "$CMAKE_OSX_ARCHITECTURES" ]; then
      local tool arch
      for tool in clang clang++ clang-cl lld ld.lld llvm-ar llvm-ranlib; do
        for arch in ${CMAKE_OSX_ARCHITECTURES//;/ }; do
          if ! lipo -archs "${DIST_NAME}/clang/bin/${tool}" | grep -qw "${arch}"; then
            echo "macos arch smoke error: clang/bin/${tool} is not built for ${arch}"
            return 1
          fi
        done
      done
      echo "macos arch smoke OK (${CMAKE_OSX_ARCHITECTURES})"
    fi
    for tool in clang-cl lld-link ld.lld llvm-rc llvm-dlltool; do
      if [ ! -e "${DIST_NAME}/clang/bin/${tool}" ]; then
        echo "warning: ${tool} missing from clang/bin"
      fi
    done
    # Tools the build systems look for beside clang-cl (CMake names llvm-lib
    # first as its archiver and llvm-mt as its tool of manifests, the cc
    # crate looks for llvm-lib) and under the name of the target: readelf
    # and addr2line for the scripts of projects, clang-scan-deps for the
    # modules of C++20 under CMake. The demangler is named cxxfilt under a
    # target, as llvm-cxxfilt is spelled.
    for tool in llvm-lib llvm-mt llvm-readelf llvm-addr2line llvm-cxxfilt clang-scan-deps; do
      if [ ! -e "${DIST_NAME}/clang/bin/${tool}" ]; then
        echo "clang tools smoke: ${tool} missing from clang/bin"
        return 1
      fi
    done
    for name in readelf addr2line cxxfilt clang-scan-deps; do
      for tgt in x86_64-linux-musl x86_64-w64-mingw32; do
        if [ ! -e "${DIST_NAME}/bin/${tgt}-${name}" ]; then
          echo "clang tools smoke: ${tgt}-${name} missing from bin"
          return 1
        fi
      done
    done
    "${DIST_NAME}/bin/x86_64-linux-musl-readelf" --version >/dev/null 2>&1 && \
      "${DIST_NAME}/bin/x86_64-w64-mingw32-addr2line" --version >/dev/null 2>&1 && \
      "${DIST_NAME}/bin/x86_64-linux-musl-cxxfilt" </dev/null >/dev/null 2>&1 && \
      "${DIST_NAME}/clang/bin/clang-scan-deps" --version >/dev/null 2>&1 && \
      "${DIST_NAME}/clang/bin/llvm-mt" -help >/dev/null 2>&1 || {
        echo "clang tools smoke: readelf, addr2line, cxxfilt, clang-scan-deps or llvm-mt do not run"
        return 1
      }
    # llvm-mt merges manifests. A tool built without libxml2 runs, answers
    # its help and says "no libxml2" to the first manifest.
    printf '%s\n' \
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>' \
      '<assembly xmlns="urn:schemas-microsoft-com:asm.v1" manifestVersion="1.0">' \
      '  <assemblyIdentity type="win32" name="clang-manifest-smoke" version="1.0.0.0"/>' \
      '</assembly>' >"${DIST_NAME}/manifest-smoke.manifest"
    "${DIST_NAME}/clang/bin/llvm-mt" -manifest "${DIST_NAME}/manifest-smoke.manifest" \
        "-out:${DIST_NAME}/manifest-smoke.out" && \
      grep -q 'name="clang-manifest-smoke"' "${DIST_NAME}/manifest-smoke.out" || {
        echo "clang tools smoke: llvm-mt does not merge manifests"
        rm -f "${DIST_NAME}/manifest-smoke.manifest" "${DIST_NAME}/manifest-smoke.out"
        return 1
      }
    [ -e "${DIST_NAME}/bin/mt.exe" ] && [ "$(readlink "${DIST_NAME}/bin/mt.exe")" = "../clang/bin/llvm-mt" ] || {
        echo "clang tools smoke: bin/mt.exe does not lead to llvm-mt"
        rm -f "${DIST_NAME}/manifest-smoke.manifest" "${DIST_NAME}/manifest-smoke.out"
        return 1
      }
    rm -f "${DIST_NAME}/manifest-smoke.out"
    # the texts of the licenses travel with the binaries
    for f in share/licenses/llvm/LICENSE.TXT share/licenses/clang/LICENSE.TXT share/licenses/lld/LICENSE.TXT \
             share/licenses/libcxx/LICENSE.TXT share/licenses/libcxxabi/LICENSE.TXT share/licenses/libunwind/LICENSE.TXT \
             share/licenses/compiler-rt/LICENSE.TXT share/licenses/openmp/LICENSE.TXT share/licenses/musl/COPYRIGHT \
             share/licenses/zlib/LICENSE share/licenses/zstd/LICENSE share/licenses/zstd/COPYING \
             share/licenses/libxml2/Copyright share/licenses/linux-headers/GPL-2.0 \
             share/licenses/linux-headers/Linux-syscall-note; do
      if [ ! -s "${DIST_NAME}/${f}" ]; then
        echo "license texts smoke: ${f} missing or empty"
        return 1
      fi
    done
    # MSVC-ABI smoke: link a real exe per msvc target against the build-time
    # xwin SDK so the resource-dir builtins and the CRT link set are exercised.
    # '--' stops clang-cl from parsing the leading-slash absolute path as an
    # MSVC option. The manifest comes in through /MANIFESTINPUT, which sends
    # lld-link to mt.exe: the link fails when the name is not in the PATH or
    # the tool behind it merges nothing.
    local SPLAT="${XWIN_SDK}/splat"
    local sm_arch sm_machine
    for t in x86_64-pc-windows-msvc aarch64-pc-windows-msvc; do
      case "$t" in
      x86_64*) sm_arch=x86_64 sm_machine=x64 ;;
      aarch64*) sm_arch=aarch64 sm_machine=arm64 ;;
      esac
      printf 'int main(void){return 0;}\n' >"${DIST_NAME}/clangcl-smoke.c"
      "${DIST_NAME}/clang/bin/clang-cl" /nologo --target=$t /c "/Fo:${DIST_NAME}/clangcl-smoke.obj" -- "${DIST_NAME}/clangcl-smoke.c"
      PATH="${DIST_NAME}/bin:${PATH}" "${DIST_NAME}/clang/bin/lld-link" /nologo /machine:$sm_machine /subsystem:console /entry:mainCRTStartup \
        "/out:${DIST_NAME}/clangcl-smoke.exe" "${DIST_NAME}/clangcl-smoke.obj" /MANIFEST:EMBED "/MANIFESTINPUT:${DIST_NAME}/manifest-smoke.manifest" \
        "${DIST_NAME}/clang/lib/clang/${LLVM_VER%%.*}/lib/$t/clang_rt.builtins.lib" \
        "/libpath:${SPLAT}/crt/lib/${sm_arch}" "/libpath:${SPLAT}/sdk/lib/ucrt/${sm_arch}" "/libpath:${SPLAT}/sdk/lib/um/${sm_arch}" \
        libcmt.lib libvcruntime.lib libucrt.lib || {
        echo "clang-cl link smoke: $t did not link with a manifest in the input"
        rm -f "${DIST_NAME}/clangcl-smoke.c" "${DIST_NAME}/clangcl-smoke.obj" "${DIST_NAME}/clangcl-smoke.exe"
        return 1
      }
      file "${DIST_NAME}/clangcl-smoke.exe" | grep -q "PE.*Windows" || {
        echo "clang-cl link smoke: $t output is not a PE executable"
        rm -f "${DIST_NAME}/clangcl-smoke.c" "${DIST_NAME}/clangcl-smoke.obj" "${DIST_NAME}/clangcl-smoke.exe"
        return 1
      }
      # the manifest is in the resources of the executable, as the text it was
      "${DIST_NAME}/clang/bin/llvm-readobj" --coff-resources "${DIST_NAME}/clangcl-smoke.exe" 2>/dev/null | grep -q "RT_MANIFEST" ||
        grep -a -q 'name="clang-manifest-smoke"' "${DIST_NAME}/clangcl-smoke.exe" || {
        echo "clang-cl link smoke: $t output carries no manifest"
        rm -f "${DIST_NAME}/clangcl-smoke.c" "${DIST_NAME}/clangcl-smoke.obj" "${DIST_NAME}/clangcl-smoke.exe"
        return 1
      }
      rm -f "${DIST_NAME}/clangcl-smoke.c" "${DIST_NAME}/clangcl-smoke.obj" "${DIST_NAME}/clangcl-smoke.exe"
    done
    rm -f "${DIST_NAME}/manifest-smoke.manifest"
    echo "clang-cl link smoke OK"
    # CMake with clang-cl: it takes the archiver and the tool of manifests
    # from beside the compiler, llvm-lib and llvm-mt first. A project with a
    # static library is configured and built through them. As in the Windows
    # test, the compiler is tried on a static library too, so that the
    # project needs no SDK. The exit of the configure tells little: with no
    # archiver beside the compiler CMake settles for a missing one without a
    # word, so the cache and the library are looked at. The exit of the run
    # is taken here: under set -e a subshell that fails would end the script
    # before its logs are read.
    local DIST_ABS
    DIST_ABS=$(cd "${DIST_NAME}" && pwd)
    rm -rf "${DIST_NAME}/cmake-cl-smoke" && mkdir -p "${DIST_NAME}/cmake-cl-smoke/src"
    printf 'cmake_minimum_required(VERSION 3.16)\nproject(greeting C)\nadd_library(greeting STATIC greeting.c)\n' >"${DIST_NAME}/cmake-cl-smoke/src/CMakeLists.txt"
    printf 'int greeting(void){return 1;}\n' >"${DIST_NAME}/cmake-cl-smoke/src/greeting.c"
    local made=1
    (cd "${DIST_NAME}/cmake-cl-smoke" && \
      cmake -S src -B build -G Ninja -Wno-dev -DCMAKE_SYSTEM_NAME=Windows \
        -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY \
        -DCMAKE_C_COMPILER="${DIST_ABS}/clang/bin/clang-cl" \
        -DCMAKE_C_COMPILER_TARGET=x86_64-pc-windows-msvc \
        -DCMAKE_RC_COMPILER="${DIST_ABS}/clang/bin/llvm-rc" \
        -DCMAKE_LINKER="${DIST_ABS}/clang/bin/lld-link" \
        -DCMAKE_MT="${DIST_ABS}/clang/bin/llvm-mt" >cmake.log 2>&1 && \
      ninja -C build >ninja.log 2>&1) || made=0
    if [ "${made}" = 1 ] && \
       grep -q -x -F "CMAKE_AR:FILEPATH=${DIST_ABS}/clang/bin/llvm-lib" "${DIST_NAME}/cmake-cl-smoke/build/CMakeCache.txt" && \
       [ -n "$(find "${DIST_NAME}/cmake-cl-smoke/build" -name greeting.lib)" ]; then
      rm -rf "${DIST_NAME}/cmake-cl-smoke"
    else
      echo "clang-cl cmake smoke: CMake did not take llvm-lib as its archiver, or the library was not made"
      for log in cmake.log ninja.log; do
        [ -f "${DIST_NAME}/cmake-cl-smoke/${log}" ] || continue
        echo "--- ${log}"
        grep -n -A4 -m4 -E 'CMake Error|rror:|not found|No such|No space|FAILED' "${DIST_NAME}/cmake-cl-smoke/${log}" | cut -c1-220
        tail -n 6 "${DIST_NAME}/cmake-cl-smoke/${log}" | cut -c1-220
      done
      rm -rf "${DIST_NAME}/cmake-cl-smoke"
      return 1
    fi
    echo "clang-cl cmake smoke OK"
    TestCrossCC "${DIST_NAME}/bin/x86_64-linux-musl-clang"
    TestCrossCXX "${DIST_NAME}/bin/x86_64-linux-musl-clang++"
    # C that unwinds: with -fexceptions the unwinder has to be linked, which
    # the target takes from its configuration (-unwindlib=libunwind). C++
    # does not show a missing one, as libc++ carries it for its own use.
    printf 'static void f(int *p) { (void)p; }\nint g(void);\nint main(void) { int x = 0; __attribute__((cleanup(f))) int y = 0; return g() + x + y; }\nint g(void) { return 0; }\n' >"${DIST_NAME}/unwind-smoke.c"
    if ! "${DIST_NAME}/bin/x86_64-linux-musl-clang" -fexceptions "${DIST_NAME}/unwind-smoke.c" -o "${DIST_NAME}/unwind-smoke" 2>"${DIST_NAME}/unwind-smoke.log"; then
      echo "unwind smoke: C with -fexceptions does not link for x86_64-linux-musl"
      head -n 3 "${DIST_NAME}/unwind-smoke.log" | cut -c1-200
      rm -f "${DIST_NAME}/unwind-smoke.c" "${DIST_NAME}/unwind-smoke" "${DIST_NAME}/unwind-smoke.log"
      return 1
    fi
    rm -f "${DIST_NAME}/unwind-smoke.c" "${DIST_NAME}/unwind-smoke" "${DIST_NAME}/unwind-smoke.log"
    echo "unwind smoke OK"
    # mingw (windows-gnu) smoke: the toolchain ships its own CRT, so these
    # link complete PE executables with no external SDK
    for tgt in i586-w64-mingw32 i686-w64-mingw32 x86_64-w64-mingw32 aarch64-w64-mingw32; do
      if ! echo 'int main(void){return 0;}' >mingw-smoke.c; then
        echo "mingw smoke: cannot write source"
        return 1
      fi
      if ! "${DIST_NAME}/bin/${tgt}-clang" mingw-smoke.c -o mingw-smoke.exe; then
        echo "mingw smoke error: ${tgt}"
        rm -f mingw-smoke.c mingw-smoke.exe
        return 1
      fi
      if ! file mingw-smoke.exe | grep -q "PE.*Windows"; then
        echo "mingw smoke error: ${tgt} output is not a PE executable"
        rm -f mingw-smoke.c mingw-smoke.exe
        return 1
      fi
      rm -f mingw-smoke.exe
      # rustc and the cc crate on a host of Windows give the driver the target
      # as rustc spells it, <arch>-pc-windows-gnu, and the toolchain files of
      # vcpkg spell it <arch>-windows-gnu, without a vendor: the configuration
      # of the toolchain has to stand under those names too, or the headers
      # and the runtime libraries of C++ are not found
      for name in "${tgt%%-w64-mingw32}-pc-windows-gnu" "${tgt%%-w64-mingw32}-windows-gnu"; do
        if ! "${DIST_NAME}/bin/${tgt}-clang" "--target=${name}" mingw-smoke.c -o mingw-smoke.exe || ! file mingw-smoke.exe | grep -q "PE.*Windows"; then
          echo "mingw smoke error under the name ${name}: ${tgt}"
          rm -f mingw-smoke.c mingw-smoke.exe
          return 1
        fi
        rm -f mingw-smoke.exe
      done
      rm -f mingw-smoke.c
    done
    # The ld alias names the COFF emulation to lld, which links ELF without
    printf '__declspec(dllexport) int f(void){return 3;}\n__declspec(dllexport) int __stdcall DllMainCRTStartup(void *a, unsigned b, void *c) { (void)a; (void)b; (void)c; return 1; }\n' >mingw-ld.c
    for tgt in i586-w64-mingw32 i686-w64-mingw32 x86_64-w64-mingw32 aarch64-w64-mingw32; do
      if ! "${DIST_NAME}/bin/${tgt}-clang" -c mingw-ld.c -o mingw-ld.o || ! "${DIST_NAME}/bin/${tgt}-ld" -shared mingw-ld.o -o mingw-ld.dll || ! file mingw-ld.dll | grep -q "PE.*Windows"; then
        echo "mingw ld alias error: ${tgt}"
        rm -f mingw-ld.c mingw-ld.o mingw-ld.dll
        return 1
      fi
      rm -f mingw-ld.o mingw-ld.dll
    done
    rm -f mingw-ld.c
    echo "mingw PE link smoke OK"
    # mingw C++ smoke: libc++/libc++abi/libunwind link a full program; the
    # mingw runtimes are built static-only, so the output must not import
    # any of our runtime DLLs (they would not ship next to user binaries).
    # Every mingw target, by the name of the wrapper and under the names
    # rustc and the toolchain files of vcpkg spell it
    printf '#include <iostream>\n#include <thread>\nint main(){std::thread t([]{});t.join();std::cout<<"ok"<<std::endl;}\n' >mingw-smoke.cc
    for tgt in i586-w64-mingw32 i686-w64-mingw32 x86_64-w64-mingw32 aarch64-w64-mingw32; do
      for name in "${tgt}" "${tgt%%-w64-mingw32}-pc-windows-gnu" "${tgt%%-w64-mingw32}-windows-gnu"; do
        if ! "${DIST_NAME}/bin/${tgt}-clang++" --target=${name} -pthread mingw-smoke.cc -o mingw-smoke.exe || ! file mingw-smoke.exe | grep -q "PE.*Windows"; then
          echo "mingw C++ smoke error: ${tgt} as ${name}"
          rm -f mingw-smoke.cc mingw-smoke.exe
          return 1
        fi
        if grep -qa 'libc++.dll\|libunwind.dll' mingw-smoke.exe; then
          echo "mingw C++ smoke error: ${tgt} as ${name} imports libc++/libunwind DLLs"
          rm -f mingw-smoke.cc mingw-smoke.exe
          return 1
        fi
        rm -f mingw-smoke.exe
      done
    done
    rm -f mingw-smoke.cc
    echo "mingw C++ smoke OK"
    # The archiver and the indexer of LLVM under the name of every target:
    # CMake archives a library built with interprocedural optimization with
    # them and finds no other. An archive of bitcode is made through them.
    # The names of llvm themselves end in -ar as well and are left out.
    local alias_target
    for alias_target in $(cd "${DIST_NAME}/bin" && ls ./*-ar | sed 's#^\./##' | grep -v -e '^llvm-' -e '-llvm-ar$' | sed 's#-ar$##'); do
      if [ ! -e "${DIST_NAME}/bin/${alias_target}-llvm-ar" ] || [ ! -e "${DIST_NAME}/bin/${alias_target}-llvm-ranlib" ]; then
        echo "llvm-ar alias missing: ${alias_target}"
        return 1
      fi
    done
    printf 'int f(void){return 1;}\n' >llvm-ar-smoke.c
    "${DIST_NAME}/bin/x86_64-w64-mingw32-clang" -flto -c llvm-ar-smoke.c -o llvm-ar-smoke.o && \
      rm -f llvm-ar-smoke.a && "${DIST_NAME}/bin/x86_64-w64-mingw32-llvm-ar" qc llvm-ar-smoke.a llvm-ar-smoke.o && \
      "${DIST_NAME}/bin/x86_64-w64-mingw32-llvm-ranlib" llvm-ar-smoke.a && \
      "${DIST_NAME}/bin/x86_64-w64-mingw32-nm" llvm-ar-smoke.a | grep -q ' f$' || {
      echo "llvm-ar alias smoke error: the archive of bitcode was not made or read back"
      rm -f llvm-ar-smoke.c llvm-ar-smoke.o llvm-ar-smoke.a
      return 1
    }
    rm -f llvm-ar-smoke.c llvm-ar-smoke.o llvm-ar-smoke.a
    echo "llvm-ar alias smoke OK"
    # mingw OpenMP smoke: the header and the import library of the runtime
    # stand in the tree of the target, found through the sysroot alone, and
    # the program imports the DLL of the runtime
    printf '#include <omp.h>\nint main(void){ return omp_get_max_threads() > 0 ? 0 : 1; }\n' >mingw-omp-smoke.c
    for tgt in i586-w64-mingw32 i686-w64-mingw32 x86_64-w64-mingw32 aarch64-w64-mingw32; do
      if ! "${DIST_NAME}/bin/${tgt}-clang" -fopenmp mingw-omp-smoke.c -o mingw-omp-smoke.exe || ! file mingw-omp-smoke.exe | grep -q "PE.*Windows" || ! grep -qa 'libomp.dll' mingw-omp-smoke.exe; then
        echo "mingw OpenMP smoke error: ${tgt}"
        rm -f mingw-omp-smoke.c mingw-omp-smoke.exe
        return 1
      fi
      rm -f mingw-omp-smoke.exe
    done
    rm -f mingw-omp-smoke.c
    echo "mingw OpenMP smoke OK"
  else
    local EXIT_CODE=$?
    if [ ! "$LOG_TO_STD" ]; then
      tail -n 3000 "${DIST_NAME}.log"
      echo "full build log: ${DIST_NAME}.log"
    fi
    echo "build clang toolchain error"
    exit $EXIT_CODE
  fi

  if [ -n "$CANADIAN_HOST" ]; then
    # windows-hosted distribution: cross-compiled clang/bin .exe set, the
    # shared sysroots/cfgs/runtimes and bin/ launcher aliases; runtime
    # behavior is exercised on windows runners in CI
    local WIN_ARCH="${CANADIAN_HOST%%-*}"
    local WIN_DIST="${DIST_NAME}-win-${WIN_ARCH}"
    for f in \
      "${WIN_DIST}/clang/bin/clang.exe" \
      "${WIN_DIST}/clang/bin/clang-cl.exe" \
      "${WIN_DIST}/clang/bin/lld-link.exe" \
      "${WIN_DIST}/clang/bin/ld.lld.exe" \
      "${WIN_DIST}/clang/bin/llvm-windres.exe" \
      "${WIN_DIST}/clang/bin/llvm-lib.exe" \
      "${WIN_DIST}/clang/bin/clang-scan-deps.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-clang.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-gcc.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-clang++.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-g++.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-cpp.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-cc.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-c++.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-windres.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-dlltool.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-ld.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-ar.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-llvm-ar.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-llvm-ranlib.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-readelf.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-addr2line.exe" \
      "${WIN_DIST}/bin/${CANADIAN_HOST}-clang-scan-deps.exe" \
      "${WIN_DIST}/${CANADIAN_HOST}/include/omp.h" \
      "${WIN_DIST}/${CANADIAN_HOST}/lib/libomp.dll.a" \
      "${WIN_DIST}/${CANADIAN_HOST}/bin/libomp.dll" \
      "${WIN_DIST}/share/licenses/llvm/LICENSE.TXT" \
      "${WIN_DIST}/share/licenses/musl/COPYRIGHT" \
      "${WIN_DIST}/${CANADIAN_HOST}/bin/libomp.dll" \
      "${WIN_DIST}/bin/x86_64-linux-musl-clang.exe" \
      "${WIN_DIST}/bin/x86_64-linux-musl-ar.exe" \
      "${WIN_DIST}/bin/ld.lld.exe" \
      "${WIN_DIST}/bin/lld-link.exe" \
      "${WIN_DIST}/bin/llvm-ar.exe" \
      "${WIN_DIST}/bin/llvm-ranlib.exe" \
      "${WIN_DIST}/clang/bin/x86_64-unknown-linux-musl-clang.cfg" \
      "${WIN_DIST}/clang/include/x86_64-unknown-linux-musl/c++/v1/__config_site" \
      "${WIN_DIST}/clang/lib/x86_64-w64-windows-gnu/libunwind.a" \
      "${WIN_DIST}/clang/lib/x86_64-unknown-linux-musl/libc++.a" \
      "${WIN_DIST}/clang/lib/clang/${LLVM_VER%%.*}/lib/x86_64-unknown-linux-musl/libclang_rt.builtins.a"; do
      if [ ! -e "$f" ]; then
        echo "windows-hosted clang: missing $f"
        return 1
      fi
    done
    # every cfg is the unix original next to the real driver: its sysroot
    # resolves inside the dist and musl targets pin the hermetic linker/rtlib
    # set (no host gcc fallback on Windows)
    for cfg in "${WIN_DIST}/clang/bin/"*.cfg; do
      grep -Fq -- '--sysroot=<CFGDIR>/../../' "$cfg" || {
        echo "windows-hosted clang: bad sysroot in $cfg"
        return 1
      }
      grep -qw -- '-rtlib=compiler-rt' "$cfg" || {
        echo "windows-hosted clang: missing -rtlib=compiler-rt in $cfg"
        return 1
      }
      grep -qw -- '-fuse-ld=lld' "$cfg" || {
        echo "windows-hosted clang: missing -fuse-ld=lld in $cfg"
        return 1
      }
    done
    # bin/ holds launchers only: the real tools stay in clang/bin, so any
    # oversized file means an alias went back to being a full copy
    if find "${WIN_DIST}/bin" -type f -size +64k | grep -q .; then
      echo "windows-hosted clang: oversized file in bin/, expected launchers only"
      find "${WIN_DIST}/bin" -type f -size +64k
      return 1
    fi
    file "${WIN_DIST}/bin/x86_64-linux-musl-clang.exe" | grep -q "PE.*Windows" || {
      echo "windows-hosted clang: bin alias is not a PE executable"
      return 1
    }
    # the launchers hand over to clang/bin, so the cfg set is not duplicated
    # and no resource or header mirror sits next to bin/
    for stray in "${WIN_DIST}/lib" "${WIN_DIST}/include"; do
      if [ -e "$stray" ]; then
        echo "windows-hosted clang: unexpected mirror $stray, the launchers use clang/"
        return 1
      fi
    done
    if ls "${WIN_DIST}/bin/"*.cfg >/dev/null 2>&1; then
      echo "windows-hosted clang: cfg files in bin/, the launchers use clang/bin"
      return 1
    fi
    # the mingw runtimes are static-only: an import library here would make
    # every default-linked user binary depend on DLLs we do not ship
    if find "${WIN_DIST}" \( -name 'libc++.dll.a' -o -name 'libc++abi.dll.a' -o -name 'libunwind.dll.a' \) | grep -q .; then
      echo "windows-hosted clang: shared runtime import libs present"
      find "${WIN_DIST}" \( -name 'libc++.dll.a' -o -name 'libc++abi.dll.a' -o -name 'libunwind.dll.a' \)
      return 1
    fi
    file "${WIN_DIST}/clang/bin/clang.exe" | grep -q "PE.*Windows" || {
      echo "windows-hosted clang: clang.exe is not a PE executable"
      return 1
    }
    echo "windows-hosted clang layout OK (${WIN_DIST})"
    if [ "$ENABLE_ARCHIVE" ]; then
      find "${WIN_DIST}" -type l -lname '.' -delete
      # Write a fresh archive so obsolete entries cannot survive a rebuild.
      archive_dir=$(mktemp -d "${WIN_DIST}.zip.XXXXXX") || return 1
      archive_dir=$(cd "$archive_dir" && pwd) || return 1
      archive_path="${WIN_DIST}.zip"
      (
        trap 'rm -rf "$archive_dir"' EXIT
        cd "${WIN_DIST}" || exit 1
        zip -rq "$archive_dir/toolchain.zip" . && mv -f "$archive_dir/toolchain.zip" "$archive_path"
      ) || return 1
      echo "package ${WIN_DIST} to ${WIN_DIST}.zip success"
    fi
  fi

  if [ "$ENABLE_ARCHIVE" ]; then
    tar -zcf "${DIST_NAME}.tgz" -C "${DIST_NAME}" .
    echo "package ${DIST_NAME} to ${DIST_NAME}.tgz success"
  fi
}

# ALL_TARGETS is now read from targets.yaml via GetAllTargets function

function BuildAll() {
  if [ -n "$TARGETS_FILE" ]; then
    if [ -f "$TARGETS_FILE" ]; then
      # Read from file (legacy txt format support)
      while read line; do
        if [ -z "$line" ] || [ "${line:0:1}" == "#" ]; then
          continue
        fi
        Build "$line"
      done <"$TARGETS_FILE"
      return
    else
      # TARGETS_FILE is a comma/space separated list of targets
      TARGETS="$TARGETS_FILE"
    fi
  else
    # Use TARGET env var if set, otherwise get all targets from YAML
    if [ -n "$TARGET" ]; then
      TARGETS="$TARGET"
    else
      TARGETS="$(GetAllTargets)"
    fi
  fi

  for line in $TARGETS; do
    if [ -z "$line" ] || [ "${line:0:1}" == "#" ]; then
      continue
    fi
    Build "$line"
  done
}

# The gcc mode builds GCC with the build compiler: that must be a real GCC.
# On macOS the default gcc is Apple's clang, which is not one, and neither
# is a plain clang. clang mode builds clang and is exempt.
# Usage: CheckBuildCompiler
function CheckBuildCompiler() {
  local name out
  for name in "${CC:-gcc}" "${CXX:-g++}"; do
    if ! out=$("$name" --version 2>/dev/null | head -n 1); then
      echo "error: the build compiler $name is not runnable" >&2
      exit 1
    fi
    case "$out" in
      *clang*)
        echo "error: the build compiler $name reports: $out" >&2
        echo "       the GCC toolchains build with a real GCC; on macOS install one" >&2
        echo "       (brew install gcc) and pass it, for example: -c gcc-16 -x g++-16" >&2
        exit 1
        ;;
    esac
  done
}

ChToScriptFileDir
Init
ParseArgs "$@"
FixArgs
case "${COMPILER_MODE:-gcc}" in
gcc)
  CheckBuildCompiler
  BuildAll
  ;;
clang)
  BuildClang
  ;;
*)
  echo "unknown compiler: ${COMPILER_MODE} (supported: gcc, clang)"
  exit 1
  ;;
esac
