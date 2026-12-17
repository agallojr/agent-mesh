#!/usr/bin/env bash
# mesh-pod-task.sh -- step 4b0 of the poller (PROTOCOL 5): does a claimed
# task name a SWE Pod role, and may this node run it as that role? The task
# names the role in its front matter, `pod_role: swe.<role>`; the claiming
# node's own roles play no part. Read-only.
#
# Usage: mesh-pod-task.sh <REPO> <task file>
# Prints one line, the first case that holds, checked in this order:
#   no pod_role:, a git_grant:     BLOCKED GIT GRANT <name> <branch>: no pod_role  4
#   no pod_role:                   NOT POD                                          0
#   a value not one of the seven   FAILED POD ROLE <value>: not a pod role          3
#   no project:                    BLOCKED POD ROLE <value>: a pod task needs a project  4
#   no <REPO>/swe-pod/agents/swe-<r>.md
#                                  BLOCKED POD ROLE <value>: swe-pod/agents/swe-<r>.md not on this node  4
#   a git_grant:, a value not swe.build or swe.doc
#                                  BLOCKED GIT GRANT <name> <branch>: pod_role <value> is not swe.build or swe.doc  4
#   otherwise                      POD <value> <project> swe-pod/agents/swe-<r>.md  0
# The seven are swe.spec, swe.plan, swe.lead, swe.build, swe.test,
# swe.review and swe.doc; <r> is the value less `swe.`. Exit 2 for a usage
# error (an argument missing, no such repo or task file).
# Portable: bash 3.2+, POSIX sed and awk.
set -u

usage() {
  echo "usage: mesh-pod-task.sh <REPO> <task file>" >&2
  exit 2
}
[ $# -eq 2 ] || usage
REPO="$1"; TASK="$2"
[ -d "$REPO" ] || usage
[ -f "$TASK" ] || usage

fmv() {  # fmv <key>: its value in the task's front matter, comment and quotes off
  awk -v k="$1" 'NR == 1 { if ($0 != "---") exit; next }
    $0 == "---" { exit }
    index($0, k ":") == 1 { print substr($0, length(k) + 2); exit }' "$TASK" \
    | sed -e 's/[[:space:]][[:space:]]*#.*$//' -e 's/^[[:space:]]*//' \
          -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"
}
grant_field() {  # grant_field <repo|branch> <git_grant value>
  printf '%s\n' "$2" | sed -n "s/.*[{,][[:space:]]*$1:[[:space:]]*\([^,}[:space:]]*\).*/\1/p"
}

ROLE=$(fmv pod_role)
GRANT=$(fmv git_grant)
PROJECT=$(fmv project)
GNAME=""; GBRANCH=""
if [ -n "$GRANT" ]; then
  GNAME=$(grant_field repo "$GRANT")
  GBRANCH=$(grant_field branch "$GRANT")
fi

if [ -z "$ROLE" ]; then
  if [ -n "$GRANT" ]; then
    echo "BLOCKED GIT GRANT $GNAME $GBRANCH: no pod_role"
    exit 4
  fi
  echo "NOT POD"
  exit 0
fi
case "$ROLE" in
  swe.spec|swe.plan|swe.lead|swe.build|swe.test|swe.review|swe.doc) ;;
  *) echo "FAILED POD ROLE $ROLE: not a pod role"; exit 3 ;;
esac
R=${ROLE#swe.}
if [ -z "$PROJECT" ]; then
  echo "BLOCKED POD ROLE $ROLE: a pod task needs a project"
  exit 4
fi
FILE="swe-pod/agents/swe-$R.md"
if [ ! -f "$REPO/$FILE" ]; then
  echo "BLOCKED POD ROLE $ROLE: $FILE not on this node"
  exit 4
fi
if [ -n "$GRANT" ]; then
  case "$ROLE" in
    swe.build|swe.doc) ;;
    *) echo "BLOCKED GIT GRANT $GNAME $GBRANCH: pod_role $ROLE is not swe.build or swe.doc"
       exit 4 ;;
  esac
fi
echo "POD $ROLE $PROJECT $FILE"
exit 0
