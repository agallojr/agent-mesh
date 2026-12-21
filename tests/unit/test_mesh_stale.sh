#!/usr/bin/env bash
# Unit test of skills/mesh-check/mesh-stale.sh (R2, and project-role-placement
# plan 2.6 for --live and --lost, R7 and R8): with --now fixed, a node
# whose last poll is strictly older than 3 of its heartbeat intervals
# (heartbeat_sec from its record, 900 s when absent or not a number; 2700 s by
# default) is named NOT POLLING with its age in s and the accepted and running
# tasks it holds; a node at 1 or exactly 3 intervals prints nothing; a node
# with no last_poll is named NO LAST POLL. poll_interval_sec plays no part. It
# is read-only. --live counts a class's live nodes by that rule; --lost names
# a project's tasks unclaimed past the bound or held by a node not polling.
set -u
. "$(dirname "$0")/lib.sh"
unit_setup
MS="$SKILLS/mesh-check/mesh-stale.sh"

R="$T/bus"
mkdir -p "$R/agents" "$R/status"
node() {  # node <id> <name> <heartbeat_sec or -> <last_poll or ->
  {
    echo "schema_version: 1"
    echo "agent_id: $1"
    echo "agent_name: $2"
    echo "poll_interval_sec: 60"
    [ "$3" = - ] || echo "heartbeat_sec: $3"
    [ "$4" = - ] || echo "last_poll: $4"
  } > "$R/agents/$1.yaml"
}
status() {  # status <task id> <agent id> <state>
  cat > "$R/status/$1.json" <<EOF
{
  "schema_version": 1,
  "task_id": "$1",
  "agent_id": "$2",
  "agent_name": "whoever",
  "state": "$3",
  "error": null
}
EOF
}
NOW=2026-10-29T15:04:00Z
node n1 node-one - 2026-10-29T15:04:00Z      # 0 s
node n2 node-two - 2026-10-29T14:49:00Z      # 900 s, 1 interval
node n3 node-three - 2026-10-29T14:19:00Z    # 2700 s, exactly 3 intervals
node n4 node-four - 2026-10-29T14:18:59Z     # 2701 s
node nn node-none - -                        # no last_poll
: > "$R/agents/.gitkeep"
status 20261029T1400-0001 n4 running
status 20261029T1300-0002 n4 accepted
status 20261029T1200-0003 n4 done
status 20261029T1100-0004 n4 failed
status 20261029T1401-0005 n1 running
status 20261029T1402-0006 n3 accepted
printf '{"task_id": "20261029T1403-0007", "agent_id": "nn", "state": "running"}\n' \
  > "$R/status/20261029T1403-0007.json"
: > "$R/status/.gitkeep"

snap() { (cd "$R" && find . -type f -exec cksum {} \; | LC_ALL=C sort); }
before=$(snap)
out=$(bash "$MS" "$R" --now "$NOW"); rc=$?
expected="NOT POLLING n4 node-four: last poll 2701 s ago at 2026-10-29T14:18:59Z, interval 900 s; holds 20261029T1300-0002 accepted, 20261029T1400-0001 running
NO LAST POLL nn node-none; holds 20261029T1403-0007 running"
check "exit 0" eq "$rc" 0
check "exactly the 2701 s node and the node with no last_poll" eq "$out" "$expected"
check "the 2700 s node prints nothing" eq "$(printf '%s\n' "$out" | grep -c ' n3 ')" 0
check "the 900 s node prints nothing" eq "$(printf '%s\n' "$out" | grep -c ' n2 ')" 0
check "done and failed tasks are not held" \
  eq "$(printf '%s\n' "$out" | grep -c -e 1200-0003 -e 1100-0004)" 0
check "read-only" eq "$(snap)" "$before"

# A node's own heartbeat_sec sets its threshold; poll_interval_sec (60 s in
# every record here) does not; a non-number heartbeat_sec is 900 s; quoting.
R="$T/bus2"
mkdir -p "$R/agents" "$R/status"
node a5 hb-120-ok 120 2026-10-29T14:58:00Z     # 360 s at 120 s: not flagged
node a6 hb-120-late 120 2026-10-29T14:57:59Z   # 361 s at 120 s: flagged
node a7 hb-absent - 2026-10-29T15:00:59Z       # 181 s: not flagged at the 900 s default
node a9 hb-junk abc 2026-10-29T14:18:59Z       # 2701 s, non-number: 900 s default
printf 'agent_id: a8\nagent_name: "quoted name"  # a comment\nheartbeat_sec: "900"\nlast_poll: "2026-10-29T14:00:00Z"\n' \
  > "$R/agents/a8.yaml"
node c1 lead-zero-08 08 2026-10-29T15:03:35Z   # 25 s at 8 s (not octal): flagged
node c2 lead-zero-09 09 2026-10-29T15:03:50Z   # 10 s at 9 s: not flagged
node c3 lead-zero-0900 0900 2026-10-29T14:48:00Z   # 960 s at 900 s: not flagged
node c4 lead-zero-0100 0100 2026-10-29T14:58:59Z   # 301 s at 100 s: flagged
node c5 zero-00 00 2026-10-29T14:18:59Z        # 00 is 900 s: 2701 s flagged
out=$(bash "$MS" "$R" --now "$NOW"); rc=$?
expected="NOT POLLING a6 hb-120-late: last poll 361 s ago at 2026-10-29T14:57:59Z, interval 120 s; holds nothing
NOT POLLING a8 quoted name: last poll 3840 s ago at 2026-10-29T14:00:00Z, interval 900 s; holds nothing
NOT POLLING a9 hb-junk: last poll 2701 s ago at 2026-10-29T14:18:59Z, interval 900 s; holds nothing
NOT POLLING c1 lead-zero-08: last poll 25 s ago at 2026-10-29T15:03:35Z, interval 8 s; holds nothing
NOT POLLING c4 lead-zero-0100: last poll 301 s ago at 2026-10-29T14:58:59Z, interval 100 s; holds nothing
NOT POLLING c5 zero-00: last poll 2701 s ago at 2026-10-29T14:18:59Z, interval 900 s; holds nothing"
check "own interval, absent interval, non-number, leading zeros and quoted values" eq "$out" "$expected"

# Ages across a day, a month, a year and a leap day.
R="$T/bus3"
mkdir -p "$R/agents"
node b1 year-end 60 2026-12-31T23:59:00Z
out=$(bash "$MS" "$R" --now 2027-01-01T00:04:00Z)
check "age across a year end" \
  eq "$out" "NOT POLLING b1 year-end: last poll 300 s ago at 2026-12-31T23:59:00Z, interval 60 s; holds nothing"
node b1 leap 60 2028-02-28T23:59:00Z
out=$(bash "$MS" "$R" --now 2028-03-01T00:00:00Z)
check "age across a leap day" \
  eq "$out" "NOT POLLING b1 leap: last poll 86460 s ago at 2028-02-28T23:59:00Z, interval 60 s; holds nothing"
node b1 fresh 60 2026-10-29T15:04:30Z
out=$(bash "$MS" "$R" --now "$NOW")
check "a last_poll after now prints nothing" eq "$out" ""
rm -f "$R/agents/b1.yaml"
out=$(bash "$MS" "$R" --now "$NOW"); rc=$?
check "no node files prints nothing and exits 0" eq "$rc:$out" "0:"

# The default now is the current UTC time.
node b2 just-now 60 "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
out=$(bash "$MS" "$R"); rc=$?
check "without --now a fresh node prints nothing" eq "$rc:$out" "0:"

# --live <class> (project-role-placement plan 2.6, R7): the nodes of that
# context whose last_poll is at most 3 heartbeat intervals old, to the s.
R="$T/bus4"
mkdir -p "$R/agents" "$R/status"
lnode() {  # lnode <id> <context> <heartbeat_sec> <last_poll or ->
  {
    echo "agent_id: $1"
    echo "agent_name: node-$1"
    echo "context: $2"
    echo "heartbeat_sec: $3"
    [ "$4" = - ] || echo "last_poll: $4"
  } > "$R/agents/$1.yaml"
}
lnode s1 linux-server 900 2026-10-29T12:04:00Z      # 10800 s at 900 s: stopped
out=$(bash "$MS" "$R" --live linux-server --now "$NOW"); rc=$?
check "one linux-server node 10800 s old at 900 s: LIVE 0, exit 1 (R7.S1)" \
  eq "$rc:$out" "1:LIVE linux-server 0"
lnode s2 linux-server 900 2026-10-29T14:19:00Z      # exactly 2700 s: live
out=$(bash "$MS" "$R" --live linux-server --now "$NOW"); rc=$?
check "one stopped and one live: LIVE 1, exit 0 (R7.S2)" \
  eq "$rc:$out" "0:LIVE linux-server 1"
lnode m1 macos-laptop 900 2026-10-29T15:00:00Z      # live, another class
out=$(bash "$MS" "$R" --live linux-server --now "$NOW"); rc=$?
check "a live macos-laptop node is not counted" eq "$rc:$out" "0:LIVE linux-server 1"
lnode s3 linux-server 120 2026-10-29T14:58:00Z      # 360 s at 120 s: live
lnode s4 linux-server 120 2026-10-29T14:57:59Z      # 361 s at 120 s: stopped
lnode s5 linux-server 900 -                         # no last_poll: not live
printf 'agent_id: s6\ncontext: "linux-server"  # quoted\nlast_poll: 2026-10-29T15:03:00Z\n' \
  > "$R/agents/s6.yaml"                               # default 900 s: live
lnode s7 linux-server-2 900 2026-10-29T15:03:00Z    # a longer class name
out=$(bash "$MS" "$R" --live linux-server --now "$NOW"); rc=$?
check "own interval, no last_poll, quoting, and an exact class match" \
  eq "$rc:$out" "0:LIVE linux-server 3"
out=$(bash "$MS" "$R" --now "$NOW" --live macos-laptop); rc=$?
check "--now before --live" eq "$rc:$out" "0:LIVE macos-laptop 1"
out=$(bash "$MS" "$R" --live hpc-login --now "$NOW"); rc=$?
check "a class with no node: LIVE 0, exit 1" eq "$rc:$out" "1:LIVE hpc-login 0"

# --lost --project (plan 2.6, R8): task.requests of that project under
# tasks/classes/*/ and tasks/roles/*/, in task id order.
R="$T/bus5"
mkdir -p "$R/agents" "$R/status"
lnode live1 linux-server 900 2026-10-29T15:00:00Z
lnode dead1 linux-server 900 2026-10-29T10:00:00Z
ltask() {  # ltask <dir under tasks/> <id> <created> <type> <project or ->
  local to="$1"
  case "$1" in
    classes/*) to="class:${1#classes/}" ;;
    roles/*) to="role:${1#roles/}" ;;
  esac
  mkdir -p "$R/tasks/$1"
  {
    echo "---"
    echo "id: $2"
    echo "to: $to"
    echo "type: $4"
    echo "created: $3"
    [ "$5" = - ] || echo "project: $5"
    echo "---"
    echo "body"
  } > "$R/tasks/$1/$2-t.md"
}
lstatus() {  # lstatus <task id> <agent id> <state>
  printf '{\n  "task_id": "%s",\n  "agent_id": "%s",\n  "state": "%s"\n}\n' \
    "$1" "$2" "$3" > "$R/status/$1.json"
}
P=proj:unit-pod
ltask classes/linux-server 20261029T1417-0001 2026-10-29T14:17:20Z task.request $P  # 2800 s
ltask classes/linux-server 20261029T1420-0001 2026-10-29T14:20:40Z task.request $P  # 2600 s
ltask roles/mesh.librarian 20261029T1300-0001 2026-10-29T13:00:00Z task.request $P        # claimed, dead owner
lstatus 20261029T1300-0001 dead1 running
ltask classes/linux-server 20261029T1301-0001 2026-10-29T13:01:00Z task.request $P  # accepted, dead
lstatus 20261029T1301-0001 dead1 accepted
ltask classes/linux-server 20261029T1302-0001 2026-10-29T13:02:00Z task.request $P  # live owner
lstatus 20261029T1302-0001 live1 running
ltask classes/linux-server 20261029T1303-0001 2026-10-29T13:03:00Z task.request $P  # blocked, dead
lstatus 20261029T1303-0001 dead1 blocked
ltask classes/linux-server 20261029T1304-0001 2026-10-29T13:04:00Z task.request $P  # done
lstatus 20261029T1304-0001 dead1 done
ltask classes/linux-server 20261029T1305-0001 2026-10-29T13:05:00Z task.request $P  # no record
lstatus 20261029T1305-0001 gone1 running
ltask classes/linux-server 20261029T1200-0001 2026-10-29T12:00:00Z task.request proj:other
ltask classes/linux-server 20261029T1201-0001 2026-10-29T12:01:00Z task.cancel $P
ltask classes/linux-server 20261029T1202-0001 2026-10-29T12:02:00Z task.request -
ltask dead1 20261029T1203-0001 2026-10-29T12:03:00Z task.request $P                 # an inbox
snap5() { (cd "$R" && find . -type f -exec cksum {} \; | LC_ALL=C sort); }
before=$(snap5)
out=$(bash "$MS" "$R" --lost --project $P --now "$NOW"); rc=$?
expected="ORPHANED 20261029T1300-0001 role:mesh.librarian: running, its node not polling
ORPHANED 20261029T1301-0001 class:linux-server: accepted, its node not polling
ORPHANED 20261029T1305-0001 class:linux-server: running, its node not polling
UNCLAIMED 20261029T1417-0001 class:linux-server: posted 2800 s ago, bound 2700 s"
check "--lost: unclaimed past the bound and orphaned, in task id order (R8.S1)" \
  eq "$rc:$out" "0:$expected"
check "--lost is read-only" eq "$(snap5)" "$before"
out=$(bash "$MS" "$R" --lost --project $P --bound 2500 --now "$NOW"); rc=$?
check "--bound 2500 adds the 2600 s task" \
  eq "$(printf '%s\n' "$out" | grep '^UNCLAIMED')" \
  "UNCLAIMED 20261029T1417-0001 class:linux-server: posted 2800 s ago, bound 2500 s
UNCLAIMED 20261029T1420-0001 class:linux-server: posted 2600 s ago, bound 2500 s"
out=$(bash "$MS" "$R" --now "$NOW" --bound 2800 --project $P --lost); rc=$?
check "a task exactly at the bound is not UNCLAIMED" \
  eq "$rc:$(printf '%s\n' "$out" | grep -c '^UNCLAIMED')" "0:0"
out=$(bash "$MS" "$R" --lost --project proj:nothing-here --now "$NOW"); rc=$?
check "--lost for a project with no task: nothing, exit 0" eq "$rc:$out" "0:"

# A task its sender has already withdrawn by a task.cancel (mesh-withdraw.sh,
# CANCEL SENT) is skipped, so the lead never withdraws or resends it twice;
# a cancel from anyone else, or a task.request naming it, does not count.
sent() {  # sent <dir under tasks/> <id> <type> <from> <cancels>: a message
  mkdir -p "$R/tasks/$1"
  {
    echo "---"
    echo "id: $2"
    echo "from: $4"
    case "$1" in
      classes/*) echo "to: class:${1#classes/}" ;;
      *) echo "to: $1" ;;
    esac
    echo "type: $3"
    echo "created: 2026-10-29T14:00:00Z"
    echo "project: $P"
    [ "$5" = - ] || echo "cancels: $5"
    echo "---"
    echo "body"
  } > "$R/tasks/$1/$2-m.md"
}
sent classes/linux-server 20261029T1306-0001 task.request op-main -  # withdrawn
lstatus 20261029T1306-0001 dead1 running
sent dead1 20261029T1430-0001 task.cancel op-main 20261029T1306-0001
sent classes/linux-server 20261029T1307-0001 task.request op-main -  # not its sender
lstatus 20261029T1307-0001 dead1 accepted
sent dead1 20261029T1431-0001 task.cancel op-phone 20261029T1307-0001
sent classes/linux-server 20261029T1308-0001 task.request op-main -  # not a cancel
lstatus 20261029T1308-0001 dead1 running
sent dead1 20261029T1432-0001 task.request op-main 20261029T1308-0001
out=$(bash "$MS" "$R" --lost --project $P --now "$NOW"); rc=$?
expected="ORPHANED 20261029T1300-0001 role:mesh.librarian: running, its node not polling
ORPHANED 20261029T1301-0001 class:linux-server: accepted, its node not polling
ORPHANED 20261029T1305-0001 class:linux-server: running, its node not polling
ORPHANED 20261029T1307-0001 class:linux-server: accepted, its node not polling
ORPHANED 20261029T1308-0001 class:linux-server: running, its node not polling
UNCLAIMED 20261029T1417-0001 class:linux-server: posted 2800 s ago, bound 2700 s"
check "--lost skips a task a task.cancel from its sender names, only that one (R8)" \
  eq "$rc:$out" "0:$expected"

# Usage errors.
for bad in "--live" "--lost" "--lost --project" "--lost --project unit-pod" \
           "--lost --project proj:Bad" "--lost --project $P --bound 0" \
           "--lost --project $P --bound abc" "--lost --project $P --bound" \
           "--live linux-server --lost --project $P" "--live Bad_Class" \
           "--project $P" "--bound 10"; do
  # shellcheck disable=SC2086
  bash "$MS" "$R" $bad --now "$NOW" >/dev/null 2>&1; rc=$?
  check "usage error [$bad]" eq "$rc" 2
done
bash "$MS" >/dev/null 2>&1; rc=$?
check "no repo is a usage error" eq "$rc" 2
bash "$MS" "$R" --now 2026-10-29 >/dev/null 2>&1; rc=$?
check "a malformed --now is a usage error" eq "$rc" 2
bash "$MS" "$T/no-such-bus" >/dev/null 2>&1; rc=$?
check "a missing repo is a usage error" eq "$rc" 2

unit_done
