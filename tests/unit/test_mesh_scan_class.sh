#!/usr/bin/env bash
# Unit test of the class address (project-role-placement plan 2.3, R3) and
# the scanner's role filter (2.5, R6.S1). mesh-scan-loop.sh scans
# tasks/classes/$MESH_CLASS/ with the test it uses for role queues, and no
# class queue with MESH_CLASS unset or empty; it watches no swe.* role queue.
# mesh-post.sh --to class:<class> writes into tasks/classes/<class>/, with
# to: class:<class>, and its id pre-scan covers that folder; a class not
# matching ^[a-z0-9][a-z0-9-]*$ exits 1 and writes nothing. A throwaway bus,
# POLL 1 s, MAX_WAIT 1 s.
set -u
. "$(dirname "$0")/lib.sh"
unit_setup
SCAN="$SKILLS/mesh-on/mesh-scan-loop.sh"
MP="$SKILLS/mesh-post/mesh-post.sh"
unset MESH_WORKERS_DIR MESH_MAX_WORKERS MESH_HEARTBEAT_SEC MESH_CLASS

mk_product product
mk_bus bus
allow_repo "$BUS"
ID=n1

msg() {  # msg <queue dir under tasks/> <file stem> <id> <type>: print its path
  local d="$BUS/tasks/$1" f
  mkdir -p "$d"
  f="$d/$2.md"
  printf -- '---\nid: %s\ntype: %s\n---\nbody\n' "$3" "$4" > "$f"
  printf '%s\n' "$f"
}
scan() { out=$(bash "$SCAN" "$BUS" "$@" 2>&1); rc=$?; }
work() { printf 'WORK\n'; printf '%s\n' "$@"; }

# --- the class queues (R3.S1, R3.S2)
ls1=$(msg classes/linux-server 20261216T2301-0001-a 20261216T2301-0001 task.request)
hpc=$(msg classes/hpc-login 20261216T2302-0001-b 20261216T2302-0001 task.request)
MESH_CLASS=linux-server scan mesh.email-monitor "$ID" 1 1
check "a linux-server node lists the linux-server task, not the hpc-login one" \
  eq "$rc:$out" "0:$(work "$ls1")"
MESH_CLASS=macos-laptop scan mesh.email-monitor "$ID" 1 1
check "a macos-laptop node lists neither" eq "$rc:$out" "5:IDLE"
scan mesh.email-monitor "$ID" 1 1
check "MESH_CLASS unset: no class queue is scanned" eq "$rc:$out" "5:IDLE"
MESH_CLASS= scan mesh.email-monitor "$ID" 1 1
check "MESH_CLASS empty: no class queue is scanned" eq "$rc:$out" "5:IDLE"
printf '{"state": "accepted", "agent_id": "n2"}\n' > "$BUS/status/20261216T2301-0001.json"
MESH_CLASS=linux-server scan mesh.email-monitor "$ID" 1 1
check "a claimed class task is not listed" eq "$rc:$out" "5:IDLE"
rm -f "$BUS/status/20261216T2301-0001.json"
ls2=$(msg classes/linux-server 20261216T2303-0001-c 20261216T2303-0001 task.cancel)
lsr=$(msg classes/linux-server 20261216T2304-0001-d 20261216T2304-0001 reply)
MESH_CLASS=linux-server scan mesh.email-monitor "$ID" 1 1
check "the class queue takes the role queues' test: a cancel yes, a reply no" \
  eq "$rc:$out" "0:$(work "$ls1" "$ls2")"
rm -rf "$BUS/tasks"

# --- the scanner watches no swe.* role queue (R6.S1)
lib=$(msg roles/mesh.librarian 20261216T2305-0001-e 20261216T2305-0001 task.request)
msg roles/swe.build 20261216T2306-0001-f 20261216T2306-0001 task.request >/dev/null
scan mesh.librarian,swe.build "$ID" 1 1
check "mesh.librarian,swe.build: the librarian task only" eq "$rc:$out" "0:$(work "$lib")"
rm -f "$lib"
scan swe.build "$ID" 1 1
check "swe.build alone: nothing listed" eq "$rc:$out" "5:IDLE"
rm -rf "$BUS/tasks"

# --- mesh-post.sh --to class:<class>
echo "Run the unit thing." > "$T/body.md"
before=$(g -C "$BUS" rev-parse HEAD)
out=$(bash "$MP" --type task.request --title "class task" --body-file "$T/body.md" \
  --to class:linux-server --repo "$BUS" --from op-main 2>&1); rc=$?
check "a class post exits 0" eq "$rc" 0
f=$(printf '%s\n' "$out" | sed -n 's/^  .*  id=[^ ]*  //p')
check "it writes into tasks/classes/linux-server/" \
  test "$(printf '%s\n' "$f" | grep -c "^$BUS/tasks/classes/linux-server/[0-9T]*-[0-9]*-class-task\.md\$")" = 1
check "its to: is class:linux-server" eq "$(sed -n 's/^to: //p' "$f")" class:linux-server
check "the commit holds that file only" \
  eq "$(changed_paths "$BUS" HEAD)" "${f#"$BUS"/}"
check "origin has the post" eq "$(g -C "$BUS_ORIGIN" rev-parse main)" "$(g -C "$BUS" rev-parse HEAD)"

# The id pre-scan covers the class folder: a file there this minute takes its seq.
for try in 1 2 3; do
  stamp=$(date -u +%Y%m%dT%H%M)
  rm -f "$BUS/tasks/classes/linux-server/$stamp-0007-held.md"
  for s in 0001 0002 0003 0004 0005 0006 0007; do
    printf -- '---\nid: %s-%s\n---\n' "$stamp" "$s" \
      > "$BUS/tasks/classes/linux-server/$stamp-$s-held.md"
  done
  out=$(bash "$MP" --type task.request --title "seq" --body-file "$T/body.md" \
    --to class:linux-server --repo "$BUS" --from op-main --dry-run 2>&1)
  id=$(printf '%s\n' "$out" | sed -n 's/^  .*  id=\([^ ]*\)  .*/\1/p')
  g -C "$BUS" reset -q -- tasks
  rm -f "$BUS/tasks/classes/linux-server/$stamp"-*
  [ "$stamp" = "$(date -u +%Y%m%dT%H%M)" ] && break
done
check "the id pre-scan covers the class folder" eq "$id" "$stamp-0008"

# A bad class writes nothing.
n0=$(find "$BUS/tasks" -type f | wc -l | tr -d ' ')
before=$(g -C "$BUS" rev-parse HEAD)
for bad in class:Bad_Class class: class:-lead "class:linux server" class:linux/server \
           class:../x; do
  err=$(bash "$MP" --type task.request --title "bad class" --body-file "$T/body.md" \
    --to "$bad" --repo "$BUS" --from op-main 2>&1 >/dev/null); rc=$?
  check "[$bad]: exit 1 with the message" \
    eq "$rc:$err" "1:mesh-post: invalid class target: $bad"
done
out=$(bash "$MP" --type task.request --title "bad class" --body-file "$T/body.md" \
  --to role:mesh.email-monitor --to class:Bad_Class --repo "$BUS" --from op-main 2>&1); rc=$?
check "a bad class beside a good target: exit 1" eq "$rc" 1
check "a bad class writes no file" eq "$(find "$BUS/tasks" -type f | wc -l | tr -d ' ')" "$n0"
check "and commits nothing" eq "$(g -C "$BUS" rev-parse HEAD)" "$before"
check "and makes no folder" test ! -e "$BUS/tasks/classes/Bad_Class"

unit_done
