#!/usr/bin/env bash
# Unit test of the commit scope of skills/mesh-post/mesh-post.sh (R4): its
# commit holds only the message files it wrote, never a gitlink, while other
# changes and a stale gitlink are pending in the checkout, a rejected push
# included. --pod-role (project-role-placement plan 2.4): the line after
# project: and before git_grant:, only with --project and --type
# task.request, and only one of the seven pod roles.
set -u
. "$(dirname "$0")/lib.sh"
unit_setup
MP="$SKILLS/mesh-post/mesh-post.sh"

mk_product product
mk_bus bus
allow_repo "$BUS"
stale_product
echo "operator edit" >> "$BUS/README.md"
echo "Do the unit thing." > "$T/body.md"

before=$(g -C "$BUS" rev-parse HEAD)
out=$(bash "$MP" --type task.request --title "unit task" --body-file "$T/body.md" \
  --to role:geworker --repo "$BUS" --from op-main 2>&1); rc=$?
check "a post exits 0" eq "$rc" 0
check "one commit" eq "$(g -C "$BUS" rev-list --count "$before..HEAD")" 1
files=$(changed_paths "$BUS" HEAD)
check "the commit holds one message file in the geworker queue" \
  test "$(printf '%s\n' "$files" | grep -c '^tasks/roles/geworker/[0-9T]*-[0-9]*-unit-task\.md$')" = 1
check "the commit holds nothing else" eq "$(printf '%s\n' "$files" | wc -l | tr -d ' ')" 1
check "HEAD:product is still the pin" eq "$(g -C "$BUS" rev-parse HEAD:product)" "$PIN"
check "origin has the post" eq "$(g -C "$BUS_ORIGIN" rev-parse main)" "$(g -C "$BUS" rev-parse HEAD)"
check "the stale gitlink is still staged" \
  eq "$(g -C "$BUS" ls-files -s product | awk '{print $2}')" "$PROD_OLD"
check "the other modified file is still modified and unstaged" \
  eq "$(g -C "$BUS" diff --name-only -- README.md)" "README.md"

# Fan-out: one commit, both files, nothing else.
before=$(g -C "$BUS" rev-parse HEAD)
out=$(bash "$MP" --type query --title ping --body-file "$T/body.md" \
  --to n1 --to n2 --repo "$BUS" --from op-main 2>&1); rc=$?
check "a fan-out post exits 0" eq "$rc" 0
files=$(changed_paths "$BUS" HEAD)
check "the fan-out commit holds the two message files only" \
  eq "$(printf '%s\n' "$files" | sed 's#/[^/]*$##' | tr '\n' ' ')" "tasks/n1 tasks/n2 "

# A rejected push with the stale gitlink as the only local change: the
# rebased post still holds only its file, and origin keeps the pin.
g -C "$BUS" checkout -q -- README.md
OTHER="$T/other"
g clone -q "$BUS_ORIGIN" "$OTHER" 2>/dev/null
echo "other" > "$OTHER/other.txt"
g -C "$OTHER" add other.txt
g -C "$OTHER" commit -q -m "other node"
g -C "$OTHER" push -q origin main 2>/dev/null
check "the other node pushed first" eq "$(g -C "$BUS_ORIGIN" log -1 --format=%s main)" "other node"
out=$(bash "$MP" --type task.request --title "after race" --body-file "$T/body.md" \
  --to role:geworker --repo "$BUS" --from op-main 2>&1); rc=$?
check "a post after a rejected push exits 0" eq "$rc" 0
check "origin has both commits" \
  eq "$(g -C "$BUS_ORIGIN" log --format=%s -2 main | sed 's/ ids .*//' | tr '\n' '|')" \
  "post task.request to role:geworker|other node|"
check "the rebased post holds only its file" \
  test "$(changed_paths "$BUS_ORIGIN" main | grep -c 'after-race\.md$')$(changed_paths "$BUS_ORIGIN" main | wc -l | tr -d ' ')" = 11
check "origin still pins the product at the pin" \
  eq "$(g -C "$BUS_ORIGIN" rev-parse main:product)" "$PIN"
check "the stale gitlink is still staged after the rebase" \
  eq "$(g -C "$BUS" ls-files -s product | awk '{print $2}')" "$PROD_OLD"

# --dry-run stages only its own file and commits nothing.
before=$(g -C "$BUS" rev-parse HEAD)
out=$(bash "$MP" --type task.request --title "dry run" --body-file "$T/body.md" \
  --to role:geworker --repo "$BUS" --from op-main --dry-run 2>&1); rc=$?
check "a dry run exits 0" eq "$rc" 0
check "a dry run commits nothing" eq "$(g -C "$BUS" rev-parse HEAD)" "$before"
check "a dry run stages its file and the stale gitlink only" \
  eq "$(g -C "$BUS" diff --cached --ignore-submodules=none --name-only | sed 's#^tasks/roles/geworker/.*-dry-run\.md$#MSG#' | tr '\n' ' ')" \
  "product MSG "

# --cancels (poll-while-workers-run plan 2.5): a task.cancel names the task it
# cancels as cancels: <id>, the line after timeout_min: (and after project:);
# with another --type, or an id that is not <YYYYMMDD>T<HHMM>-<NNNN>, it exits
# 1 and writes nothing.
written() { printf '%s\n' "$1" | sed -n 's/^  .*  id=[^ ]*  //p'; }
fmblock() { sed -n '2,/^---$/p' "$1" | sed '$d' | tr '\n' '|'; }
msgs() { find "$BUS/tasks" -name '*.md' | wc -l | tr -d ' '; }
TID=20261107T1500-0001
out=$(bash "$MP" --type task.cancel --cancels "$TID" --title "stop it" \
  --body-file "$T/body.md" --to n1 --repo "$BUS" --from op-main 2>&1); rc=$?
check "a task.cancel with --cancels exits 0" eq "$rc" 0
f=$(written "$out")
check "the cancels line follows timeout_min" \
  test "$(fmblock "$f" | sed 's/.*|timeout_min: 120|/X|/')" = "X|cancels: $TID|"
check "the post is on origin" eq "$(g -C "$BUS_ORIGIN" rev-parse main)" "$(g -C "$BUS" rev-parse HEAD)"
out=$(bash "$MP" --cancels "$TID" --project proj:unit-space --type task.cancel \
  --title "stop it too" --body-file "$T/body.md" --to n1 --repo "$BUS" --from op-main 2>&1); rc=$?
check "--cancels before --type, with --project, exits 0" eq "$rc" 0
f=$(written "$out")
check "the cancels line follows project" \
  test "$(fmblock "$f" | sed 's/.*|timeout_min: 120|/X|/')" = "X|project: proj:unit-space|cancels: $TID|"
out=$(bash "$MP" --type task.cancel --title "no target" --body-file "$T/body.md" \
  --to n1 --repo "$BUS" --from op-main 2>&1); rc=$?
check "a task.cancel without --cancels still posts, with no cancels line" \
  test "$rc:$(grep -c '^cancels:' "$(written "$out")")" = "0:0"
before=$(g -C "$BUS" rev-parse HEAD); n0=$(msgs)
for bad in "--type task.request --cancels $TID" "--type query --cancels $TID" \
           "--cancels $TID" \
           "--type task.cancel --cancels 2026-11-07" \
           "--type task.cancel --cancels 20261107T1500-001" \
           "--type task.cancel --cancels 20261107T1500-00011" \
           "--type task.cancel --cancels x20261107T1500-0001" \
           "--type task.cancel --cancels 20261107t1500-0001" \
           "--type task.cancel --cancels ../20261107T1500-0001" \
           "--type task.cancel --cancels"; do
  # shellcheck disable=SC2086
  err=$(bash "$MP" $bad --title "refused" --body-file "$T/body.md" --to n1 \
    --repo "$BUS" --from op-main 2>&1 >/dev/null); rc=$?
  check "refused [$bad]: exit 1 with a reason" test "$rc" = 1 -a -n "$err"
done
for bad in "$TID " " $TID" "$TID
x"; do
  err=$(bash "$MP" --type task.cancel --cancels "$bad" --title "refused" \
    --body-file "$T/body.md" --to n1 --repo "$BUS" --from op-main 2>&1 >/dev/null); rc=$?
  check "refused a cancels value with a space or a newline: exit 1" eq "$rc" 1
done
check "a refused --cancels writes no message" eq "$(msgs)" "$n0"
check "and commits nothing" eq "$(g -C "$BUS" rev-parse HEAD)" "$before"

# --pod-role (project-role-placement plan 2.4, R4): written as pod_role: <value>,
# the line after project: and before git_grant:.
out=$(bash "$MP" --type task.request --title "pod build" --body-file "$T/body.md" \
  --to class:linux-server --project proj:unit-space --pod-role swe.build \
  --git-grant agent-mesh:change/unit-change --repo "$BUS" --from op-main 2>&1); rc=$?
check "a pod task with --pod-role and --git-grant exits 0" eq "$rc" 0
f=$(written "$out")
check "pod_role follows project and comes before git_grant" \
  test "$(fmblock "$f" | sed 's/.*|timeout_min: 120|/X|/')" = \
  "X|project: proj:unit-space|pod_role: swe.build|git_grant: {repo: agent-mesh, branch: change/unit-change}|"
for r in spec plan lead build test review doc; do
  out=$(bash "$MP" --pod-role "swe.$r" --project proj:unit-space --type task.request \
    --title "pod $r" --body-file "$T/body.md" --to class:linux-server \
    --repo "$BUS" --from op-main 2>&1); rc=$?
  check "--pod-role swe.$r, before --type: exit 0 and its line" \
    eq "$rc:$(sed -n 's/^pod_role: //p' "$(written "$out")")" "0:swe.$r"
done
out=$(bash "$MP" --type task.request --title "no pod role" --body-file "$T/body.md" \
  --to class:linux-server --project proj:unit-space --repo "$BUS" --from op-main 2>&1)
check "no --pod-role: no pod_role line" eq "$(grep -c '^pod_role:' "$(written "$out")")" 0
before=$(g -C "$BUS" rev-parse HEAD); n0=$(msgs)
for v in swe.deploy build swe. SWE.build " swe.build" "swe.build " ""; do
  err=$(bash "$MP" --type task.request --project proj:unit-space --pod-role "$v" \
    --title "refused" --body-file "$T/body.md" --to class:linux-server \
    --repo "$BUS" --from op-main 2>&1 >/dev/null); rc=$?
  check "refused --pod-role [$v]: exit 1 with the message" \
    eq "$rc:$err" "1:mesh-post: invalid --pod-role value: $v"
done
err=$(bash "$MP" --type task.request --pod-role swe.build --title "refused" \
  --body-file "$T/body.md" --to class:linux-server --repo "$BUS" --from op-main \
  2>&1 >/dev/null); rc=$?
check "--pod-role without --project: exit 1 with the message" \
  eq "$rc:$err" "1:mesh-post: invalid --pod-role value: swe.build"
err=$(bash "$MP" --type query --project proj:unit-space --pod-role swe.build \
  --title "refused" --body-file "$T/body.md" --to class:linux-server --repo "$BUS" \
  --from op-main 2>&1 >/dev/null); rc=$?
check "--pod-role with --type query: exit 1 with the message" \
  eq "$rc:$err" "1:mesh-post: invalid --pod-role value: swe.build"
err=$(bash "$MP" --type task.request --project proj:unit-space --title "refused" \
  --body-file "$T/body.md" --to class:linux-server --repo "$BUS" --from op-main \
  --pod-role 2>&1 >/dev/null); rc=$?
check "--pod-role with no value: exit 1" eq "$rc" 1
check "a refused --pod-role writes no message" eq "$(msgs)" "$n0"
check "and commits nothing" eq "$(g -C "$BUS" rev-parse HEAD)" "$before"


# id uniqueness across queues: two separate posts in one minute to two
# different queues get two ids, since status/<id>.json is one namespace.
# A post that lands in the next minute would pass vacuously, so retry.
postid() {
  bash "$MP" --type task.request --title "$1" --body-file "$T/body.md" \
    --to "$2" --repo "$BUS" --from op-main 2>&1 |
    sed -n 's/^  .*  id=\([^ ]*\)  .*/\1/p' | head -1
}
for _try in 1 2 3; do
  id1=$(postid "id one" class:hpc-login)
  id2=$(postid "id two" role:review)
  [ "${id1%-*}" = "${id2%-*}" ] && break
done
check "two posts in one minute to two queues share a minute" eq "${id2%-*}" "${id1%-*}"
check "two posts in one minute to two queues get two ids" test "$id1" != "$id2"

unit_done
