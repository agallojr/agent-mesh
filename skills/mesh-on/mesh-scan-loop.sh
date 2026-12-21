#!/usr/bin/env bash
# mesh-scan-loop.sh — mesh poll loop, read-only but for its last_poll heartbeat
# (below). The Claude poller parks on this
# script as ONE SYNCHRONOUS Bash call and acts on its exit. It exits when there
# is real work (or a stop/layout signal), or with IDLE at MAX_WAIT_SEC — the
# poller re-launches immediately on IDLE (a token-trivial re-park).
# The deadline (150 s) sits under Claude Code's 180 s cap on a subagent's
# foreground Bash call (2.1.319 moves a longer call to the background, and a
# poller can then end its turn and go deaf) and under the 5-min prompt-cache
# TTL, so each re-park reads the poller's context from cache; a longer park
# lets the cache expire and the re-park re-writes the whole context at the
# cache-write price. Never
# launch it as a background call: a background child is not guaranteed to
# survive the poller ending its turn, which orphans the node.
#
# Heartbeat (PROTOCOL 4.3): a scan iteration rewrites last_poll (UTC, to
# the second) in the node's own agents/<AGENT_ID>.yaml and pushes it through
# mesh-commit.sh, in a commit that holds only that file, once the recorded
# last_poll is MESH_HEARTBEAT_SEC old (900 s by default; set from the
# identity file by the poller). A scan before that writes and pushes nothing,
# so a re-park does not double it, and heartbeats are one heartbeat interval
# to one interval plus one poll interval apart. A node whose poller has
# stopped shows an old last_poll (mesh-check's mesh-stale.sh flags it after 3
# intervals). On every scan, whether or not a heartbeat is due, a checkout
# with commits not yet on origin (a lost race, or a failed registration,
# status or result push) makes one push attempt, so those go out at the next
# scan, not a heartbeat interval later. A failed push neither stops nor delays
# the scan: the next nap is cut by the time the heartbeat took. Nothing here runs
# after the scanner exits, so nothing writes last_poll once the poller stops.
# A node with no agents/<AGENT_ID>.yaml gets no heartbeat. These heartbeats
# are the scanner's only git writes; mesh-commit.sh applies the git gate's
# rules to them itself. The pull and submodule updates stay read-only and
# ungated; a gitlink staged in the index is lifted out around the pull, so
# the rebase of an unpushed heartbeat cannot commit it.
#
# Worker mode (PROTOCOL 8, "Workers"): with MESH_WORKERS_DIR set (the
# poller's workers folder, one subfolder per running task) and
# MESH_MAX_WORKERS (the cap, read as mesh-workers.sh cap reads it), WORK lists
# the worker lines FINISHED <id> and TIMEOUT <id> first, then cancels,
# queries, replies and submissions at any load, then the oldest task.requests
# up to the free slots; STOP comes only once no worker is left. With
# MESH_WORKERS_DIR unset or empty it behaves exactly as before worker mode.
#
# Queues (PROTOCOL 3.1): tasks/roles/<role>/ for each mesh role of ROLES_CSV
# (mesh-roles.sh drops the rest: pod roles come from the task, never from a
# node's setup); tasks/classes/$MESH_CLASS/ when MESH_CLASS
# (the poller sets it to AGENT_CONTEXT) is set, with the same claimable test;
# and the inbox tasks/<AGENT_ID>/.
#
# Usage: mesh-scan-loop.sh <REPO> <ROLES_CSV> <AGENT_ID> [POLL_SEC] [MAX_WAIT_SEC]
#        MAX_WAIT_SEC defaults to $MESH_MAX_WAIT_SEC, else 150. The last nap
#        leaves room for one more pull and scan, so a call ends by about
#        MAX_WAIT_SEC, under the 180 s subagent Bash cap. Sleeps are cut to
#        the time left, so any POLL_SEC works. 0 disables the IDLE deadline.
#        MESH_SCAN_LIST=1 mesh-scan-loop.sh <REPO> prints the submodule paths a
#        cycle would update, one per line, and exits 0 before any pull or write.
# Exit:  0 + "WORK\n<file>\n..."        -> claimable tasks, fresh replies, and/or
#                                          undrained library.submits (mesh.librarian);
#                                          in worker mode FINISHED <id> and
#                                          TIMEOUT <id> lines come first
#        2 + "STOP"                     -> ~/.mesh-stop present (in worker mode,
#                                          and no worker subfolder left)
#        3 + "UPGRADE\n<bus> <prod>"    -> BUS_LAYOUT < product LAYOUT_VERSION
#        4 + "STALE_PRODUCT\n<bus> <prod>" -> BUS_LAYOUT > product LAYOUT_VERSION
#        5 + "IDLE"                     -> no work within MAX_WAIT_SEC; re-park
#
# Submodules are read from .gitmodules. Each one not under spaces/ (product,
# swe-pod) goes on main at origin's tip through mesh-follow-main.sh, when due
# (MESH_FOLLOW_SEC, below), which
# leaves a checkout with work it could lose as it is; the bus's gitlink for it
# is bookkeeping, never read. MESH_PRODUCT_TRACK is ignored. A memory space
# (spaces/*, product/spec/memory-spaces.md §4.2) is updated only once this
# node has initialized it (<path>/.git exists), always with
# --remote --merge so it follows the space's branch tip. The scanner never
# initializes a space: mesh-load or the poller clones it on first need.
#
# Portable across macOS and Linux: verified under bash 3.2 (macOS default) as
# well as bash 4/5, and uses only POSIX-safe sed/grep/git/sleep (BSD and GNU
# userland alike). No `timeout` dependency (absent on macOS). No bashisms newer
# than 3.2.
set -uo pipefail

REPO="${1:?repo path}"
SCAN_DIR=$(cd "$(dirname "$0")" && pwd)

# Every git network call here, and in the scripts it runs, gives up on a
# stalled https remote (under 1000 B/s for 20 s) instead of overrunning the
# park, and never waits on a credential prompt.
: "${GIT_HTTP_LOW_SPEED_LIMIT:=1000}" "${GIT_HTTP_LOW_SPEED_TIME:=20}"
: "${GIT_TERMINAL_PROMPT:=0}"
export GIT_HTTP_LOW_SPEED_LIMIT GIT_HTTP_LOW_SPEED_TIME GIT_TERMINAL_PROMPT

update_paths() {  # submodule paths a cycle updates, one per line, file order
  git config -f "$REPO/.gitmodules" --get-regexp '^submodule\..*\.path$' \
    2>/dev/null | while read -r _ p; do
      case "$p" in
        spaces/*) [ -e "$REPO/$p/.git" ] || continue ;;  # not yet cloned here
      esac
      printf '%s\n' "$p"
    done
}

# List mode: report the update set and stop, before any pull or file write.
if [ "${MESH_SCAN_LIST:-}" = 1 ]; then
  update_paths
  exit 0
fi

ROLES="${2:?roles csv}"; AGENT_ID="${3:?agent id}"
# Only mesh roles have queues: mesh-roles.sh drops a swe.* pod role (it
# comes from the task, PROTOCOL 2) and any unknown role, such as an old name.
ROLES=$(bash "$SCAN_DIR/mesh-roles.sh" "$ROLES" 2>/dev/null)
# The node's environment class (AGENT_CONTEXT, set by the poller as
# MESH_CLASS): its queue tasks/classes/<class>/ is scanned. Unset, empty or
# not a class name: no class queue.
CLASS="${MESH_CLASS:-}"
case "$CLASS" in
  [abcdefghijklmnopqrstuvwxyz0123456789]*)
    case "$CLASS" in *[!abcdefghijklmnopqrstuvwxyz0123456789-]*) CLASS="" ;; esac ;;
  *) CLASS="" ;;
esac
POLL="${4:-240}"
MAX_WAIT="${5:-${MESH_MAX_WAIT_SEC:-150}}"
# Wake-once ledger: one path per line for edge-triggered items that never get a
# status file (replies to our queries, and library.submits we must drain). Kept
# the historical filename for continuity. Purely a dedupe set of paths.
SEEN="${MESH_SEEN_FILE:-$HOME/.mesh-seen-replies}"
touch "$SEEN" 2>/dev/null || true

# IDLE deadline bookkeeping (bash 3.2-safe; SECONDS is builtin). MAX_WAIT=0
# disables the deadline (old block-forever behavior, for non-harness callers).
SECONDS=0

# mesh-commit.sh's functions (sourcing runs nothing): the gitlink lift
# and the heartbeat (mc_heartbeat, with REPO, AGENT_ID and MESH_HEARTBEAT_SEC
# set).
. "$SCAN_DIR/mesh-commit.sh"
MC_PARENT=$PPID  # a heartbeat is never written once this caller is orphaned
MC_PUSH_PENDING=1  # a scan with a commit not on origin makes one push attempt
MC_HEARTBEAT_PUSHES=1  # one push per heartbeat: the next scan's pull carries it

# Code submodules (mesh-follow-main.sh, one fetch each) are followed only
# when the bus pull brought commits (a task posted, a status written) or
# MESH_FOLLOW_SEC (default MESH_HEARTBEAT_SEC, else 900) has passed since
# the last follow; the time is kept in the bus's git dir, never committed.
FOLLOW_SEC="${MESH_FOLLOW_SEC:-${MESH_HEARTBEAT_SEC:-900}}"
case "$FOLLOW_SEC" in ''|*[!0-9]*) FOLLOW_SEC=900 ;; esac
FOLLOW_STAMP=$(git -C "$REPO" rev-parse --absolute-git-dir 2>/dev/null)
[ -n "$FOLLOW_STAMP" ] && FOLLOW_STAMP="$FOLLOW_STAMP/mesh-follow-main.last"
follow_due() {  # follow_due <yes|no: the pull moved the bus>
  local last
  [ "$1" = yes ] && return 0
  last=$(cat "$FOLLOW_STAMP" 2>/dev/null) || return 0
  case "$last" in ''|*[!0-9]*) return 0 ;; esac
  [ $(( $(date +%s) - last )) -ge "$FOLLOW_SEC" ]
}

fm() {  # fm <key> <file> -> first frontmatter value for key
  sed -n "s/^$1:[[:space:]]*//p" "$2" | head -1
}

claimable() {  # exit 0 iff task file is claimable now (actionable + no status)
  local f="$1" id type
  id=$(fm id "$f"); [ -n "$id" ] || return 1
  type=$(fm type "$f")
  case "$type" in task.request|task.cancel|query) ;; *) return 1 ;; esac
  [ ! -f "$REPO/status/$id.json" ]
}

# Worker mode only (see the header). mesh-workers.sh is sourced for its cap
# rule; sourcing it runs nothing.
WDIR="${MESH_WORKERS_DIR:-}"
if [ -n "$WDIR" ]; then
  . "$SCAN_DIR/mesh-workers.sh"
  CAP=$(mw_cap "${MESH_MAX_WORKERS:-}")
  [ "${#CAP}" -le 9 ] || CAP=999999999  # more than any node runs; no overflow
  WSTEP=2
  [ "$POLL" -lt 2 ] 2>/dev/null && WSTEP=$POLL
  [ "$WSTEP" -ge 1 ] 2>/dev/null || WSTEP=1
fi

deadline_due() {  # deadline_due <file> <now>: 0 if it holds a whole number <= now
  local v
  [ -f "$1" ] || return 1
  v=$(sed -n '1{s/^[[:space:]]*//;s/[[:space:]]*$//;p;}' "$1" 2>/dev/null)
  case "$v" in ""|*[!0123456789]*) return 1 ;; esac
  v=${v#"${v%%[!0]*}"}; [ -n "$v" ] || v=0  # leading zeros are decimal
  [ "${#v}" -le 18 ] || return 1            # past any clock: not due
  [ "$v" -le "$2" ]
}

worker_scan() {  # sets WRUN (worker subfolders) and WLINES (worker lines)
  local d id now names
  WRUN=0; WLINES=""
  now=$(date -u +%s)
  names=$(for d in "$WDIR"/*/; do
            [ -d "$d" ] || continue
            d=${d%/}; printf '%s\n' "${d##*/}"
          done | LC_ALL=C sort)
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    WRUN=$((WRUN + 1))
    if [ -e "$WDIR/$id/.done" ]; then
      WLINES="${WLINES}FINISHED $id
"
    elif deadline_due "$WDIR/$id/deadline" "$now"; then
      WLINES="${WLINES}TIMEOUT $id
"
    fi
  done <<EOF
$names
EOF
}

worker_nap() {  # worker_nap <s>: sleep, checking the workers folder each step
  local end=$((SECONDS + $1)) s
  while [ "$SECONDS" -lt "$end" ]; do
    s=$((end - SECONDS)); [ "$s" -gt "$WSTEP" ] && s=$WSTEP
    sleep "$s"
    worker_scan
    if [ -f "$HOME/.mesh-stop" ] && [ "$WRUN" -eq 0 ]; then echo STOP; exit 2; fi
    if [ -n "$WLINES" ]; then printf 'WORK\n%s' "$WLINES"; exit 0; fi
  done
}

worker_lines() {  # the WORK lines in worker mode, from the scan's hits
  local f type cq="" rp="" sub="" req="" room=0
  worker_scan
  if [ "${#hits[@]}" -gt 0 ]; then
    for f in "${hits[@]}"; do
      type=$(fm type "$f")
      case "$type" in
        task.request) req="$req$(fm id "$f")"$'\t'"$f
" ;;  # sorted on the id before the tab
        task.cancel|query) cq="$cq$f
" ;;
        reply) rp="$rp$f
" ;;
        *) sub="$sub$f
" ;;
      esac
    done
  fi
  if [ ! -f "$HOME/.mesh-stop" ] && [ "$WRUN" -lt "$CAP" ]; then
    room=$((CAP - WRUN))
  fi
  printf '%s%s%s%s' "$WLINES" "$cq" "$rp" "$sub"
  if [ "$room" -gt 0 ] && [ -n "$req" ]; then
    printf '%s' "$req" | LC_ALL=C sort | head -n "$room" | cut -f2-
  fi
}

while :; do
  if [ -n "$WDIR" ]; then
    worker_scan
    [ -f "$HOME/.mesh-stop" ] && [ "$WRUN" -eq 0 ] && { echo STOP; exit 2; }
  else
    [ -f "$HOME/.mesh-stop" ] && { echo STOP; exit 2; }
  fi
  iter_start=$SECONDS

  # read-only, ungated; failures are transient -> keep looping. A staged
  # gitlink is lifted out around the pull and put back (mesh-commit.sh). A
  # rebase this pull starts and that stops on a conflict is aborted, so the
  # checkout is never left mid-rebase; the local commit stays as it was. A
  # rebase or merge already in progress (by hand, say) is left alone: no pull.
  head_before=$(git -C "$REPO" rev-parse -q --verify HEAD 2>/dev/null)
  if ! mc_in_progress; then
    mc_lift_gitlinks
    git -C "$REPO" pull --rebase --quiet >/dev/null 2>&1 || \
      git -C "$REPO" rebase --abort >/dev/null 2>&1 || true
    mc_restore_gitlinks
  fi
  moved=no
  [ "$(git -C "$REPO" rev-parse -q --verify HEAD 2>/dev/null)" != "$head_before" ] &&
    moved=yes
  follow=no
  follow_due "$moved" && follow=yes
  # One submodule per call, so one bad path never blocks the rest. stdin is
  # /dev/null so git cannot read the path list the loop is iterating.
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "$p" in
      spaces/*)  # initialized space: follow its branch tip, keep local commits
        git -C "$REPO" submodule update --remote --merge --quiet -- "$p" \
          </dev/null 2>/dev/null || true ;;
      *)  # a code submodule, when due: on main at origin's tip; its stderr
        # is dropped here, and check-ready.sh names one left detached or behind
        [ "$follow" = yes ] || continue
        bash "$SCAN_DIR/mesh-follow-main.sh" "$REPO" "$p" \
          </dev/null >/dev/null 2>&1 || true ;;
    esac
  done <<EOF
$(update_paths)
EOF
  if [ "$follow" = yes ] && [ -n "$FOLLOW_STAMP" ]; then
    date +%s > "$FOLLOW_STAMP" 2>/dev/null || true
  fi

  # layout check: bus stamp vs product's expected layout (unstamped -> 0)
  BUS=$(cat "$REPO/BUS_LAYOUT" 2>/dev/null || echo 0)
  PROD=$(cat "$REPO/product/spec/LAYOUT_VERSION" 2>/dev/null || echo 0)
  if [ "$BUS" -lt "$PROD" ] 2>/dev/null; then
    printf 'UPGRADE\n%s %s\n' "$BUS" "$PROD"; exit 3
  fi
  if [ "$BUS" -gt "$PROD" ] 2>/dev/null; then
    printf 'STALE_PRODUCT\n%s %s\n' "$BUS" "$PROD"; exit 4
  fi

  hits=()
  IFS=',' read -ra RS <<< "$ROLES"
  for r in ${RS[@]+"${RS[@]}"}; do
    for f in "$REPO/tasks/roles/$r"/*.md; do
      [ -e "$f" ] || continue
      if claimable "$f"; then
        hits+=("$f")
      elif [ "$(fm type "$f")" = library.submit ] && ! grep -qxF "$f" "$SEEN"; then
        # A library.submit is not claimable (never gets a status file) but the
        # librarian must drain it. Wake the poller ONCE per submit — the drain
        # does not delete the queue file (the archive sweep moves it), so an
        # unguarded wake would re-fire every cycle. Same seen-once guard as
        # replies. Only a mesh.librarian node scans tasks/roles/mesh.librarian/,
        # so this wake is naturally scoped to the node that can drain it.
        hits+=("$f"); printf '%s\n' "$f" >> "$SEEN"   # wake once per submit
      fi
    done
  done
  # This node's class queue (PROTOCOL 3.1): any node of the class may claim
  # a task there, by the same accept-as-claim test as a role queue.
  if [ -n "$CLASS" ]; then
    for f in "$REPO/tasks/classes/$CLASS"/*.md; do
      [ -e "$f" ] || continue
      claimable "$f" && hits+=("$f")
    done
  fi
  for f in "$REPO/tasks/$AGENT_ID"/*.md; do
    [ -e "$f" ] || continue
    if claimable "$f"; then
      hits+=("$f")
    elif [ "$(fm type "$f")" = reply ] && ! grep -qxF "$f" "$SEEN"; then
      hits+=("$f"); printf '%s\n' "$f" >> "$SEEN"   # wake once per reply
    fi
  done

  [ -n "$WDIR" ] && wlines=$(worker_lines)

  # The scan is done: record it (the heartbeat), then act on what it found.
  # An orphaned scanner (its caller gone) writes none and ends.
  mc_heartbeat || { [ $? -eq 3 ] && { echo IDLE; exit 5; }; }

  if [ -n "$WDIR" ]; then
    [ -n "$wlines" ] && { printf 'WORK\n%s\n' "$wlines"; exit 0; }
  elif [ "${#hits[@]}" -gt 0 ]; then
    printf 'WORK\n'; printf '%s\n' "${hits[@]}"; exit 0
  fi

  # IDLE deadline: return before the 180 s subagent Bash cap and the cache
  # TTL so the poller re-parks on a cache read. The last sleep is cut to the
  # time left less this iteration's length, then one final scan runs, so the
  # call ends by about MAX_WAIT and a POLL at or above MAX_WAIT still sleeps
  # before IDLE instead of returning at once and making the poller re-park
  # every few seconds. The nap is also cut by the time this iteration took,
  # so a slow heartbeat push does not delay the next scan.
  cycle=$(( SECONDS - iter_start ))
  nap=$(( POLL - cycle ))
  if [ "$MAX_WAIT" -gt 0 ] 2>/dev/null; then
    left=$(( MAX_WAIT - SECONDS - cycle ))
    [ "$left" -gt 0 ] || { echo IDLE; exit 5; }
    [ "$left" -lt "$nap" ] && nap="$left"
  fi
  if [ -n "$WDIR" ]; then
    [ "$nap" -gt 0 ] 2>/dev/null && worker_nap "$nap"
  else
    [ "$nap" -gt 0 ] 2>/dev/null && sleep "$nap"
  fi
done
