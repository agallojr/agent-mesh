#!/usr/bin/env bash
# mesh-stale.sh -- name the nodes that have stopped polling, and the tasks
# they hold. Read-only. mesh-check runs it after its pull and reports its
# lines verbatim, first, under "Nodes not polling".
#
# Usage: mesh-stale.sh <REPO> [--now <YYYY-MM-DDTHH:MM:SSZ>]
#        mesh-stale.sh <REPO> --live <class> [--now <UTC>]
#        mesh-stale.sh <REPO> --lost --project proj:<name> [--bound <s>] [--now <UTC>]
#   --now defaults to the current UTC time.
#
# For each <REPO>/agents/*.yaml, with interval its heartbeat_sec (900 s
# when absent or not a whole number) and age the whole s from its last_poll to now:
#   age > 3 * interval:
#     NOT POLLING <agent_id> <agent_name>: last poll <age> s ago at
#       <last_poll>, interval <interval> s; holds <held>      (one line)
#   no last_poll (or one not of the form above):
#     NO LAST POLL <agent_id> <agent_name>; holds <held>
#   otherwise nothing for that node.
# <held> is "<task id> <state>" for each <REPO>/status/*.json whose agent_id
# is the node's and whose state is accepted or running, joined by ", ", in
# task id order; or "nothing". A node's poller rewrites last_poll once per
# heartbeat interval while it is live, an executor's run included, so a
# last_poll older than 3 intervals (2700 s by default) means the poller
# stopped (PROTOCOL 4.3).
#
# --live <class> (a SWE Pod lead, before each mesh dispatch): one line
#   LIVE <class> <k>
# <k> the nodes whose context: is <class> and whose last_poll is at most 3
# heartbeat intervals old, to the s: the nodes the default mode does not
# name. Exit 0 when <k> is at least 1, 1 when it is 0.
#
# --lost --project proj:<name> (the lead, each cycle): for each task.request
# under tasks/classes/*/ and tasks/roles/*/ whose project: is proj:<name>, in
# task id order, one of
#   UNCLAIMED <task id> <to>: posted <age> s ago, bound <bound> s
#     no status, and its created: more than <bound> s ago
#   ORPHANED <task id> <to>: <state>, its node not polling
#     status accepted or running, and its agent_id a node the default mode
#     names, or one with no agents/ record
# and nothing for any other task, nor for one a task.cancel from its sender
# (the same from:) already names in its cancels:, so a task withdrawn by
# mesh-withdraw.sh's CANCEL SENT is never reported, withdrawn or resent twice.
# --bound is a whole number of s, at least 1; 2700 when not given. Exit 0.
#
# Exit status: 0 (but --live, above), or 2 for a usage error.
# Portable: bash 3.2+, POSIX sed and awk; no GNU or BSD date flags.
set -u

usage() {
  {
    echo "usage: mesh-stale.sh <REPO> [--now <YYYY-MM-DDTHH:MM:SSZ>]"
    echo "       mesh-stale.sh <REPO> --live <class> [--now <UTC>]"
    echo "       mesh-stale.sh <REPO> --lost --project proj:<name> [--bound <s>] [--now <UTC>]"
  } >&2
  exit 2
}

[ $# -ge 1 ] || usage
REPO="$1"; shift
NOW=""; MODE=stale; LIVE_CLASS=""; LOST=0; PROJECT=""; BOUND=""
while [ $# -gt 0 ]; do
  case "$1" in
    --now) [ $# -ge 2 ] || usage; NOW="$2"; shift 2 ;;
    --live) [ $# -ge 2 ] || usage; LIVE_CLASS="$2"; MODE=live; shift 2 ;;
    --lost) LOST=1; shift ;;
    --project) [ $# -ge 2 ] || usage; PROJECT="$2"; shift 2 ;;
    --bound) [ $# -ge 2 ] || usage; BOUND="$2"; shift 2 ;;
    *) usage ;;
  esac
done
[ -d "$REPO" ] || usage
LC='abcdefghijklmnopqrstuvwxyz0123456789'
is_name() {  # ^[a-z0-9][a-z0-9-]*$, explicit lists, not locale ranges
  case "$1" in [$LC]*) ;; *) return 1 ;; esac
  case "$1" in *[!$LC-]*) return 1 ;; esac
  return 0
}
if [ "$LOST" = 1 ]; then
  [ "$MODE" = stale ] || usage
  MODE=lost
  case "$PROJECT" in proj:*) is_name "${PROJECT#proj:}" || usage ;; *) usage ;; esac
  if [ -z "$BOUND" ]; then
    BOUND=2700
  else
    case "$BOUND" in *[!0123456789]*|??????????*) usage ;; esac
    BOUND=$((10#$BOUND))
    [ "$BOUND" -ge 1 ] || usage
  fi
else
  [ -z "$PROJECT" ] && [ -z "$BOUND" ] || usage
fi
[ "$MODE" != live ] || is_name "$LIVE_CLASS" || usage

D='[0123456789]'
is_utc() {  # YYYY-MM-DDTHH:MM:SSZ
  case "$1" in
    $D$D$D$D-$D$D-$D${D}T$D$D:$D$D:$D${D}Z) return 0 ;;
  esac
  return 1
}
[ -n "$NOW" ] || NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
is_utc "$NOW" || usage

epoch() {  # whole s since 1970-01-01T00:00:00Z, no date(1) flavor needed
  printf '%s\n' "$1" | awk -F'[-T:Z]' '
    function days(y, m, d,   era, yoe, doy, doe) {
      y -= (m <= 2)
      era = int((y >= 0 ? y : y - 399) / 400)
      yoe = y - era * 400
      doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1
      doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
      return era * 146097 + doe - 719468
    }
    { printf "%d\n", days($1 + 0, $2 + 0, $3 + 0) * 86400 + $4 * 3600 + $5 * 60 + $6 }'
}

yv() {  # yv <key> <file>: first value, comment and quotes off
  sed -n "s/^$1:[[:space:]]*//p" "$2" | head -1 \
    | sed -e 's/[[:space:]][[:space:]]*#.*$//' -e 's/[[:space:]]*$//' \
          -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"
}

jv() {  # jv <key> <file>: a JSON string value, the file read as one line
  tr '\n' ' ' < "$2" \
    | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -1
}

# Every held task once: "<task id> <state> <agent id>", in task id order.
# (A function, not inline: bash 3.2 misparses a case inside $(...).)
collect_held() {
  local f st tid
  for f in "$REPO"/status/*.json; do
    [ -f "$f" ] || continue
    st=$(jv state "$f")
    case "$st" in accepted|running) ;; *) continue ;; esac
    tid=$(basename "$f" .json)
    printf '%s %s %s\n' "$tid" "$st" "$(jv agent_id "$f")"
  done | LC_ALL=C sort
}
HELD=$(collect_held)

held_by() {  # held_by <agent id>
  local h
  h=$(printf '%s\n' "$HELD" | awk -v a="$1" '
    $3 == a { out = out (out == "" ? "" : ", ") $1 " " $2 }
    END { print out }')
  [ -n "$h" ] || h="nothing"
  printf '%s\n' "$h"
}

NOW_S=$(epoch "$NOW")

# The age rule, one line per node: "<agent id> <polling 0|1> <context>", and
# for a node not polling, its default-mode line after a tab. Polling means a
# last_poll at most 3 heartbeat intervals old.
node_lines() {
  local f id name interval last age ctx
  for f in "$REPO"/agents/*.yaml; do
    [ -f "$f" ] || continue
    id=$(yv agent_id "$f")
    [ -n "$id" ] || id=$(basename "$f" .yaml)
    name=$(yv agent_name "$f")
    ctx=$(yv context "$f")
    interval=$(yv heartbeat_sec "$f")
    case "$interval" in ""|*[!0123456789]*|??????????*) interval=900 ;; esac
    interval=$((10#$interval))  # leading zeros are decimal
    [ "$interval" -ge 1 ] || interval=900
    last=$(yv last_poll "$f")
    if ! is_utc "$last"; then
      printf '%s 0 %s\tNO LAST POLL %s %s; holds %s\n' "$id" "$ctx" "$id" "$name" \
        "$(held_by "$id")"
      continue
    fi
    age=$(( NOW_S - $(epoch "$last") ))
    if [ "$age" -gt $(( 3 * interval )) ]; then
      printf '%s 0 %s\tNOT POLLING %s %s: last poll %s s ago at %s, interval %s s; holds %s\n' \
        "$id" "$ctx" "$id" "$name" "$age" "$last" "$interval" "$(held_by "$id")"
    else
      printf '%s 1 %s\n' "$id" "$ctx"
    fi
  done
}
NODES=$(node_lines)

case "$MODE" in
  stale)
    # cut, not sed: BSD sed reads [^\t] as "not \ or t" (lines with a t drop)
    printf '%s\n' "$NODES" | cut -s -f2-
    exit 0 ;;
  live)
    k=$(printf '%s\n' "$NODES" | awk -v c="$LIVE_CLASS" '$2 == "1" && $3 == c' | wc -l)
    k=$((k + 0))
    echo "LIVE $LIVE_CLASS $k"
    [ "$k" -ge 1 ] && exit 0
    exit 1 ;;
esac

# --lost: the task.requests of the project, in task id order.
polling() {  # polling <agent id>: 0 if its record shows it polling
  printf '%s\n' "$NODES" | awk -v a="$1" '$1 == a && $2 == "1" { f = 1 } END { exit !f }'
}
fmv() {  # fmv <key> <file>: its value in the front matter, comment and quotes off
  awk -v k="$1" 'NR == 1 { if ($0 != "---") exit; next }
    $0 == "---" { exit }
    index($0, k ":") == 1 { print substr($0, length(k) + 2); exit }' "$2" \
    | sed -e 's/[[:space:]][[:space:]]*#.*$//' -e 's/^[[:space:]]*//' \
          -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"
}
lost_tasks() {  # "<task id>\t<file>" for each candidate, sorted on the id
  local f id
  for f in "$REPO"/tasks/classes/*/*.md "$REPO"/tasks/roles/*/*.md; do
    [ -f "$f" ] || continue
    [ "$(fmv type "$f")" = task.request ] || continue
    [ "$(fmv project "$f")" = "$PROJECT" ] || continue
    id=$(fmv id "$f")
    [ -n "$id" ] || continue
    printf '%s\t%s\n' "$id" "$f"
  done | LC_ALL=C sort
}
collect_cancels() {  # "<cancels> <from>" for each task.cancel on the bus
  local f c
  for f in "$REPO"/tasks/*/*.md "$REPO"/tasks/roles/*/*.md \
           "$REPO"/tasks/classes/*/*.md; do
    [ -f "$f" ] || continue
    [ "$(fmv type "$f")" = task.cancel ] || continue
    c=$(fmv cancels "$f")
    [ -n "$c" ] || continue
    printf '%s %s\n' "$c" "$(fmv from "$f")"
  done
}
CANCELS=$(collect_cancels)
withdrawn() {  # withdrawn <task id> <its from>: 0 if a cancel from its sender names it
  [ -n "$2" ] || return 1
  printf '%s\n' "$CANCELS" \
    | awk -v t="$1" -v s="$2" '$1 == t && $2 == s { f = 1 } END { exit !f }'
}
TAB=$(printf '\t')
lost_tasks | while IFS=$TAB read -r id f; do
  [ -n "$id" ] || continue
  withdrawn "$id" "$(fmv from "$f")" && continue
  to=$(fmv to "$f")
  sf="$REPO/status/$id.json"
  if [ ! -f "$sf" ]; then
    created=$(fmv created "$f")
    is_utc "$created" || continue
    age=$(( NOW_S - $(epoch "$created") ))
    if [ "$age" -gt "$BOUND" ]; then
      echo "UNCLAIMED $id $to: posted $age s ago, bound $BOUND s"
    fi
    continue
  fi
  st=$(jv state "$sf")
  case "$st" in accepted|running) ;; *) continue ;; esac
  polling "$(jv agent_id "$sf")" && continue
  echo "ORPHANED $id $to: $st, its node not polling"
done
exit 0
