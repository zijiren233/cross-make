#!/bin/bash
# Fans a release out into runs of a chunk workflow.
#
#   ci-dispatch.sh chunks   --count 20 [--only "<targets>"]
#   ci-dispatch.sh dispatch --workflow multi-target.yml --title "linux-x86_64 chunk" \
#                          --chunks "$CHUNKS" [--input name=value] [--inputs-json '{}']
#   ci-dispatch.sh wait     --workflow multi-target.yml --title "linux-x86_64 chunk" \
#                          --then '[{"workflow": "native.yml", "inputs": {"tag": "v1"}}]' \
#                          --self build-on-linux-aarch64.yml --self-input resume=true
#
# chunks   prints the target list of targets.yaml as a JSON array of equally
#          sized chunks, at most --count of them.
# dispatch starts one run of the chunk workflow per chunk. A chunk whose run
#          is queued or running, or ended in success, is left alone; a failed
#          one gets its failed jobs re-run.
# wait     polls the chunk workflow until no run of this wave is left, then
#          triggers the workflows of --then. Near the end of --budget it
#          triggers --self with the same inputs instead and leaves the waiting
#          to that run.
#
# The title of a chunk run is "<title> <i>/<n>", with i counted from 1.
set -euo pipefail

REPO="${GITHUB_REPOSITORY:-}"
REF="${GITHUB_REF:-}"
TARGETS_YAML=scripts/targets.yaml
POLL=60
BUDGET=18900
MAX_QUEUED=100

Usage() {
  sed -n '/^# Fans/,/^# The title/p' "$0" | sed -e 's/^# \{0,1\}//' >&2
  exit 2
}

# "name=value" pairs to a JSON object, merged into the one given.
add_input() { # add_input <json object> <name=value>
  jq -cn --argjson inputs "$1" --arg kv "$2" \
    '$inputs + {($kv | split("=")[0]): ($kv | split("=")[1:] | join("="))}'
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

# The chunk runs of this wave that are queued or running.
active_count() { # active_count <title>
  jq --arg title "$1 " --arg branch "${REF#refs/*/}" '
    [.[] | select(.headBranch == $branch)
         | select(.displayTitle | startswith($title))
         | select(.status != "completed")] | length' <<<"$RUNS"
}

# "missing", "active <id>" or "<conclusion> <id>" of the newest run of a chunk.
chunk_state() { # chunk_state <title>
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
# their chunks at the same time, and the API asks for a minute once a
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
chunks)
  COUNT=20
  ONLY=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --count) COUNT="$2"; shift 2 ;;
      --only) ONLY="$2"; shift 2 ;;
      *) echo "unknown option $1" >&2; Usage ;;
    esac
  done
  if ! [[ "$COUNT" =~ ^[1-9][0-9]*$ ]]; then
    echo "::error::the number of chunks must be a positive whole number, not '$COUNT'"
    exit 1
  fi
  ALL=$(yq -o=json -I=0 '[.targets[] | .ID // .TARGET]' "$TARGETS_YAML")
  if [ -n "$ONLY" ]; then
    case "$ONLY" in
      \[*) WANT=$(jq -e 'if type == "array" then map(tostring) else error("not an array") end' <<<"$ONLY") ;;
      *) WANT=$(printf '%s\n' $ONLY | jq -R . | jq -s .) ;;
    esac
    MISSING=$(jq -n --argjson all "$ALL" --argjson want "$WANT" '$want - $all')
    if [ "$(jq length <<<"$MISSING")" -gt 0 ]; then
      echo "::error::not in $TARGETS_YAML: $(jq -r 'join(" ")' <<<"$MISSING")"
      exit 1
    fi
    # the order of the target list, each name once
    ALL=$(jq -cn --argjson all "$ALL" --argjson want "$WANT" \
      '$want | map(. as $t | $all | index($t)) | unique | map($all[.])')
  fi
  TOTAL=$(jq length <<<"$ALL")
  if [ "$TOTAL" -eq 0 ]; then
    echo "::error::no target to build"
    exit 1
  fi
  # never more chunks than targets; a remainder goes to the first chunks, so
  # that no chunk is empty
  [ "$COUNT" -le "$TOTAL" ] || COUNT=$TOTAL
  jq -c --argjson n "$COUNT" '
    length as $total | ($total / $n | floor) as $base | ($total % $n) as $rest
    | [range(0; $n) as $i
       | ($i * $base + ([$i, $rest] | min)) as $start
       | ($base + (if $i < $rest then 1 else 0 end)) as $size
       | .[$start:$start + $size]]' <<<"$ALL"
  ;;

dispatch)
  WORKFLOW="" TITLE="" CHUNKS="" EXTRA="{}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) REPO="$2"; shift 2 ;;
      --ref) REF="$2"; shift 2 ;;
      --workflow) WORKFLOW="$2"; shift 2 ;;
      --title) TITLE="$2"; shift 2 ;;
      --chunks) CHUNKS="$2"; shift 2 ;;
      --input) EXTRA=$(add_input "$EXTRA" "$2"); shift 2 ;;
      --inputs-json) EXTRA=$(jq -cn --argjson inputs "$EXTRA" --argjson more "$2" '$inputs + $more'); shift 2 ;;
      --max-queued) MAX_QUEUED="$2"; shift 2 ;;
      *) echo "unknown option $1" >&2; Usage ;;
    esac
  done
  [ -n "$WORKFLOW" ] && [ -n "$TITLE" ] && [ -n "$CHUNKS" ] && [ -n "$REF" ] && [ -n "$REPO" ] || Usage
  list_runs "$WORKFLOW"
  N=$(jq length <<<"$CHUNKS")
  # every run of this title waits in the same concurrency group, which drops
  # what waits beyond its queue
  to_start=0
  for i in $(seq 1 "$N"); do
    [ "$(chunk_state "$TITLE $i/$N")" = missing ] && to_start=$((to_start + 1))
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
    chunk=$(jq -c ".[$((i - 1))]" <<<"$CHUNKS")
    state=$(chunk_state "$name")
    inputs=$(jq -cn --argjson extra "$EXTRA" --arg name "$name" --arg targets "$chunk" \
      '$extra + {name: $name, targets: $targets}')
    case "$state" in
      missing)
        if trigger "$WORKFLOW" "$REF" "$inputs"; then
          started=$((started + 1)); note "- $name: started, $(jq length <<<"$chunk") targets"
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
        # a run that did not succeed is re-run; a chunk that GitHub refuses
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

wait)
  WORKFLOW="" TITLE="" THEN="[]" SELF="" SELF_INPUTS="{}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --repo) REPO="$2"; shift 2 ;;
      --ref) REF="$2"; shift 2 ;;
      --workflow) WORKFLOW="$2"; shift 2 ;;
      --title) TITLE="$2"; shift 2 ;;
      --then) THEN="$2"; shift 2 ;;
      --self) SELF="$2"; shift 2 ;;
      --self-input) SELF_INPUTS=$(add_input "$SELF_INPUTS" "$2"); shift 2 ;;
      --poll) POLL="$2"; shift 2 ;;
      --budget) BUDGET="$2"; shift 2 ;;
      *) echo "unknown option $1" >&2; Usage ;;
    esac
  done
  [ -n "$WORKFLOW" ] && [ -n "$TITLE" ] && [ -n "$REF" ] && [ -n "$REPO" ] || Usage
  deadline=$(( $(date +%s) + BUDGET ))
  outages=0
  while :; do
    if list_runs "$WORKFLOW"; then
      outages=0
      active=$(active_count "$TITLE")
    else
      outages=$((outages + 1))
      active=-1
      if [ "$outages" -ge 10 ]; then
        echo "::error::the runs of $WORKFLOW could not be listed $outages times"
        exit 1
      fi
    fi
    if [ "$active" -eq 0 ]; then
      echo "no run of $TITLE is left"
      failed=0
      while IFS= read -r next; do
        workflow=$(jq -r .workflow <<<"$next")
        if trigger "$workflow" "$REF" "$(jq -c .inputs <<<"$next")"; then
          note "- $workflow started"
        else
          failed=$((failed + 1)); note "- $workflow not started"
        fi
      done < <(jq -c '.[]' <<<"$THEN")
      [ "$failed" -eq 0 ]
      exit
    fi
    now=$(date +%s)
    if [ "$now" -ge "$deadline" ]; then
      if [ -n "$SELF" ]; then
        trigger "$SELF" "$REF" "$SELF_INPUTS" \
          || { echo "::error::$SELF could not be triggered to keep waiting"; exit 1; }
        note "runs of $TITLE are still active: $SELF goes on waiting"
        exit 0
      fi
      echo "::error::$active runs of $TITLE are still active after $BUDGET seconds"
      exit 1
    fi
    echo "$active runs of $TITLE active, $(( (deadline - now) / 60 )) minutes left"
    sleep "$POLL"
  done
  ;;

*)
  Usage
  ;;
esac
