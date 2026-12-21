#!/usr/bin/env bash
# Unit test of skills/mesh-post/mesh-withdraw.sh (project-role-placement plan
# 2.6, R8): one case per row of its table. A task no node has claimed is
# withdrawn by writing its status straight to cancelled, in a commit that
# holds only that status file, and the scanner then lists it no more; a lost
# race leaves nothing behind and says TAKEN; a task whose node is not polling
# gets a task.cancel in that node's inbox; a task whose node polls, or that
# has ended, is left alone. A throwaway bus.
set -u
. "$(dirname "$0")/lib.sh"
unit_setup
MW="$SKILLS/mesh-post/mesh-withdraw.sh"
MP="$SKILLS/mesh-post/mesh-post.sh"
SCAN="$SKILLS/mesh-on/mesh-scan-loop.sh"
MC="$SKILLS/mesh-on/mesh-commit.sh"
unset MESH_WORKERS_DIR MESH_MAX_WORKERS MESH_HEARTBEAT_SEC MESH_CLASS

mk_product product
mk_bus bus
allow_repo "$BUS"
NOW=2026-10-29T15:04:00Z
echo "Run the unit thing." > "$T/body.md"

post() {  # post <title> [--from <id>]: post a class task, print its id
  bash "$MP" --type task.request --title "$1" --body-file "$T/body.md" \
    --to class:linux-server --project proj:unit-pod --repo "$BUS" \
    --from "${2:-op-main}" 2>&1 | sed -n 's/^  .*  id=\([^ ]*\)  .*/\1/p'
}
node() {  # node <id> <last_poll>: commit a node record
  printf 'agent_id: %s\nagent_name: node-%s\ncontext: linux-server\nheartbeat_sec: 900\nlast_poll: %s\n' \
    "$1" "$1" "$2" > "$BUS/agents/$1.yaml"
  bash "$MC" "$BUS" "register $1" "agents/$1.yaml" >/dev/null
}
claim() {  # claim <task id> <agent id> <state>: commit its status
  printf '{\n  "task_id": "%s",\n  "agent_id": "%s",\n  "state": "%s"\n}\n' \
    "$1" "$2" "$3" > "$BUS/status/$1.json"
  bash "$MC" "$BUS" "status $1 -> $3" "status/$1.json" >/dev/null
}
wd() { out=$(bash "$MW" "$@" --repo "$BUS" 2>&1); rc=$?; }
jv() { tr '\n' ' ' < "$2" | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p"; }

# --- no task file
wd 20261029T1500-0009 --from op-main --now "$NOW"
check "no task file: UNKNOWN, exit 2" eq "$rc:$out" "2:UNKNOWN 20261029T1500-0009"

# --- not the sender's
A=$(post "not yours")
head=$(g -C "$BUS" rev-parse HEAD)
wd "$A" --from op-phone --now "$NOW"
check "another sender: NOT YOURS, exit 1" eq "$rc:$out" "1:NOT YOURS $A"
check "NOT YOURS writes nothing" test ! -e "$BUS/status/$A.json" -a "$(g -C "$BUS" rev-parse HEAD)" = "$head"

# --- no status: WITHDRAWN (R8.S1)
B=$(post "withdraw me")
out=$(MESH_CLASS=linux-server bash "$SCAN" "$BUS" mesh.email-monitor n9 1 1 2>&1)
check "before: the scanner lists the task" \
  test "$(printf '%s\n' "$out" | grep -c "/tasks/classes/linux-server/$B-")" = 1
head=$(g -C "$BUS" rev-parse HEAD)
wd "$B" --from op-main --now "$NOW"
check "an unclaimed task: WITHDRAWN, exit 0" eq "$rc:$out" "0:WITHDRAWN $B"
S="$BUS/status/$B.json"
check "its status is cancelled" eq "$(jv state "$S")" cancelled
check "its agent_id is the withdrawer" eq "$(jv agent_id "$S")" op-main
check "accepted is now" eq "$(jv accepted "$S")" "$NOW"
check "updated is now" eq "$(jv updated "$S")" "$NOW"
check "its progress" eq "$(jv progress "$S")" "withdrawn by its sender"
check "its task_id" eq "$(jv task_id "$S")" "$B"
check "one commit" eq "$(g -C "$BUS" rev-list --count "$head..HEAD")" 1
check "the commit holds only the status file" eq "$(changed_paths "$BUS" HEAD)" "status/$B.json"
check "the bus still pins the product at the pin" eq "$(g -C "$BUS" rev-parse HEAD:product)" "$PIN"
check "origin has it" eq "$(g -C "$BUS_ORIGIN" rev-parse main)" "$(g -C "$BUS" rev-parse HEAD)"
out=$(MESH_CLASS=linux-server bash "$SCAN" "$BUS" mesh.email-monitor n9 1 1 2>&1)
check "after: the scanner no longer lists the task" \
  test "$(printf '%s\n' "$out" | grep -c "/tasks/classes/linux-server/$B-")" = 0
wd "$B" --from op-main --now "$NOW"
check "withdrawn again: ENDED cancelled, exit 1" eq "$rc:$out" "1:ENDED $B cancelled"

# Identity from the identity file, as mesh-post.sh resolves it.
C=$(post "from identity" n5)
printf 'AGENT_ID=n5\nREPO_PATH=%s\n' "$BUS" > "$HOME/.agent-identity.env"
out=$(bash "$MW" "$C" --now "$NOW" 2>&1); rc=$?
check "identity and repo from the identity file: WITHDRAWN" eq "$rc:$out" "0:WITHDRAWN $C"
check "its agent_id is the identity's" eq "$(jv agent_id "$BUS/status/$C.json")" n5
rm -f "$HOME/.agent-identity.env"

# --dry-run decides the case and writes nothing.
D=$(post "dry run")
head=$(g -C "$BUS" rev-parse HEAD)
wd "$D" --from op-main --now "$NOW" --dry-run
check "--dry-run prints the case" eq "$rc:$out" "0:WITHDRAWN $D"
check "--dry-run writes and commits nothing" \
  test ! -e "$BUS/status/$D.json" -a "$(g -C "$BUS" rev-parse HEAD)" = "$head"
check "--dry-run stages nothing" eq "$(g -C "$BUS" diff --cached --name-only)" ""

# --- the push lost: another node claimed it first. A pre-push hook makes
# another node's claim reach origin between the pull and the push.
E=$(post "lost race")
OTHER="$T/other"
g clone -q "$BUS_ORIGIN" "$OTHER" 2>/dev/null
mkdir -p "$BUS/.git/hooks"
cat > "$BUS/.git/hooks/pre-push" <<EOF
#!/bin/sh
[ -e "$T/raced" ] && exit 0
: > "$T/raced"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_PREFIX
git -C "$OTHER" pull -q --rebase >/dev/null 2>&1
mkdir -p "$OTHER/status"
printf '{\n  "task_id": "%s",\n  "agent_id": "n7",\n  "state": "accepted"\n}\n' "$E" \
  > "$OTHER/status/$E.json"
git -C "$OTHER" add -- "status/$E.json"
git -C "$OTHER" commit -q -m "status $E -> accepted" -- "status/$E.json"
git -C "$OTHER" push -q origin HEAD >/dev/null 2>&1
exit 0
EOF
chmod +x "$BUS/.git/hooks/pre-push"
head=$(g -C "$BUS" rev-parse HEAD)
wd "$E" --from op-main --now "$NOW"
rm -f "$BUS/.git/hooks/pre-push"
check "the race ran" test -e "$T/raced"
check "a lost race: TAKEN, exit 1" eq "$rc:$out" "1:TAKEN $E"
check "origin keeps the other node's claim" \
  eq "$(g -C "$BUS_ORIGIN" show "main:status/$E.json" | tr '\n' ' ' | sed -n 's/.*"agent_id": "\([^"]*\)".*/\1/p')" n7
check "no local commit is left" eq "$(g -C "$BUS" rev-list --count "origin/main..HEAD")" 0
check "nothing staged is left" eq "$(g -C "$BUS" diff --cached --name-only)" ""
check "no local withdraw status is left" \
  test "$(cat "$BUS/status/$E.json" 2>/dev/null | grep -c cancelled)" = 0

# --- claimed, its node not polling: CANCEL SENT (R8.S2)
node live1 2026-10-29T15:00:00Z
node dead1 2026-10-29T10:00:00Z
for st in accepted running blocked; do
  F=$(post "dead $st")
  claim "$F" dead1 "$st"
  head=$(g -C "$BUS" rev-parse HEAD)
  wd "$F" --from op-main --now "$NOW"
  check "$st, its node not polling: CANCEL SENT, exit 0" eq "$rc:$out" "0:CANCEL SENT $F"
  c=$(g -C "$BUS" diff-tree -r --no-commit-id --name-only HEAD)
  check "$st: one commit, one task.cancel in the owner's inbox" \
    test "$(g -C "$BUS" rev-list --count "$head..HEAD"):$(printf '%s\n' "$c" | grep -c '^tasks/dead1/')" = "1:1"
  cf="$BUS/$c"
  check "$st: the cancel names the task, from the sender" \
    eq "$(sed -n 's/^type: //p;s/^cancels: //p;s/^from: //p' "$cf" | tr '\n' ' ')" "op-main task.cancel $F "
  check "$st: its status is unchanged" eq "$(jv state "$BUS/status/$F.json")" "$st"
done
G=$(post "no record")
claim "$G" gone1 running
wd "$G" --from op-main --now "$NOW"
check "an owner with no node record is not polling: CANCEL SENT" eq "$rc:$out" "0:CANCEL SENT $G"

# --- the task.cancel post fails: its local commit and file are taken back,
# so nothing goes out later unseen, and --lost still names the task (R8). A
# pre-push hook rejects every push.
J=$(post "cancel not posted")
claim "$J" dead1 running
head=$(g -C "$BUS" rev-parse HEAD)
printf '#!/bin/sh\nexit 1\n' > "$BUS/.git/hooks/pre-push"
chmod +x "$BUS/.git/hooks/pre-push"
wd "$J" --from op-main --now "$NOW"
rm -f "$BUS/.git/hooks/pre-push"
last=$(printf '%s\n' "$out" | tail -1)
check "a failed cancel post: REFUSED, exit 1" \
  eq "$rc:$last" "1:REFUSED the task.cancel for $J was not posted"
ahead=$(g -C "$BUS" rev-list --count "origin/main..HEAD")
check "a failed cancel post: no local commit is left" \
  eq "$(g -C "$BUS" rev-parse HEAD):$ahead" "$head:0"
check "a failed cancel post: nothing staged is left" \
  eq "$(g -C "$BUS" diff --cached --name-only)" ""
n=$(grep -rl "^cancels: $J" "$BUS/tasks" 2>/dev/null | wc -l | tr -d ' ')
check "a failed cancel post: no task.cancel file naming it is left" eq "$n" 0
lost=$(bash "$SKILLS/mesh-check/mesh-stale.sh" "$BUS" --lost \
  --project proj:unit-pod --now "$NOW" 2>&1)
check "a failed cancel post: --lost still names the task" \
  eq "$(printf '%s\n' "$lost" | grep -c "^ORPHANED $J ")" 1

# --- claimed, its node polling: HELD
H=$(post "held")
claim "$H" live1 running
head=$(g -C "$BUS" rev-parse HEAD)
wd "$H" --from op-main --now "$NOW"
check "its node polling: HELD, exit 1" eq "$rc:$out" "1:HELD $H: its node is polling"
check "HELD writes nothing" eq "$(g -C "$BUS" rev-parse HEAD)" "$head"

# --- terminal: ENDED
for st in done failed cancelled; do
  I=$(post "ended $st")
  claim "$I" live1 "$st"
  head=$(g -C "$BUS" rev-parse HEAD)
  wd "$I" --from op-main --now "$NOW"
  check "status $st: ENDED, exit 1" eq "$rc:$out" "1:ENDED $I $st"
  check "ENDED $st writes nothing" eq "$(g -C "$BUS" rev-parse HEAD)" "$head"
done

# --- usage errors
for bad in "" "not-an-id" "20261029T1500-001" "--from"; do
  # shellcheck disable=SC2086
  bash "$MW" $bad --repo "$BUS" >/dev/null 2>&1; rc=$?
  check "usage error [$bad]" eq "$rc" 2
done
bash "$MW" "$B" --repo "$BUS" --now 2026-10-29 >/dev/null 2>&1; rc=$?
check "a malformed --now is a usage error" eq "$rc" 2

unit_done
