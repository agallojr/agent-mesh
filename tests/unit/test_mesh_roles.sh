#!/usr/bin/env bash
# Unit test of skills/mesh-on/mesh-roles.sh (R17): a node's role list less
# every entry that is not a mesh role (mesh.librarian, mesh.librarian.<label>,
# mesh.email-monitor), in order, comma-joined on stdout; one stderr line per
# dropped entry, a pod role's or an unknown role's; exit 0; and 2 for a usage
# error.
set -u
. "$(dirname "$0")/lib.sh"
unit_setup
MR="$SKILLS/mesh-on/mesh-roles.sh"

run() {  # run <csv>: sets out, err and rc
  out=$(bash "$MR" "$1" 2>"$T/err"); rc=$?
  err=$(cat "$T/err")
}

run mesh.librarian,swe.build
check "mesh.librarian,swe.build: stdout mesh.librarian" eq "$out" mesh.librarian
check "mesh.librarian,swe.build: the stderr line" \
  eq "$err" "swe.build is a pod role, which nodes no longer hold"
check "mesh.librarian,swe.build: exit 0" eq "$rc" 0

run "swe.lead, mesh.email-monitor ,,mesh.librarian.qcfd,swe.doc"
check "order kept, blanks and spaces dropped" \
  eq "$out" "mesh.email-monitor,mesh.librarian.qcfd"
check "one stderr line per pod role, in order" \
  eq "$err" "swe.lead is a pod role, which nodes no longer hold
swe.doc is a pod role, which nodes no longer hold"
check "exit 0 with two pod roles" eq "$rc" 0

run mesh.librarian,mesh.email-monitor
check "only mesh roles: the list as given" \
  eq "$out" "mesh.librarian,mesh.email-monitor"
check "only mesh roles: no stderr" eq "$err" ""

run "macworker,librarian,mesh.librarian,archiver,email-monitor"
check "old names dropped" eq "$out" "mesh.librarian"
check "one unknown-role line per old name, in order" \
  eq "$err" "macworker is an unknown role
librarian is an unknown role
archiver is an unknown role
email-monitor is an unknown role"
check "exit 0 with unknown roles" eq "$rc" 0

run "mesh.librarian.,mesh.archiver,user.skeptic"
check "no other mesh. or user. name is a node role" eq "$out" ""
check "each named unknown" eq "$err" "mesh.librarian. is an unknown role
mesh.archiver is an unknown role
user.skeptic is an unknown role"

run swe.build
check "only a pod role: empty stdout" eq "$out" ""
check "only a pod role: its stderr line" \
  eq "$err" "swe.build is a pod role, which nodes no longer hold"
check "only a pod role: exit 0" eq "$rc" 0

run ""
check "an empty list: empty stdout, no stderr, exit 0" eq "$rc:$out:$err" "0::"

bash "$MR" >/dev/null 2>&1; rc=$?
check "no argument is a usage error" eq "$rc" 2
bash "$MR" a b >/dev/null 2>&1; rc=$?
check "two arguments is a usage error" eq "$rc" 2

unit_done
