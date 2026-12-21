#!/bin/bash
# Runs the stages of a release one after the other, one batch at a time.
#
#   ci-chain.sh stages --platform linux-aarch64 [--tag v1.0.0]
#   ci-chain.sh release-platform <host>
#   ci-chain.sh start  --workflow multi-target.yml --title "linux-aarch64 batch" \
#                      --batch-size 35 [--only "<targets>"] [--after "<stages>"] \
#                      [--input name=value]...
#   ci-chain.sh next   --workflow multi-target.yml --title "linux-aarch64 batch" \
#                      --platform linux-aarch64 --batch 3 --targets "<json array>" \
#                      [--skip "<json array>"] [--retries "<json object>"] \
#                      [--only "<targets>"] [--after "<stages>"] [--input name=value]...
#
# stages prints the stages that follow the cross batches of a platform: the
#        Canadian builds of the hosts its starter names (DEFAULT_HOSTS), then,
#        on Linux, the native build.
# release-platform prints the release platform of a Canadian host.
# start  starts the first batch of a stage, at REF.
# next   runs in the last job of a batch and starts the run that follows. The
#        runs of a stage are named "<title> <n>", n counted from 1. A
#        batch holds at most --batch-size targets, taken from the start of
#        the list of the stage: a target that is still missing is among the
#        first, with as many of the targets still waiting as the batch holds.
#        A target whose job got no runner, did not start, or whose release
#        failed is in the next batch as long as it has had fewer runs than
#        the limit of the platform. A target whose build failed in a step, or
#        ran out of the six hours of a job, is left alone, and so is one at
#        its limit. When nothing is left, the first batch of the next stage
#        follows.
#
# A stage is "<workflow file>:<name>=<value>;<name>=<value>", stages are
# separated by ">". A run carries the stages that follow it in its input
# `chain`, the targets the chain leaves alone in `skip` and the number of
# runs each still missing target has had in `retries`. Targets whose asset
# is in its release already are skipped everywhere, so a chain that broke is
# continued by starting it again. The jobs of a batch check the release by
# themselves (scripts/ci-released.sh); the input `force` makes a chain build
# and release what is in the release already.
set -euo pipefail

REPO="${GITHUB_REPOSITORY:-}"
REF="${GITHUB_REF:-}"
RUN_ID="${GITHUB_RUN_ID:-}"
DRY_RUN="${CI_CHAIN_DRY_RUN:-}"
ASSETS_FILE=""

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

# How often a target that stayed missing is put into a further batch.
retry_limit() { # retry_limit <platform>
  case "$1" in
    darwin-*) echo 10 ;;
    *) echo 2 ;;
  esac
}

stage_title() { # stage_title <workflow> <inputs json>
  case "$1" in
    multi-target.yml) jq -r '.platform + " batch"' <<<"$2" ;;
    native-multi.yml) jq -r '"native " + .["build-platform"] + " batch"' <<<"$2" ;;
    canadian-cross-multi.yml) jq -r '"canadian " + .["build-platform"] + " " + .host + " batch"' <<<"$2" ;;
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

# The assets of the releases, {<release>: [asset names]}, in a file: read once
# for all the stages a chain passes over, and too long for an argument of
# jq on Linux. What cannot be read holds nothing; the setup job of a target
# checks the release again before it builds.
release_assets() {
  ASSETS_FILE=$(mktemp)
  trap 'rm -f "$ASSETS_FILE"' EXIT
  gh api "repos/$REPO/releases?per_page=100" --paginate \
    --jq '.[] | {(.tag_name): [.assets[].name]}' 2>/dev/null | jq -cs 'add // {}' > "$ASSETS_FILE" || true
}

# The targets without those whose asset is in its release already. A forced
# chain keeps them all: the jobs of a batch build what is released again.
without_released() { # without_released <targets json array> <workflow> <inputs json>
  local tag platform map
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
  [ -n "$ASSETS_FILE" ] || release_assets
  jq -cn --argjson targets "$1" --argjson map "$map" --slurpfile assets "$ASSETS_FILE" '
    ($assets[0] // {}) as $assets
    | $targets | map(. as $t | $map[$t] as $r | ($assets[$r] // []) as $a
      | select(($a | map(. == $t + "-cross.tgz" or . == $t + "-cross.zip" or startswith($t + "-native")) | any) | not))'
}

# The first <size> targets of the stage that are to be built: not left alone
# by the chain, and not in the release unless the chain is forced.
next_batch() { # next_batch <workflow> <only> <size> <inputs json>
  local candidates
  candidates=$(./scripts/ci-dispatch.sh targets ${2:+--only "$2"} \
    | jq -c --argjson skip "$(jq -r '.skip // "[]"' <<<"$4")" '. - $skip')
  without_released "$candidates" "$1" "$4" | jq -c --argjson n "$3" '.[:$n]'
}

# What became of the targets of a run, as {again: [...], failed: [...]}. A
# target is started again when its job got no runner, did not start, or the
# release failed; it failed when a step of its build did, or the build ran out
# of the six hours of a job. A build that was skipped because its asset is in
# the release counts as done.
run_outcome() { # run_outcome <targets json array>
  local jobs
  # a batch of 35 targets has about 140 job entries: more than one page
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

# What the chain does with the targets of a run that ended, given what it
# left alone and how often it started each again: prints {skip, retries,
# retry, giveup, failed}. A target that failed in a step is left alone, one
# that stayed missing without that goes into a further batch until it has
# had the runs the platform allows, everything else is done.
after_run() { # after_run <targets json array> <skip json array> <retries json object> <outcome json> <platform>
  jq -cn --argjson targets "$1" --argjson skip "$2" --argjson retries "$3" --argjson outcome "$4" \
    --argjson limit "$(retry_limit "$5")" '
    ($outcome.failed | unique) as $failed
    | ($outcome.again | unique) as $again
    | [$again[] | select(($retries[.] // 0) < $limit)] as $retry
    | [$again[] | select(($retries[.] // 0) >= $limit)] as $giveup
    | { skip: ((($skip + $targets - $again) + $giveup) | unique),
        retries: (reduce $retry[] as $t ($retries; .[$t] = ((.[ $t ] // 0) + 1))),
        retry: $retry, giveup: $giveup, failed: $failed }'
}

# A run at a tag releases into that tag.
with_ref_tag() { # with_ref_tag <inputs json>
  if [ "$(jq -r '.tag // ""' <<<"$1")" = "" ] && [[ "$REF" == refs/tags/* ]]; then
    add_input "$1" "tag=${REF#refs/tags/}"
  else
    jq -c . <<<"$1"
  fi
}

# Starts batch <batch> of a stage, a run named "<title> <batch>".
start_run() { # start_run <workflow> <title> <targets json> <batch> <after> <only> <inputs json>
  local inputs name n
  name="$2 $4"
  inputs=$(jq -cn --argjson extra "$7" --arg name "$name" --arg targets "$3" --arg batch "$4" \
    --arg chain "$5" --arg only "$6" \
    '$extra + {name: $name, targets: $targets, batch: $batch, chain: $chain, only: $only}')
  n=$(jq length <<<"$3")
  if trigger "$1" "$REF" "$inputs"; then
    note "- $1 started as \"$name\": $n target(s)"
  else
    echo "::error::$1 could not be started as \"$2\""
    exit 1
  fi
}

# parse_stage "<stage>": S_WORKFLOW, S_INPUTS, S_SIZE and S_ONLY.
parse_stage() {
  local stage=$1 kvs kv key value
  S_WORKFLOW=${stage%%:*}
  kvs=${stage#*:}
  S_INPUTS='{}' S_SIZE="" S_ONLY=""
  while [ -n "$kvs" ]; do
    kv=${kvs%%;*}
    if [ "$kv" = "$kvs" ]; then kvs=""; else kvs=${kvs#*;}; fi
    [[ "$kv" =~ ^[A-Za-z0-9_.-]+= ]] || { echo "::error::malformed stage '$1': '$kv' is not <name>=<value>"; exit 1; }
    key=${kv%%=*}
    value=${kv#*=}
    case "$key" in
      batch-size) S_SIZE=$value ;;
      targets) S_ONLY=$value ;;
      *) S_INPUTS=$(add_input "$S_INPUTS" "$kv") ;;
    esac
  done
}

# Starts batch number <n> of a stage when it has something left, and so on
# through the stages of <after>. A stage with nothing left is passed over.
follow() { # follow <workflow> <title> <n> <only> <after> <inputs json>
  local workflow=$1 title=$2 n=$3 only=$4 after=$5 inputs=$6
  local targets size stage key value
  # read once here: the batch lists are made in subshells
  [ -n "$ASSETS_FILE" ] || release_assets
  while :; do
    size=$(jq -r '."batch-size" // 35' <<<"$inputs")
    # a target list that cannot be read ends the job with an error: nothing is skipped
    targets=$(next_batch "$workflow" "$only" "$size" "$inputs") || exit 1
    if [ "$(jq length <<<"$targets")" -gt 0 ]; then
      start_run "$workflow" "$title" "$targets" "$n" "$after" "$only" "$inputs"
      return 0
    fi
    note "nothing left to start of \"$title\""
    [ -n "$after" ] || break
    stage=${after%%>*}
    if [ "$stage" = "$after" ]; then after=""; else after=${after#*>}; fi
    parse_stage "$stage"
    workflow=$S_WORKFLOW only=$S_ONLY inputs=$S_INPUTS
    # the size of a batch the stage names, else the one of the stage before;
    # the tag and the force flag go along to every stage that names none
    [ -z "$S_SIZE" ] || inputs=$(add_input "$inputs" "batch-size=$S_SIZE")
    for key in tag force batch-size; do
      value=$(jq -r --arg k "$key" '.[$k] // ""' <<<"$inputs")
      if [ -z "$value" ]; then
        value=$(jq -r --arg k "$key" '.[$k] // ""' <<<"$6")
        [ -z "$value" ] || inputs=$(add_input "$inputs" "$key=$value")
      fi
    done
    # every stage starts with nothing left alone
    inputs=$(add_input "$(add_input "$inputs" "skip=[]")" "retries={}")
    title=$(stage_title "$workflow" "$inputs")
    n=1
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
  WORKFLOW="" TITLE="" SIZE=35 ONLY="" AFTER="" INPUTS="{}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) REPO="$2"; shift 2 ;;
      --ref) REF="$2"; shift 2 ;;
      --workflow) WORKFLOW="$2"; shift 2 ;;
      --title) TITLE="$2"; shift 2 ;;
      --batch-size) SIZE="$2"; shift 2 ;;
      --only) ONLY="$2"; shift 2 ;;
      --after) AFTER="$2"; shift 2 ;;
      --input) INPUTS=$(add_input "$INPUTS" "$2"); shift 2 ;;
      *) echo "unknown option $1" >&2; Usage ;;
    esac
  done
  [ -n "$WORKFLOW" ] && [ -n "$TITLE" ] && [ -n "$REF" ] && [ -n "$REPO" ] || Usage
  [[ "$SIZE" =~ ^[1-9][0-9]*$ ]] || { echo "::error::the size of a batch must be a positive whole number, not '$SIZE'"; exit 1; }
  INPUTS=$(add_input "$(add_input "$INPUTS" "batch-size=$SIZE")" "skip=[]")
  INPUTS=$(add_input "$INPUTS" "retries={}")
  follow "$WORKFLOW" "$TITLE" 1 "$ONLY" "$AFTER" "$(with_ref_tag "$INPUTS")"
  ;;

next)
  WORKFLOW="" TITLE="" PLATFORM="" BATCH="" TARGETS="" SKIP="[]" RETRIES="{}" ONLY="" AFTER="" INPUTS="{}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) REPO="$2"; shift 2 ;;
      --ref) REF="$2"; shift 2 ;;
      --workflow) WORKFLOW="$2"; shift 2 ;;
      --title) TITLE="$2"; shift 2 ;;
      --platform) PLATFORM="$2"; shift 2 ;;
      --batch) BATCH="$2"; shift 2 ;;
      --targets) TARGETS="$2"; shift 2 ;;
      --skip) SKIP="$2"; shift 2 ;;
      --retries) RETRIES="$2"; shift 2 ;;
      --only) ONLY="$2"; shift 2 ;;
      --after) AFTER="$2"; shift 2 ;;
      --input) INPUTS=$(add_input "$INPUTS" "$2"); shift 2 ;;
      *) echo "unknown option $1" >&2; Usage ;;
    esac
  done
  [ -n "$WORKFLOW" ] && [ -n "$TITLE" ] && [ -n "$BATCH" ] && [ -n "$TARGETS" ] && [ -n "$REF" ] && [ -n "$REPO" ] || Usage
  [[ "$BATCH" =~ ^[1-9][0-9]*$ ]] || { echo "::error::the batch is a number, not '$BATCH'"; exit 1; }
  # a run at a tag releases into that tag
  INPUTS=$(with_ref_tag "$INPUTS")
  INPUTS=$(add_input "$(add_input "$INPUTS" "skip=$SKIP")" "retries=$RETRIES")
  if [ -n "$RUN_ID" ]; then
    # read once here too: what was released meanwhile is asked in subshells
    [ -n "$ASSETS_FILE" ] || release_assets
    outcome=$(run_outcome "$TARGETS") || exit 1
    # what was released meanwhile counts as built
    outcome=$(jq -cn --argjson again "$(without_released "$(jq -c .again <<<"$outcome")" "$WORKFLOW" "$INPUTS")" \
      --argjson failed "$(without_released "$(jq -c .failed <<<"$outcome")" "$WORKFLOW" "$INPUTS")" \
      '{again: $again, failed: $failed}')
    after=$(after_run "$TARGETS" "$SKIP" "$RETRIES" "$outcome" "$PLATFORM")
    # what is left alone is for people to look at
    [ "$(jq '.failed | length' <<<"$after")" -gt 0 ] && note "failed in a step, left alone: $(jq -r '.failed | join(" ")' <<<"$after")"
    [ "$(jq '.giveup | length' <<<"$after")" -gt 0 ] && note "started again $(retry_limit "$PLATFORM") times and still not built, left alone: $(jq -r '.giveup | join(" ")' <<<"$after")"
    [ "$(jq '.retry | length' <<<"$after")" -gt 0 ] && note "still missing, in the next batch: $(jq -r '.retry | join(" ")' <<<"$after")"
    INPUTS=$(add_input "$(add_input "$INPUTS" "skip=$(jq -c .skip <<<"$after")")" "retries=$(jq -c .retries <<<"$after")")
  fi
  follow "$WORKFLOW" "$TITLE" "$((BATCH + 1))" "$ONLY" "$AFTER" "$INPUTS"
  ;;

*)
  Usage
  ;;
esac
