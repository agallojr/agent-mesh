#!/usr/bin/env bash
# mesh-withdraw.sh -- the sender takes back a task it posted (PROTOCOL 3.1,
# 6), so that one copy at most ever runs when it is resent. A task no node
# has claimed is withdrawn by being the first to write its status, straight
# to cancelled; the sender is then that status's sole writer. A task held by
# a node that has stopped polling gets a task.cancel in that node's inbox.
#
# Usage: mesh-withdraw.sh <task id> [--from <id>] [--repo <path>]
#                         [--now <YYYY-MM-DDTHH:MM:SSZ>] [--dry-run]
#   Identity and repo are resolved as mesh-post.sh resolves them: --from
#   wins, else AGENT_ID from ~/.agent-identity.env, else op-main; --repo
#   wins, else REPO_PATH from that file. --now (default the current UTC
#   time) stamps the status and is the time the owner's age is taken at.
#   --dry-run decides the case and prints its line, but writes, commits and
#   posts nothing.
#
# It pulls first, then takes the first case that holds, printing one line:
#   no task file under tasks/            UNKNOWN <id>                       2
#   the task's from: is not the sender   NOT YOURS <id>                     1
#   no status: writes status/<id>.json (agent_id the sender, state
#     cancelled, accepted and updated now, progress "withdrawn by its
#     sender"), commits that file alone through mesh-commit.sh and pushes
#                                        WITHDRAWN <id>                     0
#     that push lost, another node's status is now on origin: the local
#     commit and file are taken back
#                                        TAKEN <id>                         1
#     that push failed with no other status on origin: taken back the same
#     way, so nothing is left to push later (if origin has the sender's own
#     status after all, it is pulled in and the line is WITHDRAWN)
#                                        PUSH FAILED <id>                   3
#     mesh-commit.sh refused: the file is removed
#                                        REFUSED <reason>                   1
#   status accepted, running or blocked, its node not polling (mesh-stale.sh
#     names it, or it has no agents/ record): posts a task.cancel with
#     --cancels <id> to that node's inbox through mesh-post.sh
#                                        CANCEL SENT <id>                   0
#     that post failed: mesh-post.sh's local commit and cancel file are
#     taken back, so nothing is left to push later and mesh-stale.sh --lost
#     still names the task (if origin has the cancel after all, it is pulled
#     in and the line is CANCEL SENT)
#                                        REFUSED the task.cancel for <id>
#                                        was not posted                     1
#   status not terminal, its node polling
#                                        HELD <id>: its node is polling     1
#   status terminal (done, failed, cancelled)
#                                        ENDED <id> <state>                 1
# Exit 2 for a usage error. Git as mesh-post.sh: only the named file, by
# pathspec, through mesh-commit.sh; never a stage-all or a submodule pin.
# Portable: bash 3.2+, BSD and GNU userland, date -u.
set -uo pipefail

usage() {
  echo "usage: mesh-withdraw.sh <task id> [--from <id>] [--repo <path>] [--now <UTC>] [--dry-run]" >&2
  exit 2
}

HERE=$(cd "$(dirname "$0")" && pwd)
MC="$HERE/../mesh-on/mesh-commit.sh"
MS="$HERE/../mesh-check/mesh-stale.sh"
MP="$HERE/mesh-post.sh"

[ $# -ge 1 ] || usage
ID="$1"; shift
FROM=""; REPO=""; NOW=""; DRYRUN=0
while [ $# -gt 0 ]; do
  case "$1" in
    --from) [ $# -ge 2 ] || usage; FROM="$2"; shift 2 ;;
    --repo) [ $# -ge 2 ] || usage; REPO="$2"; shift 2 ;;
    --now) [ $# -ge 2 ] || usage; NOW="$2"; shift 2 ;;
    --dry-run) DRYRUN=1; shift ;;
    *) usage ;;
  esac
done
D='[0123456789]'
# shellcheck disable=SC2254
case "$ID" in
  $D$D$D$D$D$D$D${D}T$D$D$D$D-$D$D$D$D) ;;
  *) usage ;;
esac
[ -n "$NOW" ] || NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
# shellcheck disable=SC2254
case "$NOW" in
  $D$D$D$D-$D$D-$D${D}T$D$D:$D$D:$D${D}Z) ;;
  *) usage ;;
esac

IDENT="$HOME/.agent-identity.env"
if [ -z "$FROM" ]; then
  [ -f "$IDENT" ] && FROM=$(sed -n 's/^AGENT_ID=//p' "$IDENT" | head -1)
  [ -n "$FROM" ] || FROM="op-main"
fi
if [ -z "$REPO" ]; then
  [ -f "$IDENT" ] && REPO=$(sed -n 's/^REPO_PATH=//p' "$IDENT" | head -1)
  [ -n "$REPO" ] || usage
fi
[ -d "$REPO/.git" ] || [ -f "$REPO/.git" ] || usage
REPO=$(cd "$REPO" && pwd)

# mesh-commit.sh's functions (sourcing runs nothing): the gitlink lift.
# shellcheck source=../mesh-on/mesh-commit.sh
. "$MC"

fmv() {  # fmv <key> <file>: its value in the front matter, comment and quotes off
  awk -v k="$1" 'NR == 1 { if ($0 != "---") exit; next }
    $0 == "---" { exit }
    index($0, k ":") == 1 { print substr($0, length(k) + 2); exit }' "$2" \
    | sed -e 's/[[:space:]][[:space:]]*#.*$//' -e 's/^[[:space:]]*//' \
          -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"
}
jv() {  # jv <key> <file>: a JSON string value, the file read as one line
  tr '\n' ' ' < "$2" \
    | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" | head -1
}

# Pull first (ungated), a staged gitlink lifted out around it, so the case
# is read from the current ledger.
mc_lift_gitlinks
git -C "$REPO" pull --rebase --quiet >/dev/null 2>&1 || \
  git -C "$REPO" rebase --abort >/dev/null 2>&1 || true
mc_restore_gitlinks

TASK=$(find "$REPO/tasks" -type f -name "$ID-*.md" 2>/dev/null | LC_ALL=C sort | head -1)
if [ -z "$TASK" ]; then echo "UNKNOWN $ID"; exit 2; fi
if [ "$(fmv from "$TASK")" != "$FROM" ]; then echo "NOT YOURS $ID"; exit 1; fi

REL="status/$ID.json"
SF="$REPO/$REL"
if [ -f "$SF" ]; then
  st=$(jv state "$SF")
  case "$st" in
    done|failed|cancelled) echo "ENDED $ID $st"; exit 1 ;;
  esac
  owner=$(jv agent_id "$SF")
  # Its node polls when it has an agents/ record that mesh-stale.sh's age
  # rule does not name; a node with no record is not polling.
  polling=0
  for y in "$REPO"/agents/*.yaml; do
    [ -f "$y" ] || continue
    a=$(sed -n 's/^agent_id:[[:space:]]*//p' "$y" | head -1 \
      | sed -e 's/[[:space:]][[:space:]]*#.*$//' -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/')
    [ -n "$a" ] || a=$(basename "$y" .yaml)
    [ "$a" = "$owner" ] && polling=1
  done
  if [ "$polling" = 1 ] && bash "$MS" "$REPO" --now "$NOW" 2>/dev/null | \
       awk -v a="$owner" '($1 " " $2 == "NOT POLLING" || $1 " " $2 " " $3 == "NO LAST POLL") &&
         ($3 == a || $4 == a || $4 == a ";") { f = 1 } END { exit !f }'; then
    polling=0
  fi
  case "$st" in
    accepted|running|blocked) ;;
    *) polling=1 ;;  # a state the protocol does not name is left to its node
  esac
  if [ "$polling" = 1 ]; then echo "HELD $ID: its node is polling"; exit 1; fi
  if [ "$DRYRUN" = 1 ]; then echo "CANCEL SENT $ID"; exit 0; fi
  body=$(mktemp "${TMPDIR:-/tmp}/mesh-withdraw.XXXXXX")
  printf 'Withdrawn by its sender: %s is cancelled, as its node has stopped polling.\n' \
    "$ID" > "$body"
  before=$(git -C "$REPO" rev-parse -q --verify HEAD 2>/dev/null || true)
  if pout=$(bash "$MP" --type task.cancel --cancels "$ID" --title "withdraw $ID" \
       --body-file "$body" --to "$owner" --from "$FROM" --repo "$REPO"); then
    rm -f "$body"
    echo "CANCEL SENT $ID"; exit 0
  fi
  rm -f "$body"
  # The post failed: take mesh-post.sh's local commit and file back, as the
  # status path below does, so a cancel that never reached origin is not
  # pushed later unseen and mesh-stale.sh --lost still names the task.
  cid=$(printf '%s\n' "$pout" | sed -n 's/^  .*  id=\([^ ]*\)  .*/\1/p' | head -1)
  cf=$(printf '%s\n' "$pout" | sed -n 's/^  .*  id=[^ ]*  //p' | head -1)
  crel=${cf#"$REPO"/}
  if [ -n "$cid" ] && [ -n "$crel" ] && [ "$crel" != "$cf" ]; then
    if [ "$(git -C "$REPO" log -1 --format=%s 2>/dev/null)" = \
         "post task.cancel to $owner ids $cid" ] && \
       [ "$(git -C "$REPO" rev-parse HEAD)" != "$before" ]; then
      git -C "$REPO" reset -q --soft HEAD~1
    fi
    git -C "$REPO" reset -q -- "$crel" 2>/dev/null
    rm -f "$cf"
    git -C "$REPO" fetch -q origin 2>/dev/null
    if git -C "$REPO" cat-file -e "@{u}:$crel" 2>/dev/null; then
      # the push reached origin after all: bring it in
      mc_lift_gitlinks
      git -C "$REPO" pull --rebase --quiet >/dev/null 2>&1 || \
        git -C "$REPO" rebase --abort >/dev/null 2>&1 || true
      mc_restore_gitlinks
      echo "CANCEL SENT $ID"; exit 0
    fi
  fi
  echo "REFUSED the task.cancel for $ID was not posted"; exit 1
fi

if [ "$DRYRUN" = 1 ]; then echo "WITHDRAWN $ID"; exit 0; fi
cat > "$SF" <<EOF
{
  "schema_version": 1,
  "task_id": "$ID",
  "agent_id": "$FROM",
  "state": "cancelled",
  "accepted": "$NOW",
  "updated": "$NOW",
  "progress": "withdrawn by its sender",
  "error": null
}
EOF
before=$(git -C "$REPO" rev-parse -q --verify HEAD 2>/dev/null || true)
out=$(bash "$MC" "$REPO" "status $ID -> cancelled, withdrawn by its sender" "$REL")
rc=$?
case "$rc" in
  0) echo "WITHDRAWN $ID"; exit 0 ;;
  3) ;;
  *) rm -f "$SF"
     printf '%s\n' "$out" | grep '^REFUSED' | head -1 | grep . || echo "REFUSED $ID"
     exit 1 ;;
esac

# The push failed: take the local commit and file back, so nothing is left
# to push later, then see whose status origin holds.
if [ "$(git -C "$REPO" log -1 --format=%s 2>/dev/null)" = \
     "status $ID -> cancelled, withdrawn by its sender" ] && \
   [ "$(git -C "$REPO" rev-parse HEAD)" != "$before" ]; then
  git -C "$REPO" reset -q --soft HEAD~1
  git -C "$REPO" reset -q -- "$REL" 2>/dev/null
fi
rm -f "$SF"
git -C "$REPO" fetch -q origin 2>/dev/null
up=$(git -C "$REPO" show "@{u}:$REL" 2>/dev/null | tr '\n' ' ' \
  | sed -n 's/.*"agent_id"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
if [ -n "$up" ] && [ "$up" != "$FROM" ]; then
  echo "TAKEN $ID"; exit 1
fi
if [ -n "$up" ]; then  # the push reached origin after all: bring it in
  mc_lift_gitlinks
  git -C "$REPO" pull --rebase --quiet >/dev/null 2>&1 || \
    git -C "$REPO" rebase --abort >/dev/null 2>&1 || true
  mc_restore_gitlinks
  echo "WITHDRAWN $ID"; exit 0
fi
echo "PUSH FAILED $ID"; exit 3
