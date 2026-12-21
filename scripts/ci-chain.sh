#!/bin/bash
# Runs the stages of a release one after the other, one chunk at a time.
#
#   ci-chain.sh stages --platform linux-aarch64 [--tag v1.0.0]
#   ci-chain.sh release-platform <host>
#   ci-chain.sh start  --workflow multi-target.yml --title "linux-aarch64 chunk" \
#                      --count 20 [--only "<targets>"] [--after "<stages>"] \
#                      [--input name=value]...
#   ci-chain.sh next   --workflow multi-target.yml --title "linux-aarch64 chunk" \
#                      --platform linux-aarch64 --chunk "3/20" --targets "<json array>" \
#                      [--only "<targets>"] [--after "<stages>"] [--retry 0] \
#                      [--input name=value]...
#
# stages prints the stages that follow the cross chunks of a platform: the
#        Canadian builds of the hosts its starter names (DEFAULT_HOSTS), then,
#        on Linux, the native build.
# release-platform prints the release platform of a Canadian host.
# start  starts chunk 1 of a stage, at REF.
# next   runs in the last job of a chunk and starts the run that follows. The
#        targets of the chunk that nobody built come first, started again as
#        long as --retry is below the limit of the platform; a target whose
#        build failed in a step is left alone. Then the next chunk follows,
#        then the first chunk of the next stage.
#
# A stage is "<workflow file>:<name>=<value>;<name>=<value>", stages are
# separated by ">". A run carries the stages that follow it in its input
# `chain`. Targets whose asset is in its release already are skipped
# everywhere, so a chain that broke is continued by starting it again. The
# jobs of a chunk check the release by themselves (scripts/ci-released.sh);
# the input `force` makes a chain build and release what is in the release
# already.
set -euo pipefail

REPO="${GITHUB_REPOSITORY:-}"
REF="${GITHUB_REF:-}"
RUN_ID="${GITHUB_RUN_ID:-}"
DRY_RUN="${CI_CHAIN_DRY_RUN:-}"

Usage() {
  sed -n '/^# Runs the stages/,/^# everywhere/p' "$0" | sed -e 's/^# \{0,1\}//' >&2
  exit 2
}

# "name=value" pairs to a JSON object, merged into the one given.
add_input() { # add_input <json object> <name=value>
  jq -cn --argjson inputs "$1" --arg kv "$2" \
    '$inputs + {($kv | split("=")[0]): ($kv | split("=")[1:] | join("="))}'
}

note() { # note <line>: the log and the job summary
  echo "$1"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "$1" >> "$GITHUB_STEP_SUMMARY"
  fi
}

# Starts a workflow. Returns the status of gh after the given attempts.
trigger() { # trigger <workflow> <ref> <inputs json object>
  local kv out attempt
  local args=()
  while IFS= read -r kv; do args+=(-f "$kv"); done \
    < <(jq -r 'to_entries[] | "\(.key)=\(.value)"' <<<"$3")
  if [ -n "$DRY_RUN" ]; then
    echo "DRY RUN: gh workflow run $1 --ref $2 $(printf '%s ' "${args[@]}")"
    return 0
  fi
  for attempt in 1 2 3; do
    if out=$(gh workflow run "$1" --repo "$REPO" --ref "$2" "${args[@]}" 2>&1); then
      return 0
    fi
    echo "triggering $1 at $2 failed, attempt $attempt: $out" >&2
    sleep $((15 + RANDOM % 11))
  done
  return 1
}

# The release platform of a Canadian host, as canadian-cross.yml derives it.
release_platform() { # release_platform <host>
  local host=$1
  if [[ "$host" =~ ^([^-]+)-w64-mingw32$ ]]; then
    echo "windows-${BASH_REMATCH[1]}"
  elif [[ "$host" =~ ^([^-]+)-apple-darwin ]]; then
    echo "darwin-${BASH_REMATCH[1]}"
  elif [[ "$host" =~ ^([^-]+)-unknown-(freebsd[0-9]*|netbsd[a-z]*)$ ]]; then
    echo "${BASH_REMATCH[2]}-${BASH_REMATCH[1]}"
  elif [[ "$host" =~ ^([^-]+)-([^-]+)-([^-]+)-([^-]+)$ ]]; then
    echo "${BASH_REMATCH[3]}-${BASH_REMATCH[1]}"
  elif [[ "$host" =~ ^([^-]+)-([^-]+)-([^-]+)$ ]]; then
    echo "${BASH_REMATCH[2]}-${BASH_REMATCH[1]}"
  else
    echo "linux-${host%%-*}"
  fi
}

# The Canadian hosts of a build platform: the DEFAULT_HOSTS of its starter
# workflow, build-on-<platform>.yml. Read with sed: the job of the starter
# that asks has no yq installed.
platform_hosts() { # platform_hosts <platform>
  local starter="${0%/*}/../.github/workflows/build-on-$1.yml"
  [ -f "$starter" ] || { echo "::error::no starter workflow for the platform $1" >&2; return 1; }
  sed -n 's/^  DEFAULT_HOSTS: "\(.*\)"$/\1/p' "$starter"
}

# How often the targets of a chunk that got no run are started again.
retry_limit() { # retry_limit <platform>
  case "$1" in
    darwin-*) echo 10 ;;
    *) echo 2 ;;
  esac
}

stage_title() { # stage_title <workflow> <inputs json>
  case "$1" in
    multi-target.yml) jq -r '.platform + " chunk"' <<<"$2" ;;
    native-multi.yml) jq -r '"native " + .["build-platform"] + " chunk"' <<<"$2" ;;
    canadian-cross-multi.yml) jq -r '"canadian " + .["build-platform"] + " " + .host + " chunk"' <<<"$2" ;;
    *) echo "::error::unknown workflow $1"; return 1 ;;
  esac
}

stage_platform() { # stage_platform <workflow> <inputs json>
  case "$1" in
    multi-target.yml) jq -r .platform <<<"$2" ;;
    *) jq -r '."build-platform"' <<<"$2" ;;
  esac
}

# The platform of the releases a stage builds for: the platform of a cross
# stage, the release platform of a Canadian one, none for a native one.
stage_release_platform() { # stage_release_platform <workflow> <inputs json>
  case "$1" in
    native-multi.yml) ;;
    multi-target.yml) jq -r .platform <<<"$2" ;;
    *) jq -r '."release-platform"' <<<"$2" ;;
  esac
}

# The targets without those whose asset is in its release already, which a
# chunk spans a few of (scripts/release-name.sh). A forced run keeps them all:
# the jobs of the chunk build what is released again.
without_released() { # without_released <targets json array> <workflow> <inputs json>
  local tag platform map names release assets='{}'
  if [ "$(jq -r '.force // ""' <<<"$3")" = "true" ]; then
    jq -c . <<<"$1"
    return
  fi
  # without a tag nothing is released
  tag=$(jq -r '.tag // ""' <<<"$3")
  if [ -z "$tag" ]; then
    jq -c . <<<"$1"
    return
  fi
  platform=$(stage_release_platform "$2" "$3")
  map=$(jq -r '.[]' <<<"$1" \
    | ./scripts/release-name.sh --tag "$tag" ${platform:+--platform "$platform"} \
    | jq -Rn '[inputs | split(" ") | {(.[0]): .[1]}] | add // {}')
  for release in $(jq -r 'to_entries[].value' <<<"$map" | sort -u); do
    names=$(gh release view "$release" --repo "$REPO" --json assets --jq '[.assets[].name]' 2>/dev/null) || names='[]'
    assets=$(jq -cn --argjson all "$assets" --arg release "$release" --argjson names "$names" '$all + {($release): $names}')
  done
  jq -cn --argjson targets "$1" --argjson map "$map" --argjson assets "$assets" '
    $targets | map(. as $t | $map[$t] as $r | ($assets[$r] // []) as $a
      | select(($a | map(. == $t + "-cross.tgz" or . == $t + "-cross.zip" or startswith($t + "-native")) | any) | not))'
}

# What became of the targets of a run, as {again: [...], failed: [...]}. A
# target is started again when its job got no runner, did not start, or the
# release failed; it failed when a step of its build did, or the build ran out
# of the six hours of a job. A build that was skipped because its asset is in
# the release counts as done.
chunk_outcome() { # chunk_outcome <targets json array>
  local jobs
  # a chunk of 31 targets has about 130 job entries: more than one page
  if ! jobs=$(gh api "repos/$REPO/actions/runs/$RUN_ID/jobs?per_page=100" --paginate --jq '.jobs[]' 2>/dev/null); then
    echo "::error::the jobs of run $RUN_ID could not be read"
    return 1
  fi
  # gh api cannot slurp its pages: jq does it
  jq -cs --argjson targets "$1" '
    [ .[] | (.name | split(" / ") | last) as $last | select($last | test("^(Build|Release|Setup) "))
      | { kind: ($last | split(" ")[0]),
          target: ($last | sub("^(Build|Release|Setup) "; "") | sub(" -> "; "|") | split("|") | last | sub("-native$"; "")),
          conclusion: (.conclusion // "-"),
          failed: ([.steps[]? | select(.conclusion == "failure")] | length) } ]
    | group_by(.target)
    | map({ target: .[0].target,
            setup: (map(select(.kind == "Setup")) | last | .conclusion // "-"),
            build: (map(select(.kind == "Build")) | last | .conclusion // "-"),
            failed: ([.[] | select(.kind == "Build" and .failed > 0)] | length),
            release: (map(select(.kind == "Release")) | last | .conclusion // "-") }) as $jobs
    | $targets
    | { failed: [ .[] as $t | ($jobs | map(select(.target == $t)) | .[0]) as $j
                  | select($j != null and ($j.failed > 0 or $j.build == "timed_out")) | $t ],
        again: [ .[] as $t | ($jobs | map(select(.target == $t)) | .[0]) as $j
                 | select($j == null
                          or ($j.build == "skipped" and $j.setup != "success")
                          or ($j.build != "success" and $j.build != "skipped" and $j.failed == 0 and $j.build != "timed_out")
                          or ($j.release == "failure" or $j.release == "cancelled" or $j.release == "timed_out"))
                 | $t ] }' <<<"$jobs"
}

# A run at a tag releases into that tag.
with_ref_tag() { # with_ref_tag <inputs json>
  if [ "$(jq -r '.tag // ""' <<<"$1")" = "" ] && [[ "$REF" == refs/tags/* ]]; then
    add_input "$1" "tag=${REF#refs/tags/}"
  else
    jq -c . <<<"$1"
  fi
}

# Starts a chunk run of a stage.
start_run() { # start_run <workflow> <name> <targets json> <chunk> <retry> <after> <only> <inputs json>
  local inputs n
  inputs=$(jq -cn --argjson extra "$8" --arg name "$2" --arg targets "$3" --arg chunk "$4" \
    --arg retry "$5" --arg chain "$6" --arg only "$7" \
    '$extra + {name: $name, targets: $targets, chunk: $chunk, retry: $retry, chain: $chain, only: $only}')
  n=$(jq length <<<"$3")
  if trigger "$1" "$REF" "$inputs"; then
    note "- $1 started as \"$2\": $n target(s)"
  else
    echo "::error::$1 could not be started as \"$2\""
    exit 1
  fi
}

# parse_stage "<stage>": S_WORKFLOW, S_INPUTS, S_COUNT and S_ONLY.
parse_stage() {
  local stage=$1 kvs kv key value
  S_WORKFLOW=${stage%%:*}
  kvs=${stage#*:}
  S_INPUTS='{}' S_COUNT=20 S_ONLY=""
  while [ -n "$kvs" ]; do
    kv=${kvs%%;*}
    if [ "$kv" = "$kvs" ]; then kvs=""; else kvs=${kvs#*;}; fi
    [[ "$kv" =~ ^[A-Za-z0-9_.-]+= ]] || { echo "::error::malformed stage '$1': '$kv' is not <name>=<value>"; exit 1; }
    key=${kv%%=*}
    value=${kv#*=}
    case "$key" in
      chunks) S_COUNT=$value ;;
      targets) S_ONLY=$value ;;
      *) S_INPUTS=$(add_input "$S_INPUTS" "$kv") ;;
    esac
  done
}

# Starts the first run that has something left, from chunk <first> of the
# stage on, through the stages of <after>.
follow() { # follow <workflow> <title> <count> <only> <first> <after> <inputs json>
  local workflow=$1 title=$2 count=$3 only=$4 first=$5 after=$6 inputs=$7
  local chunks j targets stage key value
  while :; do
    # a list that cannot be split ends the job with an error: nothing is skipped
    chunks=$(./scripts/ci-dispatch.sh chunks --count "$count" ${only:+--only "$only"})
    # fewer chunks than asked for when the stage has few targets
    count=$(jq length <<<"$chunks")
    j=$first
    while [ "$j" -le "$count" ]; do
      targets=$(without_released "$(jq -c ".[$((j - 1))]" <<<"$chunks")" "$workflow" "$inputs")
      if [ "$(jq length <<<"$targets")" -gt 0 ]; then
        start_run "$workflow" "$title $j/$count" "$targets" "$j/$count" 0 "$after" "$only" "$inputs"
        return 0
      fi
      j=$((j + 1))
    done
    note "nothing left to start of \"$title\" from chunk $first on"
    [ -n "$after" ] || break
    stage=${after%%>*}
    if [ "$stage" = "$after" ]; then after=""; else after=${after#*>}; fi
    parse_stage "$stage"
    workflow=$S_WORKFLOW count=$S_COUNT only=$S_ONLY
    inputs=$S_INPUTS
    # the tag and the force flag go along to every stage that names none
    for key in tag force; do
      if [ "$(jq -r --arg k "$key" '.[$k] // ""' <<<"$inputs")" = "" ]; then
        value=$(jq -r --arg k "$key" '.[$k] // ""' <<<"$7")
        if [ -n "$value" ]; then inputs=$(add_input "$inputs" "$key=$value"); fi
      fi
    done
    title=$(stage_title "$workflow" "$inputs")
    first=1
  done
  note "end of the chain"
}

Cmd=${1:-}
[ -n "$Cmd" ] || Usage
shift

case "$Cmd" in
stages)
  PLATFORM="" TAG=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --platform) PLATFORM="$2"; shift 2 ;;
      --tag) TAG="$2"; shift 2 ;;
      *) echo "unknown option $1" >&2; Usage ;;
    esac
  done
  [ -n "$PLATFORM" ] || Usage
  if [ -z "$TAG" ] && [[ "$REF" == refs/tags/* ]]; then TAG="${REF#refs/tags/}"; fi
  [ -n "$TAG" ] || { echo "::error::the native and Canadian builds need a release tag"; exit 1; }
  out=""
  hosts=$(platform_hosts "$PLATFORM")
  for host in $hosts; do
    out="${out:+$out>}canadian-cross-multi.yml:host=$host;build-platform=$PLATFORM;release-platform=$(release_platform "$host");tag=$TAG"
  done
  # a native toolchain runs on the target itself and is built on a runner of
  # the system of the targets: Linux alone has them
  case "$PLATFORM" in
    linux-*) out="${out:+$out>}native-multi.yml:build-platform=$PLATFORM;tag=$TAG" ;;
  esac
  echo "$out"
  ;;

release-platform)
  release_platform "${1:?}"
  ;;

start)
  WORKFLOW="" TITLE="" COUNT="" ONLY="" AFTER="" INPUTS="{}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) REPO="$2"; shift 2 ;;
      --ref) REF="$2"; shift 2 ;;
      --workflow) WORKFLOW="$2"; shift 2 ;;
      --title) TITLE="$2"; shift 2 ;;
      --count) COUNT="$2"; shift 2 ;;
      --only) ONLY="$2"; shift 2 ;;
      --after) AFTER="$2"; shift 2 ;;
      --input) INPUTS=$(add_input "$INPUTS" "$2"); shift 2 ;;
      *) echo "unknown option $1" >&2; Usage ;;
    esac
  done
  [ -n "$WORKFLOW" ] && [ -n "$TITLE" ] && [ -n "$COUNT" ] && [ -n "$REF" ] && [ -n "$REPO" ] || Usage
  follow "$WORKFLOW" "$TITLE" "$COUNT" "$ONLY" 1 "$AFTER" "$(with_ref_tag "$INPUTS")"
  ;;

next)
  WORKFLOW="" TITLE="" PLATFORM="" CHUNK="" TARGETS="" ONLY="" AFTER="" RETRY=0 INPUTS="{}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) REPO="$2"; shift 2 ;;
      --ref) REF="$2"; shift 2 ;;
      --workflow) WORKFLOW="$2"; shift 2 ;;
      --title) TITLE="$2"; shift 2 ;;
      --platform) PLATFORM="$2"; shift 2 ;;
      --chunk) CHUNK="$2"; shift 2 ;;
      --targets) TARGETS="$2"; shift 2 ;;
      --only) ONLY="$2"; shift 2 ;;
      --after) AFTER="$2"; shift 2 ;;
      --retry) RETRY="$2"; shift 2 ;;
      --input) INPUTS=$(add_input "$INPUTS" "$2"); shift 2 ;;
      *) echo "unknown option $1" >&2; Usage ;;
    esac
  done
  [ -n "$WORKFLOW" ] && [ -n "$TITLE" ] && [ -n "$CHUNK" ] && [ -n "$TARGETS" ] && [ -n "$REF" ] && [ -n "$REPO" ] || Usage
  [[ "$CHUNK" =~ ^[1-9][0-9]*/[1-9][0-9]*$ ]] || { echo "::error::the chunk is \"<i>/<n>\", not '$CHUNK'"; exit 1; }
  # a run at a tag releases into that tag
  INPUTS=$(with_ref_tag "$INPUTS")
  again='[]'
  if [ -n "$RUN_ID" ]; then
    outcome=$(chunk_outcome "$TARGETS") || exit 1
    failed=$(without_released "$(jq -c .failed <<<"$outcome")" "$WORKFLOW" "$INPUTS")
    again=$(without_released "$(jq -c .again <<<"$outcome")" "$WORKFLOW" "$INPUTS")
    # what is left alone is for people to look at
    [ "$(jq length <<<"$failed")" -gt 0 ] && note "failed in a step, left alone: $(jq -r 'join(" ")' <<<"$failed")"
  fi
  if [ "$(jq length <<<"$again")" -gt 0 ]; then
    if [ "$RETRY" -lt "$(retry_limit "$PLATFORM")" ]; then
      start_run "$WORKFLOW" "$TITLE $CHUNK again $((RETRY + 1))" "$again" "$CHUNK" "$((RETRY + 1))" "$AFTER" "$ONLY" "$INPUTS"
      exit
    fi
    note "started again $RETRY times and still not built: $(jq -r 'join(" ")' <<<"$again")"
  fi
  follow "$WORKFLOW" "$TITLE" "${CHUNK#*/}" "$ONLY" "$(( ${CHUNK%%/*} + 1 ))" "$AFTER" "$INPUTS"
  ;;

*)
  Usage
  ;;
esac
