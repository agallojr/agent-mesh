#!/usr/bin/env bash
# Unit test of skills/mesh-on/mesh-pod-task.sh (project-role-placement plan
# 2.4, R4 and R5): one case per row of its table, in the table's order of
# checks, each with its line and exit; the role file is looked up under
# <REPO>/swe-pod/agents/; it is read-only; and a usage error exits 2.
set -u
. "$(dirname "$0")/lib.sh"
unit_setup
PT="$SKILLS/mesh-on/mesh-pod-task.sh"

R="$T/bus"
mkdir -p "$R/swe-pod/agents" "$R/tasks/classes/linux-server"
for r in spec plan lead build test review doc; do
  echo "# swe-$r" > "$R/swe-pod/agents/swe-$r.md"
done
task() {  # task <name> <front-matter lines...>: write a task, print its path
  local f="$R/tasks/classes/linux-server/$1.md"; shift
  {
    echo "---"
    echo "schema_version: 1"
    echo "id: 20261216T2300-0001"
    echo "from: op-main"
    echo "to: class:linux-server"
    echo "type: task.request"
    for l in "$@"; do echo "$l"; done
    echo "---"
    echo ""
    echo "body"
  } > "$f"
  printf '%s\n' "$f"
}
run() { out=$(bash "$PT" "$R" "$1" 2>&1); rc=$?; }
G='git_grant: {repo: agent-mesh, branch: change/project-role-placement}'
P='project: proj:swe-pod'

snap() { (cd "$R" && find . -type f -exec cksum {} \; | LC_ALL=C sort); }
before=$(snap)

run "$(task grant-no-role "$P" "$G")"
check "a git_grant and no pod_role: blocked" \
  eq "$rc:$out" "4:BLOCKED GIT GRANT agent-mesh change/project-role-placement: no pod_role"

run "$(task plain "timeout_min: 120")"
check "no pod_role: NOT POD" eq "$rc:$out" "0:NOT POD"
run "$(task plain-project "$P")"
check "a project and no pod_role: NOT POD" eq "$rc:$out" "0:NOT POD"

run "$(task deploy "$P" "pod_role: swe.deploy")"
check "swe.deploy is not a pod role (R4.S2)" \
  eq "$rc:$out" "3:FAILED POD ROLE swe.deploy: not a pod role"
run "$(task bare-build "$P" "pod_role: build")"
check "build without swe. is not a pod role" \
  eq "$rc:$out" "3:FAILED POD ROLE build: not a pod role"
run "$(task deploy-no-project "pod_role: swe.deploy")"
check "the role is checked before the project" \
  eq "$rc:$out" "3:FAILED POD ROLE swe.deploy: not a pod role"

run "$(task no-project "pod_role: swe.build")"
check "a pod task with no project: blocked (R4.S3)" \
  eq "$rc:$out" "4:BLOCKED POD ROLE swe.build: a pod task needs a project"
run "$(task no-project-grant "pod_role: swe.test" "$G")"
check "the project is checked before the grant's role" \
  eq "$rc:$out" "4:BLOCKED POD ROLE swe.test: a pod task needs a project"

mv "$R/swe-pod/agents/swe-review.md" "$T/swe-review.md"
run "$(task no-file "$P" "pod_role: swe.review")"
check "a role file not on this node: blocked" \
  eq "$rc:$out" "4:BLOCKED POD ROLE swe.review: swe-pod/agents/swe-review.md not on this node"
mv "$T/swe-review.md" "$R/swe-pod/agents/swe-review.md"

run "$(task test-grant "$P" "pod_role: swe.test" "$G")"
check "a grant on a test task: blocked, starting GIT GRANT (R5.S2)" \
  eq "$rc:$out" "4:BLOCKED GIT GRANT agent-mesh change/project-role-placement: pod_role swe.test is not swe.build or swe.doc"

run "$(task build-grant "$P" "pod_role: swe.build" "$G")"
check "a granted build: POD (R5.S1)" \
  eq "$rc:$out" "0:POD swe.build proj:swe-pod swe-pod/agents/swe-build.md"
run "$(task doc-grant "$P" "pod_role: swe.doc" "$G")"
check "a granted doc: POD" eq "$rc:$out" "0:POD swe.doc proj:swe-pod swe-pod/agents/swe-doc.md"
for r in spec plan lead build test review doc; do
  run "$(task "role-$r" "$P" "pod_role: swe.$r")"
  check "swe.$r with no grant: POD" \
    eq "$rc:$out" "0:POD swe.$r proj:swe-pod swe-pod/agents/swe-$r.md"
done
run "$(task spaced "project:   proj:swe-pod   " "pod_role:   swe.build  ")"
check "spaces around values are dropped" \
  eq "$rc:$out" "0:POD swe.build proj:swe-pod swe-pod/agents/swe-build.md"

# Only the front matter counts: a pod_role line in the body is not one.
f="$R/tasks/classes/linux-server/body-only.md"
printf -- '---\nid: 20261216T2300-0002\ntype: task.request\n%s\n---\n\npod_role: swe.build\n' \
  "$P" > "$f"
run "$f"
check "a pod_role line in the body is not read" eq "$rc:$out" "0:NOT POD"

rm -rf "$R/tasks/classes/linux-server/"*.md
check "read-only" eq "$(snap | grep -v '/tasks/')" "$(printf '%s\n' "$before" | grep -v '/tasks/')"

bash "$PT" "$R" >/dev/null 2>&1; rc=$?
check "one argument is a usage error" eq "$rc" 2
bash "$PT" "$R" "$T/no-such-task.md" >/dev/null 2>&1; rc=$?
check "a missing task file is a usage error" eq "$rc" 2
printf -- '---\nid: x\n---\n' > "$T/task.md"
bash "$PT" "$T/no-such-bus" "$T/task.md" >/dev/null 2>&1; rc=$?
check "a missing repo is a usage error" eq "$rc" 2

unit_done
