#!/bin/bash
# Lists the targets of a stage, and starts every batch of a stage at once.
#
#   ci-dispatch.sh targets [--only "<targets>"]
#   ci-dispatch.sh batches --size 35 [--only "<targets>"]
#   ci-dispatch.sh dispatch --workflow multi-target.yml --title "linux-x86_64 batch" \
#                          --batches "$BATCHES" [--input name=value] [--inputs-json '{}']
#
# targets prints the target list of targets.yaml as a JSON array, in its
#         order, the targets of --only alone when given; a name that is not
#         in the list is an error.
# batches prints the same list cut into batches of at most --size targets.
# dispatch starts one run of the batch workflow per batch, all at once. A
#         batch whose run is queued or running, or ended in success, is left
#         alone; a failed one gets its failed jobs re-run.
#
# A release runs its batches one after the other (scripts/ci-chain.sh), each
# made of the targets still missing; this starts fixed batches all at once,
# for a stage that has to be repeated quickly.
# The title of a batch run is "<title> <i>/<n>", with i counted from 1.
set -euo pipefail

REPO="${GITHUB_REPOSITORY:-}"
REF="${GITHUB_REF:-}"
TARGETS_YAML=scripts/targets.yaml
MAX_QUEUED=100

Usage() {
  sed -n '/^# Lists the targets/,/^# The title/p' "$0" | sed -e 's/^# \{0,1\}//' >&2
  exit 2
}

# "name=value" pairs to a JSON object, merged into the one given.
add_input() { # add_input <json object> <name=value>
  jq -cn --argjson inputs "$1" --arg kv "$2" \
    '$inputs + {($kv | split("=")[0]): ($kv | split("=")[1:] | join("="))}'
}

# The targets of targets.yaml in their order, those of <only> alone, each
# name once. A name that is not in the list is an error. Prints a JSON array.
stage_targets() { # stage_targets [<only>]
  local all want missing
  all=$(yq -o=json -I=0 '[.targets[] | .ID // .TARGET]' "$TARGETS_YAML")
  if [ -z "${1:-}" ]; then
    jq -c . <<<"$all"
    return 0
  fi
  case "$1" in
    \[*) want=$(jq -e 'if type == "array" then map(tostring) else error("not an array") end' <<<"$1") ;;
    *) want=$(printf '%s\n' $1 | jq -R . | jq -s .) ;;
  esac
  missing=$(jq -cn --argjson all "$all" --argjson want "$want" '$want - $all')
  if [ "$(jq length <<<"$missing")" -gt 0 ]; then
    echo "::error::not in $TARGETS_YAML: $(jq -r 'join(" ")' <<<"$missing")" >&2
    return 1
  fi
  # the order of the target list, each name once
  jq -cn --argjson all "$all" --argjson want "$want" \
    '$want | map(. as $t | $all | index($t)) | unique | map($all[.])'
}

# Runs of a workflow that were started by workflow_dispatch at REF, newest
# first. The branch filter takes a tag too: a run started at a tag names the
# tag as its branch.
list_runs() { # list_runs <workflow file>
  local attempt err
  err=$(mktemp)
  for attempt in 1 2 3; do
    if RUNS=$(gh run list --repo "$REPO" --workflow "$1" --event workflow_dispatch \
        --branch "${REF#refs/*/}" --limit 200 \
        --json databaseId,status,conclusion,displayTitle,headBranch,createdAt 2>"$err"); then
      rm -f "$err"
      return 0
    fi
    echo "listing the runs of $1 failed, attempt $attempt: $(cat "$err")" >&2
    sleep 10
  done
  rm -f "$err"
  return 1
}

# The batch runs of this wave that are queued or running.
active_count() { # active_count <title>
  jq --arg title "$1 " --arg branch "${REF#refs/*/}" '
    [.[] | select(.headBranch == $branch)
         | select(.displayTitle | startswith($title))
         | select(.status != "completed")] | length' <<<"$RUNS"
}

# "missing", "active <id>" or "<conclusion> <id>" of the newest run of a batch.
batch_state() { # batch_state <title>
  jq -r --arg title "$1" --arg branch "${REF#refs/*/}" '
    [.[] | select(.displayTitle == $title and .headBranch == $branch)]
    | sort_by(.createdAt) | last
    | if . == null then "missing"
      else (if .status != "completed" then "active" else (.conclusion // "failure") end)
           + " " + (.databaseId | tostring)
      end' <<<"$RUNS"
}

# Starts a workflow. Returns the status of gh after the given attempts,
# which lie about 20 seconds apart: the dispatch jobs of a release start
# their batches at the same time, and the API asks for a minute once a
# secondary rate limit is hit.
trigger() { # trigger <workflow> <ref> <inputs json object> [attempts]
  local kv out attempt
  local args=()
  while IFS= read -r kv; do args+=(-f "$kv"); done \
    < <(jq -r 'to_entries[] | "\(.key)=\(.value)"' <<<"$3")
  for attempt in $(seq 1 "${4:-5}"); do
    if out=$(gh workflow run "$1" --repo "$REPO" --ref "$2" ${args[@]+"${args[@]}"} 2>&1); then
      return 0
    fi
    echo "triggering $1 at $2 failed, attempt $attempt: $out" >&2
    # jobs that failed together do not retry together
    sleep $((15 + RANDOM % 11))
  done
  return 1
}

rerun() { # rerun <run id> <failed|all>
  if [ "$2" = failed ]; then
    gh run rerun "$1" --failed --repo "$REPO"
  else
    gh run rerun "$1" --repo "$REPO"
  fi
}

note() { # note <line>: the log and the job summary
  echo "$1"
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    echo "$1" >> "$GITHUB_STEP_SUMMARY"
  fi
}

output() { # output <name=value>
  if [ -n "${GITHUB_OUTPUT:-}" ]; then
    echo "$1" >> "$GITHUB_OUTPUT"
  fi
}

Cmd=${1:-}
[ -n "$Cmd" ] || Usage
shift

case "$Cmd" in
targets)
  ONLY=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --only) ONLY="$2"; shift 2 ;;
      *) echo "unknown option $1" >&2; Usage ;;
    esac
  done
  stage_targets "$ONLY"
  ;;

batches)
  SIZE=35
  ONLY=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --size) SIZE="$2"; shift 2 ;;
      --only) ONLY="$2"; shift 2 ;;
      *) echo "unknown option $1" >&2; Usage ;;
    esac
  done
  if ! [[ "$SIZE" =~ ^[1-9][0-9]*$ ]]; then
    echo "::error::the size of a batch must be a positive whole number, not '$SIZE'"
    exit 1
  fi
  ALL=$(stage_targets "$ONLY")
  if [ "$(jq length <<<"$ALL")" -eq 0 ]; then
    echo "::error::no target to build"
    exit 1
  fi
  jq -c --argjson n "$SIZE" '[range(0; length; $n) as $i | .[$i:$i + $n]]' <<<"$ALL"
  ;;

dispatch)
  WORKFLOW="" TITLE="" BATCHES="" EXTRA="{}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) REPO="$2"; shift 2 ;;
      --ref) REF="$2"; shift 2 ;;
      --workflow) WORKFLOW="$2"; shift 2 ;;
      --title) TITLE="$2"; shift 2 ;;
      --batches) BATCHES="$2"; shift 2 ;;
      --input) EXTRA=$(add_input "$EXTRA" "$2"); shift 2 ;;
      --inputs-json) EXTRA=$(jq -cn --argjson inputs "$EXTRA" --argjson more "$2" '$inputs + $more'); shift 2 ;;
      --max-queued) MAX_QUEUED="$2"; shift 2 ;;
      *) echo "unknown option $1" >&2; Usage ;;
    esac
  done
  [ -n "$WORKFLOW" ] && [ -n "$TITLE" ] && [ -n "$BATCHES" ] && [ -n "$REF" ] && [ -n "$REPO" ] || Usage
  list_runs "$WORKFLOW"
  N=$(jq length <<<"$BATCHES")
  # every run of this title waits in the same concurrency group, which drops
  # what waits beyond its queue
  to_start=0
  for i in $(seq 1 "$N"); do
    [ "$(batch_state "$TITLE $i/$N")" = missing ] && to_start=$((to_start + 1))
  done
  waiting=$(( $(active_count "$TITLE") + to_start ))
  if [ "$waiting" -gt "$MAX_QUEUED" ]; then
    echo "::error::runs of $TITLE are $MAX_QUEUED in the queue of the concurrency group; $to_start more would be dropped"
    exit 1
  fi
  started=0 rerun_failed=0 rerun_all=0 skipped=0 failed=0
  note "## Runs of $WORKFLOW ($TITLE i/$N)"
  for i in $(seq 1 "$N"); do
    name="$TITLE $i/$N"
    batch=$(jq -c ".[$((i - 1))]" <<<"$BATCHES")
    state=$(batch_state "$name")
    inputs=$(jq -cn --argjson extra "$EXTRA" --arg name "$name" --arg targets "$batch" \
      '$extra + {name: $name, targets: $targets}')
    case "$state" in
      missing)
        if trigger "$WORKFLOW" "$REF" "$inputs"; then
          started=$((started + 1)); note "- $name: started, $(jq length <<<"$batch") targets"
        else
          failed=$((failed + 1)); note "- $name: not started"
        fi
        ;;
      active*)
        skipped=$((skipped + 1)); note "- $name: already ${state% *}"
        ;;
      success*)
        skipped=$((skipped + 1)); note "- $name: done"
        ;;
      *)
        # a run that did not succeed is re-run; a batch that GitHub refuses
        # to re-run is started again
        mode=all
        case "$state" in failure*) mode=failed ;; esac
        if rerun "${state#* }" "$mode"; then
          if [ "$mode" = failed ]; then
            rerun_failed=$((rerun_failed + 1)); note "- $name: failed jobs re-run"
          else
            rerun_all=$((rerun_all + 1)); note "- $name: ended as ${state% *}, re-run"
          fi
        elif trigger "$WORKFLOW" "$REF" "$inputs"; then
          started=$((started + 1)); note "- $name: started again, its run could not be re-run"
        else
          failed=$((failed + 1)); note "- $name: neither re-run nor started"
        fi
        ;;
    esac
  done
  note "$started started, $rerun_failed re-run with the failed jobs, $rerun_all re-run, $skipped left alone, $failed failed"
  output "started=$started"
  output "failed=$failed"
  [ "$failed" -eq 0 ]
  ;;

*)
  Usage
  ;;
esac
