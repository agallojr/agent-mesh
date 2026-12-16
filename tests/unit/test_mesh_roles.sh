#!/usr/bin/env bash
# Unit test of skills/mesh-on/mesh-roles.sh (project-role-placement plan 2.5,
# R6.S1): a node's role list less every swe.* entry and every empty one, in
# order, comma-joined on stdout; one stderr line per dropped pod role; exit 0;
# and 2 for a usage error.
set -u
. "$(dirname "$0")/lib.sh"
unit_setup
MR="$SKILLS/mesh-on/mesh-roles.sh"

run() {  # run <csv>: sets out, err and rc
  out=$(bash "$MR" "$1" 2>"$T/err"); rc=$?
  err=$(cat "$T/err")
}

run librarian,swe.build
check "librarian,swe.build: stdout librarian" eq "$out" librarian
check "librarian,swe.build: the stderr line" \
  eq "$err" "swe.build is a pod role, which nodes no longer hold"
check "librarian,swe.build: exit 0" eq "$rc" 0

run "swe.lead, build ,,install,swe.doc,slurm.submit"
check "order kept, blanks and spaces dropped" eq "$out" "build,install,slurm.submit"
check "one stderr line per pod role, in order" \
  eq "$err" "swe.lead is a pod role, which nodes no longer hold
swe.doc is a pod role, which nodes no longer hold"
check "exit 0 with two pod roles" eq "$rc" 0

run librarian,archiver,email-monitor
check "no pod role: the list as given" eq "$out" "librarian,archiver,email-monitor"
check "no pod role: no stderr" eq "$err" ""

run swe.build
check "only a pod role: empty stdout" eq "$out" ""
check "only a pod role: its stderr line" \
  eq "$err" "swe.build is a pod role, which nodes no longer hold"
check "only a pod role: exit 0" eq "$rc" 0

run ""
check "an empty list: empty stdout, no stderr, exit 0" eq "$rc:$out:$err" "0::"

run "swe,build.swe,swe-build"
check "only a swe. prefix is a pod role" eq "$out" "swe,build.swe,swe-build"

bash "$MR" >/dev/null 2>&1; rc=$?
check "no argument is a usage error" eq "$rc" 2
bash "$MR" a b >/dev/null 2>&1; rc=$?
check "two arguments is a usage error" eq "$rc" 2

unit_done
