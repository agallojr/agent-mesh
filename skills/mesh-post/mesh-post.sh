#!/usr/bin/env bash
# mesh-post.sh — turnkey SEND for the agent mesh. Writes one correctly-formed
# message file per target into the coordination repo and pushes it. Owns every
# mechanical part so the caller only supplies intent + body: resolves identity,
# pulls, assigns a GLOBALLY-UNIQUE id per message, emits schema-correct
# frontmatter, places the file in the right queue, then scope-commits (only the
# files it wrote, by pathspec, never a stage-all) and pushes with pull-rebase
# retry. It never records a submodule pin: it uses mesh-commit.sh's checks
# (skills/mesh-on/, sourced) to lift a staged gitlink out of the index around
# the rebase, to check that its commit holds only its files, and to refuse to
# push while a commit not yet on origin changes a gitlink.
#
# Usage:
#   mesh-post.sh --type <type> --title <slug> --body-file <path> \
#                --to <target> [--to <target> ...] \
#                [--priority low|normal|high] [--timeout-min N] \
#                [--credentials K1,K2] [--depends-on id1,id2] \
#                [--project proj:<name>] [--cancels <task id>] \
#                [--pod-role swe.<role>] [--git-grant <repo>:change/<id>] \
#                [--from <id>] [--repo <path>] [--dry-run]
#
#   <target>  role:<role>   -> tasks/roles/<role>/     (any holder claims it)
#             class:<class> -> tasks/classes/<class>/  (one node of that
#                              environment class claims it; <class> matches
#                              ^[a-z0-9][a-z0-9-]*$, else exit 1, nothing
#                              written)
#             <node name>   -> tasks/<agent_id>/       (the node's direct inbox,
#                              whatever roles it holds: the agent_name of
#                              exactly one agents/*.yaml, resolved after the
#                              pull to that file's agent_id)
#             <agent_id>    -> tasks/<agent_id>/       (a registered node, an
#                              existing inbox, the agent_id of a status file,
#                              or an operator's op-* id)
#             A bare target that is none of these, or a name two nodes
#             register, exits 1 listing the registered names; nothing written.
#   --type    task.request | task.cancel | query | reply | library.submit | ...
#   --project optional project memory space, proj:<name> matching
#             ^proj:[a-z0-9][a-z0-9-]*$; written as the line after timeout_min:
#             and the claiming node loads that space for the executor
#             (PROTOCOL section 5, spec/memory-spaces.md). Checked in the
#             argument loop; an invalid value exits 1 and writes nothing.
#   --cancels the task a task.cancel cancels, an id matching
#             ^[0-9]{8}T[0-9]{4}-[0-9]{4}$; written as cancels: <task id>, the
#             line after timeout_min: (and after project: when given), and
#             read by the claiming node (PROTOCOL section 5). Allowed only
#             with --type task.cancel; otherwise, or with an invalid value, it
#             exits 1 and writes nothing.
#   --pod-role the SWE Pod role a pod task runs as, one of swe.spec,
#             swe.plan, swe.lead, swe.build, swe.test, swe.review, swe.doc;
#             written as pod_role: <value>, the line after project: and before
#             git_grant:. The claiming node runs the task as that role,
#             whatever its own roles (PROTOCOL section 5). Needs --project
#             and --type task.request; otherwise, or with another value, it
#             exits 1 with "invalid --pod-role value" and writes nothing.
#   --git-grant a SWE Pod build or doc task's grant, <repo>:change/<id> with
#             <repo> a code repo of the project's pod.yaml; written as
#             git_grant: {repo: <repo>, branch: change/<id>} after project:,
#             and the claiming node lets the executor push only that branch
#             (PROTOCOL section 5). Needs --project and --type task.request;
#             otherwise, or with an invalid value, it exits 1.
#   --dry-run write files + stage, but do NOT commit or push (prints what it did)
#
# Identity: --from wins; else AGENT_ID from ~/.agent-identity.env; else op-main.
# Repo:     --repo wins; else REPO_PATH from ~/.agent-identity.env; else error.
#
# id uniqueness: id is <UTC-YYYYMMDDTHHMM>-<seq>. status files are keyed by id
# in ONE global namespace (status/<id>.json), so two messages must never share
# an id — even across different queues. This allocates each message the smallest
# <seq> not already used this minute by any queue under tasks/, by status/, or earlier
# in this same run. Posting one task to N roles therefore yields N distinct ids.
#
# Git gate: gated ops use the literal `-C <repo>` form and plain-text commit
# messages (no ; & | $() backticks), and stage and commit only the exact new
# files (git add -- <files>; git commit -- <files>).
#
# Portable: bash 3.2 (macOS default) and bash 4/5; BSD and GNU userland. UTC via
# `date -u`. No associative arrays, no `timeout`, no GNU-only flags.
set -uo pipefail

die() { echo "mesh-post: $*" >&2; exit 1; }

# True if $1 matches ^proj:[a-z0-9][a-z0-9-]*$. Explicit character lists, not
# ranges, so the match does not depend on the locale's collation order.
valid_project() {
  case "$1" in
    proj:[abcdefghijklmnopqrstuvwxyz0123456789]*) ;;
    *) return 1 ;;
  esac
  case "${1#proj:}" in
    *[!abcdefghijklmnopqrstuvwxyz0123456789-]*) return 1 ;;
  esac
  return 0
}

# True if $1 matches ^[a-z0-9][a-z0-9-]*$, an environment class. Explicit
# character lists, as above.
valid_class() {
  case "$1" in
    [abcdefghijklmnopqrstuvwxyz0123456789]*) ;;
    *) return 1 ;;
  esac
  case "$1" in
    *[!abcdefghijklmnopqrstuvwxyz0123456789-]*) return 1 ;;
  esac
  return 0
}

# True if $1 is one of the seven SWE Pod roles.
valid_pod_role() {
  case "$1" in
    swe.spec|swe.plan|swe.lead|swe.build|swe.test|swe.review|swe.doc) return 0 ;;
  esac
  return 1
}

# True if $1 is <repo>:change/<id>, <repo> of [A-Za-z0-9._-] and <id>
# matching ^[a-z0-9][a-z0-9-]*$. Explicit character lists, as above.
valid_grant() {
  local repo="${1%%:*}" branch="${1#*:}" id
  [ -n "$repo" ] && [ "$repo" != "$1" ] || return 1
  case "$repo" in
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._-]*)
      return 1 ;;
  esac
  case "$branch" in change/*) ;; *) return 1 ;; esac
  id="${branch#change/}"
  case "$id" in
    [abcdefghijklmnopqrstuvwxyz0123456789]*) ;;
    *) return 1 ;;
  esac
  case "$id" in
    *[!abcdefghijklmnopqrstuvwxyz0123456789-]*) return 1 ;;
  esac
  return 0
}

# True if $1 matches ^[0-9]{8}T[0-9]{4}-[0-9]{4}$, a message id. Explicit
# digit lists, as above.
valid_task_id() {
  local d='[0123456789]'
  # shellcheck disable=SC2254
  case "$1" in
    $d$d$d$d$d$d$d${d}T$d$d$d$d-$d$d$d$d) return 0 ;;
  esac
  return 1
}

TYPE=""; TITLE=""; BODY_FILE=""; PRIORITY="normal"; TIMEOUT_MIN="120"
CREDS=""; DEPENDS=""; FROM=""; REPO=""; DRYRUN=0; PROJECT=""; CANCELS=""
GRANT=""; POD_ROLE=""; POD_ROLE_SET=0
TARGETS=""   # newline-separated

while [ $# -gt 0 ]; do
  case "$1" in
    --to)          case "${2-}" in
                     class:*) valid_class "${2#class:}" || \
                                die "invalid class target: ${2-}" ;;
                   esac
                   TARGETS="$TARGETS${TARGETS:+$'\n'}$2"; shift 2 ;;
    --type)        TYPE="$2"; shift 2 ;;
    --title)       TITLE="$2"; shift 2 ;;
    --body-file)   BODY_FILE="$2"; shift 2 ;;
    --priority)    PRIORITY="$2"; shift 2 ;;
    --timeout-min) TIMEOUT_MIN="$2"; shift 2 ;;
    --credentials) CREDS="$2"; shift 2 ;;
    --depends-on)  DEPENDS="$2"; shift 2 ;;
    --project)     valid_project "${2-}" || die "invalid --project value: ${2-}"
                   PROJECT="$2"; shift 2 ;;
    --cancels)     valid_task_id "${2-}" || die "invalid --cancels value: ${2-}"
                   CANCELS="$2"; shift 2 ;;
    --pod-role)    valid_pod_role "${2-}" || die "invalid --pod-role value: ${2-}"
                   POD_ROLE="$2"; POD_ROLE_SET=1; shift 2 ;;
    --git-grant)   valid_grant "${2-}" || die "invalid --git-grant value: ${2-}"
                   GRANT="$2"; shift 2 ;;
    --from)        FROM="$2"; shift 2 ;;
    --repo)        REPO="$2"; shift 2 ;;
    --dry-run)     DRYRUN=1; shift ;;
    *)             die "unknown arg: $1" ;;
  esac
done

[ -n "$TYPE" ]      || die "--type required"
[ -n "$TITLE" ]     || die "--title required (kebab-case slug)"
[ -n "$BODY_FILE" ] || die "--body-file required"
[ -f "$BODY_FILE" ] || die "body file not found: $BODY_FILE"
[ -n "$TARGETS" ]   || die "at least one --to required"
[ -z "$CANCELS" ] || [ "$TYPE" = task.cancel ] || \
  die "--cancels is allowed only with --type task.cancel"
[ "$POD_ROLE_SET" = 0 ] || { [ "$TYPE" = task.request ] && [ -n "$PROJECT" ]; } || \
  die "invalid --pod-role value: $POD_ROLE"
[ -z "$GRANT" ] || { [ "$TYPE" = task.request ] && [ -n "$PROJECT" ]; } || \
  die "--git-grant needs --type task.request and --project"

# --- identity + repo ---
IDENT="$HOME/.agent-identity.env"
if [ -z "$FROM" ]; then
  if [ -f "$IDENT" ]; then
    FROM=$(sed -n 's/^AGENT_ID=//p' "$IDENT" | head -1)
  fi
  [ -n "$FROM" ] || FROM="op-main"
fi
if [ -z "$REPO" ]; then
  if [ -f "$IDENT" ]; then
    REPO=$(sed -n 's/^REPO_PATH=//p' "$IDENT" | head -1)
  fi
  [ -n "$REPO" ] || die "--repo required (no REPO_PATH in $IDENT)"
fi
[ -d "$REPO/.git" ] || [ -f "$REPO/.git" ] || die "not a git repo: $REPO"

# mesh-commit.sh's functions (sourcing runs nothing): gitlink lift and checks.
MP_DIR=$(cd "$(dirname "$0")" && pwd)
MP_MC="$MP_DIR/../mesh-on/mesh-commit.sh"
[ -f "$MP_MC" ] || die "mesh-commit.sh not found at $MP_MC"
. "$MP_MC"

# normalize slug: lowercase, non-alnum -> '-', collapse, trim
slugify() {
  echo "$1" | tr '[:upper:]' '[:lower:]' \
    | sed -e 's/[^a-z0-9]\{1,\}/-/g' -e 's/^-//' -e 's/-$//'
}
SLUG=$(slugify "$TITLE")
[ -n "$SLUG" ] || die "--title produced an empty slug"

# --- pull first (ungated) so seq/id scan sees the latest queues; a staged
# gitlink is lifted out around it so a rebase cannot record it ---
mc_lift_gitlinks
git -C "$REPO" pull --rebase --quiet 2>/dev/null || \
  echo "mesh-post: warning: pull --rebase failed; continuing on local view" >&2
mc_restore_gitlinks

# --- resolve each bare target to an agent id, from the pulled agents/ ---
# A value of a registration's `<key>:` line, unquoted, comment dropped.
reg_field() {
  sed -n "s/^$2:[[:space:]]*//p" "$1" | head -1 | sed -e 's/[[:space:]]#.*$//' \
    -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/"
}
# Sets NODE_ID for bare target $1, or exits 1 naming the registered nodes.
# Not called via $(...), so its die ends the script.
resolve_node() {
  local t="$1" f id name names="" n=0 ids=""
  case "$t" in
    ""|.|..|*/*|*[[:space:]]*) die "invalid node target: $t" ;;
  esac
  for f in "$REPO"/agents/*.yaml; do
    [ -f "$f" ] || continue
    id=$(reg_field "$f" agent_id); name=$(reg_field "$f" agent_name)
    [ -n "$name" ] && names="$names${names:+, }$name"
    if [ -n "$name" ] && [ "$name" = "$t" ]; then
      n=$((n+1)); ids="$ids${ids:+, }$id"; NODE_ID="$id"
    fi
  done
  [ "$n" -eq 1 ] && return 0
  [ "$n" -gt 1 ] && \
    die "ambiguous node name $t (agent ids $ids); registered names: $names"
  NODE_ID="$t"
  case "$t" in op-*) return 0 ;; esac
  # an id a node registered, an existing inbox, or the owner of a status
  # (a node that claimed a task, gone since: mesh-withdraw.sh's cancel)
  { [ -f "$REPO/agents/$t.yaml" ] || [ -d "$REPO/tasks/$t" ] ||
    grep -qlF "\"agent_id\": \"$t\"" "$REPO"/status/*.json 2>/dev/null; } &&
    return 0
  die "unknown node $t; registered names: ${names:-none}"
}
RESOLVED=""
while IFS= read -r t; do
  [ -n "$t" ] || continue
  case "$t" in
    role:*|class:*) ;;
    *) resolve_node "$t"
       [ "$NODE_ID" = "$t" ] || echo "mesh-post: node $t is agent $NODE_ID"
       t="$NODE_ID" ;;
  esac
  RESOLVED="$RESOLVED${RESOLVED:+$'\n'}$t"
done <<EOF
$TARGETS
EOF
TARGETS="$RESOLVED"

STAMP=$(date -u +%Y%m%dT%H%M)
CREATED=$(date -u +%Y-%m-%dT%H:%M:%SZ)

# seqs already taken for this STAMP, anywhere: every target queue, status/, and
# ids allocated earlier in this run. Space-wrapped string used as a set.
USED=" "
scan_dir_for_stamp() {  # collect existing <STAMP>-NNNN seqs under a dir
  local d="$1" f base seq
  [ -d "$d" ] || return 0
  for f in "$d/$STAMP"-*; do
    [ -e "$f" ] || continue
    base=$(basename "$f")
    seq=$(echo "$base" | sed -n "s/^$STAMP-\([0-9][0-9]*\).*/\1/p")
    [ -n "$seq" ] && USED="$USED$seq "
  done
}

target_dir() {  # target -> queue dir (absolute)
  case "$1" in
    role:*)  echo "$REPO/tasks/roles/${1#role:}" ;;
    class:*) echo "$REPO/tasks/classes/${1#class:}" ;;
    *)       echo "$REPO/tasks/$1" ;;
  esac
}

# pre-scan status/ (global id namespace) and every queue under tasks/ (direct
# inboxes, role queues and class queues), so two posts in one minute to two
# different queues never share an id; then the target queues, which may be new
scan_dir_for_stamp "$REPO/status"
for q in "$REPO"/tasks/* "$REPO"/tasks/roles/* "$REPO"/tasks/classes/*; do
  case "$q" in "$REPO/tasks/roles"|"$REPO/tasks/classes") continue ;; esac
  [ -d "$q" ] && scan_dir_for_stamp "$q"
done
while IFS= read -r t; do
  [ -n "$t" ] || continue
  scan_dir_for_stamp "$(target_dir "$t")"
done <<EOF
$TARGETS
EOF

# Sets global SEQ to the smallest 4-digit seq not in USED, and marks it used.
# NOT called via $(...) — command substitution would run in a subshell and lose
# the USED update, which is exactly how every message would collide on 0001.
next_seq() {
  local n=1 s
  while :; do
    s=$(printf '%04d' "$n")
    case "$USED" in *" $s "*) n=$((n+1)); continue ;; esac
    USED="$USED$s "
    SEQ="$s"
    return 0
  done
}

# yaml list literal from CSV: "a,b" -> [a, b]; empty -> []
yaml_list() {
  local csv="$1"
  [ -n "$csv" ] || { echo "[]"; return; }
  echo "[$(echo "$csv" | sed 's/,/, /g')]"
}
CRED_YAML=$(yaml_list "$CREDS")
DEP_YAML=$(yaml_list "$DEPENDS")

WRITTEN=""      # newline: "<target>\t<id>\t<path>"
NAMED=""        # newline: each written file, relative to REPO

while IFS= read -r TARGET; do
  [ -n "$TARGET" ] || continue
  DIR=$(target_dir "$TARGET")
  mkdir -p "$DIR"
  case "$TARGET" in
    role:*) TO="role:${TARGET#role:}" ;;
    *)      TO="$TARGET" ;;
  esac
  next_seq
  ID="$STAMP-$SEQ"
  FILE="$DIR/$ID-$SLUG.md"
  [ -e "$FILE" ] && die "target file already exists (unexpected): $FILE"

  {
    echo "---"
    echo "schema_version: 1"
    echo "id: $ID"
    echo "from: $FROM"
    echo "to: $TO"
    echo "type: $TYPE"
    echo "created: $CREATED"
    echo "priority: $PRIORITY"
    echo "credentials: $CRED_YAML"
    echo "depends_on: $DEP_YAML"
    echo "timeout_min: $TIMEOUT_MIN"
    if [ -n "$PROJECT" ]; then
      echo "project: $PROJECT"
    fi
    if [ -n "$POD_ROLE" ]; then
      echo "pod_role: $POD_ROLE"
    fi
    if [ -n "$GRANT" ]; then
      echo "git_grant: {repo: ${GRANT%%:*}, branch: ${GRANT#*:}}"
    fi
    if [ -n "$CANCELS" ]; then
      echo "cancels: $CANCELS"
    fi
    echo "---"
    echo ""
    cat "$BODY_FILE"
  } > "$FILE"

  WRITTEN="$WRITTEN$TARGET	$ID	$FILE
"
  NAMED="$NAMED${FILE#"$REPO"/}
"
done <<EOF
$TARGETS
EOF

echo "mesh-post: wrote message file(s):"
printf '%s' "$WRITTEN" | while IFS=$'\t' read -r t id p; do
  [ -n "$t" ] || continue
  echo "  $t  id=$id  $p"
done

set --
while IFS= read -r p; do [ -n "$p" ] && set -- "$@" "$p"; done <<EOF
$NAMED
EOF

if [ "$DRYRUN" -eq 1 ]; then
  git -C "$REPO" add -- "$@"
  echo "mesh-post: --dry-run: staged but did not commit/push."
  exit 0
fi

# --- gated: scoped add and commit, plain-text message, push with retry ---
git -C "$REPO" add -- "$@" || die "git add failed"

IDS=$(printf '%s' "$WRITTEN" | awk -F'\t' 'NF{printf "%s%s",sep,$2; sep=","}')
TOS=$(printf '%s' "$WRITTEN" | awk -F'\t' 'NF{printf "%s%s",sep,$1; sep=","}')
MSG="post $TYPE to $TOS ids $IDS"
git -C "$REPO" commit -q -m "$MSG" -- "$@" || die "git commit failed"
mc_commit_ok HEAD || die "the commit holds a path it did not write or a gitlink; not pushed"

BRANCH=$(git -C "$REPO" symbolic-ref -q --short HEAD 2>/dev/null || true)
PUSHED=0
i=1
while [ "$i" -le 3 ]; do
  if mc_outgoing_gitlink "$BRANCH"; then
    die "a commit not yet on origin changes a submodule pin; not pushing (commit is local at $REPO)"
  fi
  if git -C "$REPO" push -q origin HEAD 2>/dev/null; then
    PUSHED=1; break
  fi
  echo "mesh-post: push rejected (attempt $i); pull --rebase and retry" >&2
  mc_lift_gitlinks
  git -C "$REPO" pull --rebase --autostash --quiet 2>/dev/null || \
    git -C "$REPO" rebase --abort 2>/dev/null
  mc_restore_gitlinks
  mc_commit_ok HEAD || \
    die "the rebased commit holds a path it did not write or a gitlink; not pushed"
  i=$((i+1))
done
[ "$PUSHED" -eq 1 ] || die "push failed after 3 attempts; commit is local at $REPO"

echo "mesh-post: committed and pushed ($MSG)"
