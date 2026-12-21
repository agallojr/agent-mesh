#!/usr/bin/env bash
# mesh-archive.sh -- the librarian's retention sweep (PROTOCOL section 9) in one
# step. It finds what is due, moves it into _archive/YYYY-MM/, and commits and
# pushes the moves through mesh-commit.sh in one "archive sweep" commit.
#
# Usage: mesh-archive.sh [--repo <bus>] [--apply] [--drained] [--keep <path>]...
#                        [--now <YYYY-MM-DDTHH:MM:SSZ>]
#   --repo     the bus root, a literal absolute path (default: REPO_PATH in
#              ~/.agent-identity.env)
#   --apply    move and commit; without it, a dry run that changes nothing
#   --drained  the librarian has just drained its queue: library.* messages
#              older than 3 days are processed and may be swept. Without it
#              they are held, so a sweep never retires an unfiled submission.
#   --keep     a queue file the librarian left unfiled; it is held (repeatable)
#   --now      the time to age against (default: now, UTC)
#
# What is due (PROTOCOL section 9; ages in whole s against --now):
#   - a task unit whose status is done, failed or cancelled and was updated
#     7 days ago or more: its message under tasks/ (a role queue
#     tasks/roles/<role>/, a class queue tasks/classes/<class>/ or a direct
#     inbox tasks/<agent>/), status/<id>.json, and
#     outbox/<agent>/<id>-result.md with its <id>-files/ folder, together;
#   - a reply, or with --drained a library.* message, created 3 days ago or more;
#   - orphans 7 days old or more: a terminal status with no message, a result
#     with no message or status, a -files/ folder with no result;
#   - a workflows/<id>.yaml whose state is done, failed or abandoned, last
#     committed 7 days ago or more.
# Each item goes to _archive/<YYYY-MM>/<its name>, the month taken from its id
# (or its created time). Never swept: accepted or running status, a blocked
# task (it may still be cancelled), a task message with no status (unclaimed).
#
# Output, one line per path, then a summary; exit status:
#   SWEEP <from> -> <to>                 due, moved with --apply
#   HOLD <path>: <reason>                aged but kept
#   SUMMARY sweep <n> paths, hold <m>
#   then, with --apply, the lines of mesh-commit.sh                 0
#   REFUSED <reason>  nothing moved, or the moves undone             1
#   a usage line on stderr                                           2
#
# Portable: bash 3.2+, POSIX sed/awk, git; mesh-commit.sh (sourced for its
# gitlink and time helpers, run for the commit) needs python3 for the gate.
set -u

MA_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
MA_COMMIT="$MA_DIR/../mesh-on/mesh-commit.sh"
# shellcheck source=../mesh-on/mesh-commit.sh
. "$MA_COMMIT"

DAY=86400
APPLY=0
DRAINED=0
KEEP=""
NOW=""
REPO=""

ma_usage() {
  echo "usage: mesh-archive.sh [--repo <bus>] [--apply] [--drained]" \
    "[--keep <path>]... [--now <YYYY-MM-DDTHH:MM:SSZ>]" >&2
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --repo) [ $# -ge 2 ] || ma_usage; REPO="$2"; shift 2 ;;
    --apply) APPLY=1; shift ;;
    --drained) DRAINED=1; shift ;;
    --keep) [ $# -ge 2 ] || ma_usage; KEEP="$KEEP${2#./}
"; shift 2 ;;
    --now) [ $# -ge 2 ] || ma_usage; NOW="$2"; shift 2 ;;
    *) ma_usage ;;
  esac
done

if [ -z "$REPO" ] && [ -f "$HOME/.agent-identity.env" ]; then
  REPO=$(sed -n 's/^REPO_PATH=//p' "$HOME/.agent-identity.env" | tail -1 |
    sed -e 's/^"//' -e 's/"$//')
fi
case "$REPO" in
  /*) ;;
  *) echo "REFUSED repo path is not absolute: $REPO"; exit 1 ;;
esac
[ -d "$REPO/tasks" ] || { echo "REFUSED not a bus: $REPO"; exit 1; }
[ -n "$NOW" ] || NOW=$(date -u +%Y-%m-%dT%H:%M:%SZ)
NOW_S=$(mc_epoch "$NOW")
[ "$NOW_S" -ge 0 ] || { echo "REFUSED bad --now: $NOW"; exit 1; }

MA_TMP=$(mktemp -d "${TMPDIR:-/tmp}/mesh-archive.XXXXXX")
trap 'rm -rf "$MA_TMP"' EXIT
SWEEP="$MA_TMP/sweep"   # lines: <from>\t<to>
HOLD="$MA_TMP/hold"     # lines: <path>: <reason>
DONE_IDS="$MA_TMP/ids"  # ids whose unit was handled (swept or held)
: > "$SWEEP"; : > "$HOLD"; : > "$DONE_IDS"

ma_fm() {  # ma_fm <key> <file>: the value of <key> in the first front matter
  awk -v k="$1" '
    /^---[[:space:]]*$/ { n++; if (n == 2) exit; next }
    n == 1 && index($0, k ":") == 1 {
      v = substr($0, length(k) + 2); sub(/^[[:space:]]+/, "", v)
      sub(/[[:space:]]+$/, "", v); gsub(/^"|"$/, "", v); print v; exit
    }' "$2" 2>/dev/null
}

ma_json() {  # ma_json <key> <file>: the first "<key>": "<string>" in a status file
  grep -o "\"$1\"[[:space:]]*:[[:space:]]*\"[^\"]*\"" "$2" 2>/dev/null | head -1 |
    sed 's/.*:[[:space:]]*"\(.*\)"$/\1/'
}

ma_month() {  # ma_month <id> [<created>]: YYYY-MM from the id, else created
  case "$1" in
    [12][0-9][0-9][0-9][01][0-9][0-3][0-9]T*) echo "${1:0:4}-${1:4:2}"; return ;;
    wf-[12][0-9][0-9][0-9][01][0-9]*) echo "${1:3:4}-${1:7:2}"; return ;;
  esac
  case "${2:-}" in
    [12][0-9][0-9][0-9]-[01][0-9]-*) echo "${2:0:7}"; return ;;
  esac
  echo "$(echo "$NOW" | cut -c1-7)"
}

ma_age() {  # ma_age <YYYY-MM-DDTHH:MM:SSZ>: whole s before NOW, or -1
  local s
  s=$(mc_epoch "${1:-x}")
  [ "$s" -ge 0 ] || { echo -1; return; }
  echo $((NOW_S - s))
}

ma_git_age() {  # ma_git_age <path>: s since its last commit, or -1
  local s
  s=$(git -C "$REPO" log -1 --format=%ct -- "$1" 2>/dev/null)
  [ -n "$s" ] || { echo -1; return; }
  echo $((NOW_S - s))
}

ma_hold() { printf '%s: %s\n' "$1" "$2" >> "$HOLD"; }
ma_seen() { grep -qxF "$1" "$DONE_IDS"; }
ma_kept() { printf '%s' "$KEEP" | grep -qxF "$1"; }

# ma_unit <month> <path>...: sweep these paths together, unless a target exists
ma_unit() {
  local month="$1" p to
  shift
  for p in "$@"; do
    to="_archive/$month/$(basename "$p")"
    if [ -e "$REPO/$to" ]; then
      ma_hold "$1" "already in the archive as $to"
      return
    fi
  done
  for p in "$@"; do
    printf '%s\t%s\n' "$p" "_archive/$month/$(basename "$p")" >> "$SWEEP"
  done
}

ma_outbox_of() {  # ma_outbox_of <id>: the result and -files folder, if present
  local r d
  for r in "$REPO"/outbox/*/"$1"-result.md; do
    [ -f "$r" ] && echo "${r#"$REPO"/}"
  done
  for d in "$REPO"/outbox/*/"$1"-files; do
    [ -d "$d" ] && echo "${d#"$REPO"/}"
  done
}

ma_terminal() { case "$1" in done|failed|cancelled) return 0 ;; esac; return 1; }

# 1. Messages in every queue: role queues, class queues and direct inboxes.
for f in "$REPO"/tasks/roles/*/*.md "$REPO"/tasks/classes/*/*.md \
         "$REPO"/tasks/*/*.md; do
  [ -f "$f" ] || continue
  rel=${f#"$REPO"/}
  id=$(ma_fm id "$f"); type=$(ma_fm type "$f"); created=$(ma_fm created "$f")
  [ -n "$id" ] || { ma_hold "$rel" "no id"; continue; }
  month=$(ma_month "$id" "$created")
  age=$(ma_age "$created")
  [ "$age" -ge 0 ] || age=$(ma_git_age "$rel")
  case "$type" in
    library.*)
      [ "$age" -ge $((3 * DAY)) ] || continue
      if ma_kept "$rel"; then ma_hold "$rel" "kept unfiled by the librarian"
      elif [ "$DRAINED" -eq 1 ]; then ma_unit "$month" "$rel"
      else ma_hold "$rel" "submission, sweep only after a librarian drain"
      fi
      continue ;;
    reply)
      [ "$age" -ge $((3 * DAY)) ] && ma_unit "$month" "$rel"
      continue ;;
  esac
  st="$REPO/status/$id.json"
  if [ ! -f "$st" ]; then
    [ "$age" -ge $((3 * DAY)) ] && ma_hold "$rel" "no status, not claimed"
    continue
  fi
  echo "$id" >> "$DONE_IDS"
  state=$(ma_json state "$st")
  sage=$(ma_age "$(ma_json updated "$st")")
  [ "$sage" -ge 0 ] || sage=$(ma_git_age "status/$id.json")
  [ "$sage" -ge $((7 * DAY)) ] || continue
  if ma_terminal "$state"; then
    set -- "$rel" "status/$id.json"
    while IFS= read -r p; do [ -n "$p" ] && set -- "$@" "$p"; done <<EOF
$(ma_outbox_of "$id")
EOF
    ma_unit "$month" "$@"
  elif [ "$state" = blocked ]; then
    ma_hold "$rel" "blocked; cancel it or settle it, then it sweeps"
  fi
done

# 2. Orphan status: terminal, with no message left in any queue.
for st in "$REPO"/status/*.json; do
  [ -f "$st" ] || continue
  id=$(basename "$st" .json)
  ma_seen "$id" && continue
  echo "$id" >> "$DONE_IDS"
  state=$(ma_json state "$st")
  ma_terminal "$state" || continue
  sage=$(ma_age "$(ma_json updated "$st")")
  [ "$sage" -ge 0 ] || sage=$(ma_git_age "status/$id.json")
  [ "$sage" -ge $((7 * DAY)) ] || continue
  set -- "status/$id.json"
  while IFS= read -r p; do [ -n "$p" ] && set -- "$@" "$p"; done <<EOF
$(ma_outbox_of "$id")
EOF
  ma_unit "$(ma_month "$id")" "$@"
done

# 3. Orphan results and -files folders: no message and no status.
for r in "$REPO"/outbox/*/*-result.md; do
  [ -f "$r" ] || continue
  id=$(basename "$r" -result.md)
  ma_seen "$id" && continue
  echo "$id" >> "$DONE_IDS"
  rage=$(ma_age "$(ma_fm created "$r")")
  [ "$rage" -ge 0 ] || rage=$(ma_git_age "${r#"$REPO"/}")
  [ "$rage" -ge $((7 * DAY)) ] || continue
  set --
  while IFS= read -r p; do [ -n "$p" ] && set -- "$@" "$p"; done <<EOF
$(ma_outbox_of "$id")
EOF
  ma_unit "$(ma_month "$id")" "$@"
done
for d in "$REPO"/outbox/*/*-files; do
  [ -d "$d" ] || continue
  id=$(basename "$d" -files)
  ma_seen "$id" && continue
  rel=${d#"$REPO"/}
  dage=$(ma_git_age "$rel")
  [ "$dage" -ge $((7 * DAY)) ] || continue
  # A folder named for a shard (T19b-files) has no dated id: use the month of
  # its last commit, in UTC.
  dmonth=$(TZ=UTC git -C "$REPO" log -1 --date=format-local:%Y-%m-%dT%H:%M:%SZ \
    --format=%cd -- "$rel" 2>/dev/null)
  ma_unit "$(ma_month "$id" "$dmonth")" "$rel"
done

# 4. Workflow records, terminal.
for w in "$REPO"/workflows/*.yaml; do
  [ -f "$w" ] || continue
  rel=${w#"$REPO"/}
  case "$(sed -n 's/^state:[[:space:]]*//p' "$w" | head -1)" in
    done|failed|abandoned) ;;
    *) continue ;;
  esac
  wage=$(ma_git_age "$rel")
  [ "$wage" -ge $((7 * DAY)) ] && \
    ma_unit "$(ma_month "$(basename "$w" .yaml)")" "$rel"
done

n=$(wc -l < "$SWEEP" | tr -d ' ')
m=$(wc -l < "$HOLD" | tr -d ' ')
awk -F'\t' '{ print "SWEEP " $1 " -> " $2 }' "$SWEEP"
sed 's/^/HOLD /' "$HOLD"
echo "SUMMARY sweep $n paths, hold $m"
[ "$APPLY" -eq 1 ] && [ "$n" -gt 0 ] || exit 0

# Apply: pull, move, then one commit through mesh-commit.sh.
REPO=$(cd "$REPO" && pwd -P)
mc_lift_gitlinks
git -C "$REPO" pull --rebase --autostash --quiet 2>/dev/null || \
  echo "mesh-archive: warning: pull --rebase failed; continuing on local view" >&2
mc_restore_gitlinks
moved="$MA_TMP/moved"
: > "$moved"
ma_undo() {
  local from to
  while IFS="$(printf '\t')" read -r from to; do
    [ -e "$REPO/$to" ] && mv "$REPO/$to" "$REPO/$from"
  done < "$moved"
}
while IFS="$(printf '\t')" read -r from to; do
  if [ ! -e "$REPO/$from" ]; then
    continue   # gone since the scan (the pull swept it elsewhere)
  fi
  mkdir -p "$REPO/$(dirname "$to")"
  if ! mv "$REPO/$from" "$REPO/$to"; then
    ma_undo; echo "REFUSED could not move $from"; exit 1
  fi
  printf '%s\t%s\n' "$from" "$to" >> "$moved"
done < "$SWEEP"
[ -s "$moved" ] || { echo "NOTHING TO COMMIT"; exit 0; }
set --
while IFS="$(printf '\t')" read -r from to; do
  set -- "$@" "$from" "$to"
done < "$moved"
out=$(bash "$MA_COMMIT" "$REPO" "archive sweep $(echo "$NOW" | cut -c1-7)" "$@")
rc=$?
printf '%s\n' "$out"
if [ "$rc" -eq 1 ] || [ "$rc" -eq 2 ]; then
  ma_undo
  echo "REFUSED the commit was refused; moves undone"
  exit 1
fi
exit 0
