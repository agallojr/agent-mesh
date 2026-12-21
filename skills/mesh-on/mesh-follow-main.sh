#!/usr/bin/env bash
# mesh-follow-main.sh -- keep a bus's code submodules on main at origin's tip.
#
# Usage: mesh-follow-main.sh <bus> [<path>...]
#
# Each <path> is a code submodule of the bus: one .gitmodules lists outside
# spaces/. With no path, every one of them. Nodes follow main, so the bus's
# gitlink for a code submodule is bookkeeping: never read here, never moved.
# For each path:
#   - not initialized: submodule update --init --recursive, then onto main
#     at origin/main as below;
#   - on main: fetch, then merge --ff-only origin/main. Uncommitted edits
#     ride along; when they overlap the update, or main has diverged from
#     origin/main, nothing changes;
#   - detached and clean: fetch, check out main (made at origin/main where
#     there is no local main), then fast-forward as above. A detached commit
#     no branch or remote-tracking ref holds stays where it is, and so does
#     a checkout whose local main has diverged from origin/main;
#   - detached with uncommitted changes, or on another branch: nothing
#     changes.
# Each path left short of that gets one line on stderr naming it and why;
# stdout stays empty. Exit 0 when every path ends on main at or past the
# fetched origin/main, 1 otherwise, 2 on a usage error. It runs no add,
# commit or push, so the git gate never sees it. Callers: the scanner when
# the bus moved or MESH_FOLLOW_SEC passed, install.sh and the pullmesh
# alias. bash 3.2+, BSD or GNU tools.
set -u

PROG=mesh-follow-main.sh
MAIN=main
NL='
'
: "${GIT_TERMINAL_PROMPT:=0}"  # a fetch never waits on a credential prompt
export GIT_TERMINAL_PROMPT

[ $# -ge 1 ] || { echo "usage: $PROG <bus> [<path>...]" >&2; exit 2; }
REPO=$(cd "$1" 2>/dev/null && pwd) || { echo "$PROG: $1: not a folder" >&2; exit 2; }
shift

say() { printf '%s: %s\n' "$PROG" "$*" >&2; }
first() {  # first line of a git message, less its error: prefix and colon
  local l="${1%%"$NL"*}"
  l=${l#error: }; l=${l#fatal: }; printf '%s' "${l%:}"
}
short() { git -C "$1" rev-parse -q --short HEAD 2>/dev/null; }

code_paths() {  # every .gitmodules path outside spaces/, in file order
  git config -f "$REPO/.gitmodules" --get-regexp '^submodule\..*\.path$' \
    2>/dev/null | while read -r _ p; do
      case "$p" in spaces/*) ;; *) printf '%s\n' "$p" ;; esac
    done
}

ff() {  # ff <path> <sub>: on main, fast-forward to the fetched origin/main
  local p="$1" s="$2" t err
  t=$(git -C "$s" rev-parse -q --verify "refs/remotes/origin/$MAIN^{commit}") ||
    { say "$p: no origin/$MAIN fetched: left on $MAIN at $(short "$s")"; return 1; }
  git -C "$s" merge-base --is-ancestor "$t" HEAD 2>/dev/null && return 0
  if ! git -C "$s" merge-base --is-ancestor HEAD "$t" 2>/dev/null; then
    say "$p: $MAIN has diverged from origin/$MAIN: left at $(short "$s")"
    return 1
  fi
  if ! err=$(git -C "$s" merge -q --ff-only "origin/$MAIN" 2>&1 >/dev/null); then
    say "$p: merge --ff-only origin/$MAIN refused ($(first "$err")):" \
      "left at $(short "$s")"
    return 1
  fi
  if [ -f "$s/.gitmodules" ]; then  # its own submodules at its new commit
    git -C "$s" submodule update -q --init --recursive >/dev/null 2>&1 ||
      say "$p: its own submodule update failed"
  fi
  return 0
}

to_main() {  # to_main <path> <sub> <fresh>: a clean detached HEAD onto main
  local p="$1" s="$2" t m err
  t=$(git -C "$s" rev-parse -q --verify "refs/remotes/origin/$MAIN^{commit}") ||
    { say "$p: detached, no origin/$MAIN fetched: left at $(short "$s")"; return 1; }
  if [ "$3" = no ] && [ -z "$(git -C "$s" for-each-ref --count=1 --contains HEAD \
      --format='%(refname)' refs/heads refs/remotes 2>/dev/null)" ]; then
    say "$p: detached at $(short "$s"), a commit no branch holds: left as it is"
    return 1
  fi
  if m=$(git -C "$s" rev-parse -q --verify "refs/heads/$MAIN^{commit}"); then
    if ! git -C "$s" merge-base --is-ancestor "$m" "$t" 2>/dev/null &&
       ! git -C "$s" merge-base --is-ancestor "$t" "$m" 2>/dev/null; then
      say "$p: detached, local $MAIN has diverged from origin/$MAIN:" \
        "left at $(short "$s")"
      return 1
    fi
    err=$(git -C "$s" checkout -q "$MAIN" 2>&1 >/dev/null)
  else
    err=$(git -C "$s" checkout -q -b "$MAIN" --track "origin/$MAIN" 2>&1 >/dev/null)
  fi || {
    say "$p: checkout $MAIN refused ($(first "$err")): left at $(short "$s")"
    return 1
  }
}

follow() {  # follow <path>: one code submodule onto main at origin's tip
  local p="$1" s="$REPO/$1" ref st fresh=no rc=0
  if [ ! -e "$s/.git" ]; then
    git -C "$REPO" submodule update -q --init --recursive -- "$p" \
      >/dev/null 2>&1 || { say "$p: submodule update --init failed"; return 1; }
    fresh=yes
  fi
  ref=$(git -C "$s" symbolic-ref -q HEAD)
  if [ -n "$ref" ] && [ "$ref" != "refs/heads/$MAIN" ]; then
    say "$p: on branch ${ref#refs/heads/}, not $MAIN: left as it is"
    return 1
  fi
  if [ -z "$ref" ] && [ "$fresh" = no ]; then
    st=$(git -C "$s" status --porcelain --untracked-files=no 2>/dev/null) ||
      { say "$p: git status fails: left as it is"; return 1; }
    if [ -n "$st" ]; then
      say "$p: detached at $(short "$s") with uncommitted changes: left as it is"
      return 1
    fi
  fi
  git -C "$s" fetch -q origin >/dev/null 2>&1 ||
    { say "$p: fetch from origin failed: using the last fetched origin/$MAIN"; rc=1; }
  if [ -z "$ref" ]; then
    to_main "$p" "$s" "$fresh" || return 1
  fi
  ff "$p" "$s" || rc=1
  return $rc
}

if [ $# -eq 0 ]; then
  paths=$(code_paths)
else
  paths=$(printf '%s\n' "$@")
fi
rc=0
while IFS= read -r p; do
  [ -n "$p" ] || continue
  p=${p%/}
  case "$p" in
    spaces/*) say "$p: a space, not a code submodule: left as it is"; rc=1; continue ;;
  esac
  if ! code_paths | grep -qxF -- "$p"; then
    say "$p: not a code submodule .gitmodules lists: left as it is"; rc=1; continue
  fi
  follow "$p" </dev/null || rc=1  # stdin is the path list: keep git off it
done <<EOF
$paths
EOF
exit $rc
