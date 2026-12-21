#!/usr/bin/env bash
# Unit test of skills/mesh-archive/mesh-archive.sh's reach (PROTOCOL section 9,
# project-role-placement 2.3): a finished task in a class queue,
# tasks/classes/<class>/, is a task message for retention and sweeps with its
# status, as one in a role queue does; an unclaimed one there is held; one
# still running is left. A throwaway bus.
set -u
. "$(dirname "$0")/lib.sh"
unit_setup
MA="$SKILLS/mesh-archive/mesh-archive.sh"

mk_product product
mk_bus bus
allow_repo "$BUS"
NOW=2026-11-10T00:00:00Z

msg() {  # msg <dir under tasks/> <id> <created>: a task.request
  mkdir -p "$BUS/tasks/$1"
  printf -- '---\nid: %s\nfrom: op-main\nto: %s\n' "$2" "$1" > "$BUS/tasks/$1/$2-t.md"
  printf -- 'type: task.request\ncreated: %s\n---\nbody\n' "$3" \
    >> "$BUS/tasks/$1/$2-t.md"
}
st() {  # st <task id> <state> <updated>
  printf '{\n  "task_id": "%s",\n  "agent_id": "n1",\n' "$1" > "$BUS/status/$1.json"
  printf '  "state": "%s",\n  "updated": "%s"\n}\n' "$2" "$3" >> "$BUS/status/$1.json"
}
has() { printf '%s\n' "$out" | grep -c -- "$1"; }  # has <regex>: matching lines
msg classes/linux-server 20261029T1000-0001 2026-10-29T10:00:00Z  # done, 11 days
st 20261029T1000-0001 done 2026-10-29T11:00:00Z
msg roles/mesh.email-monitor 20261029T1000-0002 2026-10-29T10:00:00Z           # done, role queue
st 20261029T1000-0002 done 2026-10-29T11:00:00Z
msg classes/linux-server 20261029T1000-0003 2026-10-29T10:00:00Z  # never claimed
msg classes/hpc-login 20261029T1000-0004 2026-10-29T10:00:00Z     # still running
st 20261029T1000-0004 running 2026-10-29T11:00:00Z
g -C "$BUS" add tasks status
g -C "$BUS" commit -q -m "fixture tasks"
g -C "$BUS" push -q origin main 2>/dev/null

out=$(bash "$MA" --repo "$BUS" --now "$NOW" 2>&1); rc=$?
Q=tasks/classes/linux-server
A1=_archive/2026-10/20261029T1000-0001
check "dry run: exit 0" eq "$rc" 0
check "a finished class-queue task sweeps" \
  eq "$(has "^SWEEP $Q/20261029T1000-0001-t.md -> $A1-t.md\$")" 1
check "with its status" \
  eq "$(has "^SWEEP status/20261029T1000-0001.json -> $A1.json\$")" 1
check "a finished role-queue task still sweeps" \
  eq "$(has '^SWEEP tasks/roles/mesh.email-monitor/20261029T1000-0002-t.md -> ')" 1
check "an unclaimed class-queue task is held" \
  eq "$(has "^HOLD $Q/20261029T1000-0003-t.md: no status, not claimed\$")" 1
check "a running class-queue task is left" eq "$(has 20261029T1000-0004)" 0
check "the summary counts four paths and one hold" \
  eq "$(printf '%s\n' "$out" | grep '^SUMMARY')" "SUMMARY sweep 4 paths, hold 1"
check "a dry run moves nothing" test -f "$BUS/$Q/20261029T1000-0001-t.md"

out=$(bash "$MA" --repo "$BUS" --now "$NOW" --apply 2>&1); rc=$?
check "--apply: exit 0" eq "$rc" 0
g -C "$BUS" fetch -q origin 2>/dev/null
out=$(g -C "$BUS" ls-tree -r --name-only origin/main)
check "--apply: on origin the class-queue task is in the archive, not the queue" \
  eq "$(has '20261029T1000-0001-t.md$'):$(has "^$A1-t.md\$")" "1:1"

unit_done
