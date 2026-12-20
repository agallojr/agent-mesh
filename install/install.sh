#!/usr/bin/env bash
# install.sh -- make this machine an agent-mesh node in one step.
#
# Run it from any clone of the product (agent-mesh) with the bus URL. If the
# bus has commits, this machine joins that mesh. If the bus is empty or does
# not exist, it starts a new mesh: after one confirmation it creates any
# missing repos (with gh, on GitHub), seeds the core, lore and scratch
# spaces, scaffolds the bus and pushes it. Then, either way, it sets up the
# node: submodules, git gate, hooks, skills, agents, guidance, identity, and
# a readiness check. Rerun it at any time; every step is idempotent.
#
# Bash 3.2 or later, BSD or GNU tools.
MESH_INSTALLER=2   # installer marker; join mode hands off to the bus's
set -euo pipefail

ORIG_ARGS=("$@")
BUS_URL=""; BUS_PATH=""; ROLES=""; TOKEN="${MESH_GIT_TOKEN:-}"
NAME=""; CONTEXT=""; MESH=""; OWNER=""; PRODUCT_URL=""
CORE_URL=""; LORE_URL=""; TMP_URL=""
SWE_POD_URL="https://github.com/agallojr/swe-pod"
YES=no; PINNED=no; CHECK=yes; MODE=join

usage() {
  cat <<'EOF'
Usage: install.sh --bus <bus url> [options]

Joins this machine to the mesh whose bus is <bus url>, or starts a new mesh
if that repo is empty or missing.

  --bus URL           the bus repo, named agent-mesh-<mesh>       (required)
  --roles LIST        roles this node holds, comma-separated: non-project
                      roles only (librarian, archiver, email-monitor, one
                      node each; macworker, geworker and other worker
                      roles, any number). Pod roles come from the
                      task, never from a node. Default for a new mesh:
                      librarian,archiver; joining: worker. An existing
                      ~/.agent-identity.env keeps its roles.
  --token TOKEN       git token for https remotes, stored with git's
                      credential helper (or set MESH_GIT_TOKEN)
  --path DIR          where to clone the bus     (default ~/agent-mesh-<mesh>)
  --name NAME         node display name          (default: short hostname)
  --context CLASS     environment class: macos-laptop, linux-server,
                      wsl-laptop, frontier-login, ...  (default: detected)
  --yes               do not ask before creating or pushing repos

New mesh only:
  --mesh NAME         mesh name        (default: the bus repo name less agent-mesh-)
  --owner NAME        names <owner>-core and <owner>-lore (default: bus URL owner)
  --core-url URL      core space repo  (default: <owner>-core beside the bus)
  --lore-url URL      lore space repo  (default: <owner>-lore beside the bus)
  --tmp-url URL       scratch repo     (default: agent-mesh-<mesh>-tmp)
  --product-url URL   product to mount (default: this clone's origin)
  --swe-pod-url URL   SWE Pod to mount (default: github.com/agallojr/swe-pod)
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --bus) BUS_URL="$2"; shift 2 ;;
    --path) BUS_PATH="$2"; shift 2 ;;
    --roles) ROLES="$2"; shift 2 ;;
    --token) TOKEN="$2"; shift 2 ;;
    --name) NAME="$2"; shift 2 ;;
    --context) CONTEXT="$2"; shift 2 ;;
    --mesh) MESH="$2"; shift 2 ;;
    --owner) OWNER="$2"; shift 2 ;;
    --core-url) CORE_URL="$2"; shift 2 ;;
    --lore-url) LORE_URL="$2"; shift 2 ;;
    --tmp-url) TMP_URL="$2"; shift 2 ;;
    --product-url) PRODUCT_URL="$2"; shift 2 ;;
    --swe-pod-url) SWE_POD_URL="$2"; shift 2 ;;
    --yes|-y) YES=yes; shift ;;
    --pinned) PINNED=yes; shift ;;       # internal: set on the hand-off (old name)
    --no-check) CHECK=no; shift ;;       # internal: skip the final check
    -h|--help) usage; exit 0 ;;
    *) echo "error: unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

say()  { printf '==> %s\n' "$*"; }
step() { printf '\n### %s\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

PRODUCT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
HELPER="${PRODUCT_ROOT}/install/node-config.py"
# MESH_PYTHON: the environment, else the identity file's first MESH_PYTHON=
# line (as mesh-commit.sh reads it), so a rerun keeps the node's interpreter.
if [ -z "${MESH_PYTHON:-}" ] && [ -f "$HOME/.agent-identity.env" ]; then
  MESH_PYTHON=$(sed -n 's/^[[:space:]]*MESH_PYTHON=//p' "$HOME/.agent-identity.env" \
    | head -1 | sed -e 's/[[:space:]][[:space:]]*#.*$//' -e 's/[[:space:]]*$//')
fi
if [ -n "${MESH_PYTHON:-}" ]; then export MESH_PYTHON; fi
PY="${MESH_PYTHON:-/usr/bin/python3}"  # MESH_PYTHON overrides
CONFIG="${CLAUDE_CODE_CONFIG_DIR:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}}"
export GIT_TERMINAL_PROMPT=0

[ -n "$BUS_URL" ] || { usage >&2; die "--bus is required"; }
[ -f "${PRODUCT_ROOT}/spec/PROTOCOL.md" ] && [ -d "${PRODUCT_ROOT}/bus-skeleton" ] \
  || die "run this from a clone of the agent-mesh product"

# --- names derived from the bus URL -----------------------------------------
url_base()  { local u="${1%/}"; printf '%s' "${u%.git}"; }
url_repo()  { local b; b=$(url_base "$1"); printf '%s' "${b##*/}"; }
url_owner() { local p; p=$(url_base "$1"); p="${p%/*}"; p="${p##*/}"
              printf '%s' "${p##*:}"; }
url_host()  { local u="$1"; u="${u#*://}"; u="${u#*@}"; u="${u%%/*}"
              printf '%s' "${u%%:*}"; }
# sibling <url> <repo>: the URL of another repo beside <url>, same style
sibling()   { local b ext=""; b=$(url_base "$1")
              case "$1" in *.git|*.git/) ext=.git ;; esac
              printf '%s/%s%s' "${b%/*}" "$2" "$ext"; }

BUS_REPO=$(url_repo "$BUS_URL")
[ -n "$MESH" ] || MESH="${BUS_REPO#agent-mesh-}"
[ -n "$OWNER" ] || OWNER=$(url_owner "$BUS_URL")
[ -n "$BUS_PATH" ] || BUS_PATH="$HOME/agent-mesh-${MESH}"
case "$BUS_PATH" in /*) ;; *) BUS_PATH="$(pwd -P)/${BUS_PATH}" ;; esac
[ -n "$NAME" ] || NAME=$(hostname -s 2>/dev/null || hostname)
if [ -z "$CONTEXT" ]; then
  case "$(uname -s)" in
    Darwin) CONTEXT=macos-laptop ;;
    Linux) if grep -qi microsoft /proc/version 2>/dev/null; then
             CONTEXT=wsl-laptop; else CONTEXT=linux-server; fi ;;
    *) CONTEXT=unknown ;;
  esac
fi

# --- prerequisites ------------------------------------------------------------
step "Prerequisites"
command -v git >/dev/null || die "install git"
git lfs version >/dev/null 2>&1 || die "install Git LFS (git-lfs)"
git lfs install --skip-repo >/dev/null
[ -x "$PY" ] || die "$PY not found: install Python 3"
command -v claude >/dev/null || say "note: Claude Code (claude) is not on PATH"
say "git $(git --version | awk '{print $3}'), $(git lfs version | awk '{print $1}')"

if [ -n "$TOKEN" ]; then
  host=$(url_host "$BUS_URL")
  case "$BUS_URL" in
    https://*)
      git config --global --get credential.helper >/dev/null \
        || git config --global credential.helper store
      printf 'protocol=https\nhost=%s\nusername=x-access-token\npassword=%s\n\n' \
        "$host" "$TOKEN" | git credential approve
      say "stored the token for https://${host} with git's credential helper" ;;
    *) say "note: --token applies to https URLs; the bus uses another transport" ;;
  esac
  export GH_TOKEN="$TOKEN"
fi

# remote_state <url>: missing, empty or ready
remote_state() {
  local out
  if ! out=$(git ls-remote "$1" 2>/dev/null); then echo missing
  elif [ -z "$out" ]; then echo empty
  else echo ready; fi
}

confirm() {
  [ "$YES" = yes ] && return 0
  [ -t 0 ] || die "rerun with --yes to proceed without a terminal"
  printf '%s [y/N] ' "$1"
  local a; read -r a
  case "$a" in y|Y|yes|YES) return 0 ;; *) die "stopped; nothing was pushed" ;; esac
}

can_create() {  # can_create <url>: gh can make this repo, or say why not
  [ "$(url_host "$1")" = github.com ] && command -v gh >/dev/null && return 0
  printf '  create the empty private repo %s yourself%s\n' "$1" \
    "$([ "$(url_host "$1")" = github.com ] && echo ', or install gh')"
  return 1
}

create_repo() {  # create_repo <url>
  say "gh repo create $(url_owner "$1")/$(url_repo "$1") --private"
  gh repo create "$(url_owner "$1")/$(url_repo "$1")" --private >/dev/null
}

seed_space() {  # seed_space <x> <url>
  local x="$1" url="$2" d
  d=$(mktemp -d)
  git clone -q "$url" "$d/s"
  git -C "$d/s" symbolic-ref HEAD refs/heads/main
  cp -R "${PRODUCT_ROOT}/templates/spaces/${x}/." "$d/s/"
  cp "${PRODUCT_ROOT}/bus-skeleton/.gitattributes" \
     "${PRODUCT_ROOT}/bus-skeleton/.gitignore" "$d/s/"
  { grep -rlE '<owner>|<mesh>' "$d/s" --exclude-dir=.git || true; } |
  while read -r f; do
    sed -e "s/<owner>/${OWNER}/g" -e "s/<mesh>/${MESH}/g" "$f" > "$f.new"
    mv "$f.new" "$f"
  done
  git -C "$d/s" add -A
  git -C "$d/s" commit -q -m "Seed ${x} space"
  git -C "$d/s" push -q -u origin main
  rm -rf "$d"
  say "seeded ${x}: ${url}"
}

# --- a new mesh ---------------------------------------------------------------
new_mesh() {
  [ -n "$CORE_URL" ] || CORE_URL=$(sibling "$BUS_URL" "${OWNER}-core")
  [ -n "$LORE_URL" ] || LORE_URL=$(sibling "$BUS_URL" "${OWNER}-lore")
  [ -n "$TMP_URL" ]  || TMP_URL=$(sibling "$BUS_URL" "agent-mesh-${MESH}-tmp")
  [ -n "$PRODUCT_URL" ] || PRODUCT_URL=$(git -C "$PRODUCT_ROOT" remote get-url origin)
  MODE=new
  local bus_state="$1" cs lst ts
  cs=$(remote_state "$CORE_URL"); lst=$(remote_state "$LORE_URL")
  ts=$(remote_state "$TMP_URL")

  step "New mesh '${MESH}'"
  printf '  %-8s %-7s %s\n' bus "$bus_state" "$BUS_URL" \
    core "$cs" "$CORE_URL" lore "$lst" "$LORE_URL" scratch "$ts" "$TMP_URL"
  printf '  missing repos are created private, empty ones are seeded and\n'
  printf '  pushed, existing ones are mounted as they are. Product %s,\n' \
    "$PRODUCT_URL"
  printf '  SWE Pod %s. Bus clone: %s\n' "$SWE_POD_URL" "$BUS_PATH"
  local blocked=no
  [ "$bus_state" = missing ] && { can_create "$BUS_URL" || blocked=yes; }
  [ "$cs" = missing ] && { can_create "$CORE_URL" || blocked=yes; }
  [ "$lst" = missing ] && { can_create "$LORE_URL" || blocked=yes; }
  [ "$ts" = missing ] && { can_create "$TMP_URL" || blocked=yes; }
  [ "$blocked" = no ] || die "missing repos; nothing was changed"
  confirm "Create and push the mesh?"

  [ "$bus_state" = missing ] && create_repo "$BUS_URL"
  local x url st
  for x in core lore tmp; do
    case $x in core) url=$CORE_URL st=$cs ;; lore) url=$LORE_URL st=$lst ;;
               tmp) url=$TMP_URL st=$ts ;; esac
    [ "$st" = missing ] && { create_repo "$url"; st=empty; }
    [ "$st" = empty ] && seed_space "$x" "$url"
  done

  step "Scaffold the bus at ${BUS_PATH}"
  if [ -e "${BUS_PATH}/.git" ] \
     && git -C "$BUS_PATH" rev-parse -q --verify HEAD >/dev/null; then
    say "bus already scaffolded here; pushing it"
  else
    if [ -e "$BUS_PATH" ] && [ -n "$(ls -A "$BUS_PATH" 2>/dev/null)" ]; then
      die "${BUS_PATH} exists and is not empty; pass --path"
    fi
    mkdir -p "$BUS_PATH"
    git -C "$BUS_PATH" init -q
    git -C "$BUS_PATH" symbolic-ref HEAD refs/heads/main
    cp -R "${PRODUCT_ROOT}/bus-skeleton/." "${BUS_PATH}/"
    git -C "$BUS_PATH" remote add origin "$BUS_URL"
    git -C "$BUS_PATH" submodule add -q -b main "$PRODUCT_URL" product
    git -C "$BUS_PATH" submodule add -q -b main "$SWE_POD_URL" swe-pod
    git -C "$BUS_PATH" submodule add -q -b main "$CORE_URL" spaces/core
    git -C "$BUS_PATH" submodule add -q -b main "$LORE_URL" spaces/lore
    git -C "$BUS_PATH" submodule add -q -b main "$TMP_URL" spaces/tmp
    local n
    for n in product swe-pod spaces/core spaces/lore spaces/tmp; do
      git -C "$BUS_PATH" config -f .gitmodules "submodule.${n}.ignore" all
    done
    "$PY" "$HELPER" spaces-yaml "${BUS_PATH}/spaces.yaml"
    git -C "$BUS_PATH" add -A
    git -C "$BUS_PATH" commit -q -m "Scaffold bus for mesh ${MESH}"
  fi
  git -C "$BUS_PATH" push -q -u origin main
  say "pushed the bus: ${BUS_URL}"
}

# --- join a mesh --------------------------------------------------------------
join_mesh() {
  step "Join the mesh at ${BUS_URL}"
  if [ -e "${BUS_PATH}/.git" ]; then
    local have; have=$(git -C "$BUS_PATH" remote get-url origin 2>/dev/null || true)
    [ "$(url_base "$have")" = "$(url_base "$BUS_URL")" ] \
      || die "${BUS_PATH} is a clone of ${have:-nothing}, not the bus; pass --path"
    # A live node's poller pulls and commits here too, so never pull over it:
    # fetch, and fast-forward only when the work tree is clean. A dirty tree
    # is the poller mid-write; it keeps the clone at origin/main itself.
    git -C "$BUS_PATH" fetch -q origin
    if [ -z "$(git -C "$BUS_PATH" status --porcelain --untracked-files=no)" ]; then
      git -C "$BUS_PATH" merge -q --ff-only origin/main 2>/dev/null \
        || say "bus clone not fast-forwarded; its poller syncs it"
    else
      say "bus clone has changes in progress; its poller syncs it"
    fi
    say "bus clone: ${BUS_PATH}"
  else
    if [ -e "$BUS_PATH" ] && [ -n "$(ls -A "$BUS_PATH" 2>/dev/null)" ]; then
      die "${BUS_PATH} exists and is not empty; pass --path"
    fi
    git clone -q -b main "$BUS_URL" "$BUS_PATH"
    say "cloned the bus: ${BUS_PATH}"
  fi
  # Nodes follow main: product goes on main at origin's tip, whatever
  # commit the bus records for it.
  bash "${PRODUCT_ROOT}/skills/mesh-on/mesh-follow-main.sh" "$BUS_PATH" product \
    || true
  # Hand off to the bus's own product installer, so every node installs the
  # same way, unless that one predates this one-step installer.
  local handoff="${BUS_PATH}/product/install/install.sh"
  if [ "$PINNED" = no ] && [ -f "$handoff" ] \
     && [ "$(cd "${BUS_PATH}/product" && pwd -P)" != "$PRODUCT_ROOT" ] \
     && grep -q '^MESH_INSTALLER=' "$handoff"; then
    say "handing off to the bus's product installer"
    exec bash "$handoff" ${ORIG_ARGS[@]+"${ORIG_ARGS[@]}"} --path "$BUS_PATH" --pinned
  fi
}

# --- set up this node -------------------------------------------------------
link() {  # link <target> <link>
  ln -sfn "$1" "$2"
}

setup_node() {
  local B="$BUS_PATH" p x
  step "Submodules"
  { git -C "$B" config -f .gitmodules --get-regexp 'path$' || true; } |
    awk '{print $2}' |
    while read -r p; do
      case "$p" in spaces/*) continue ;; esac
      # on main at origin's tip; one with work it could lose stays put
      if bash "${PRODUCT_ROOT}/skills/mesh-on/mesh-follow-main.sh" "$B" "$p" \
        </dev/null; then
        say "code ${p} on main at $(git -C "$B/$p" rev-parse --short HEAD)"
      else
        say "code ${p} left at $(git -C "$B/$p" rev-parse --short HEAD 2>/dev/null)"
      fi
    done
  for x in core lore tmp; do
    [ -e "$B/spaces/$x/.git" ] || git -C "$B" submodule update -q --init -- "spaces/$x"
    git -C "$B/spaces/$x" checkout -q main
    # A node may set pull.rebase, which refuses any pull over an unsaved edit,
    # such as another writer's spike in scratch; a fast-forward keeps it.
    git -C "$B/spaces/$x" -c pull.rebase=false pull -q --ff-only
    say "space ${x} on main at $(git -C "$B/spaces/$x" rev-parse --short HEAD)"
  done
  # pullmesh: pull the bus, put each code submodule on main at origin's tip,
  # and move each space to its main tip. git runs it from the bus's top.
  local pm='!f() { git pull "$@" && {'
  pm="$pm bash product/skills/mesh-on/mesh-follow-main.sh .;"
  pm="$pm git submodule update --remote --merge"
  pm="$pm -- spaces/core spaces/lore spaces/tmp; }; }; f"
  git -C "$B" config alias.pullmesh "$pm"

  step "Claude Code config in ${CONFIG}"
  mkdir -p "$CONFIG/hooks" "$CONFIG/skills" "$CONFIG/agents"
  # A regular file here is the node's own wrapper (one that runs the gate
  # under a newer Python, say): keep it. Only a link, or nothing, is ours.
  if [ -e "$CONFIG/hooks/git-gate.py" ] && [ ! -L "$CONFIG/hooks/git-gate.py" ]; then
    say "kept this node's own hooks/git-gate.py (not a link)"
  else
    link "$B/product/hooks/git-gate.py" "$CONFIG/hooks/git-gate.py"
  fi
  local allow="$CONFIG/mesh-git-allowlist.txt"
  [ -f "$allow" ] || cp "$B/product/hooks/mesh-git-allowlist.txt.template" "$allow"
  grep -qxF "$B" "$allow" || { printf '%s\n' "$B" >> "$allow"; say "allowlisted ${B}"; }
  # With MESH_PYTHON the linked gate is registered under it, past its
  # shebang; a node's own gate file runs as itself.
  local gate="$CONFIG/hooks/git-gate.py"
  if [ -n "${MESH_PYTHON:-}" ] && [ -L "$gate" ]; then gate="$PY $gate"; fi
  "$PY" "$HELPER" settings "$CONFIG/settings.json" \
    "$gate" \
    "$PY $B/product/hooks/lore-trigger.py" \
    "$PY $B/product/hooks/lore-recall.py"
  local d n
  for d in "$B"/product/skills/*/ "$B"/skills/*/ "$B"/swe-pod/skills/*/; do
    [ -f "${d}SKILL.md" ] || continue
    link "${d%/}" "$CONFIG/skills/$(basename "$d")"
  done
  for d in "$B"/product/lenses/*/ "$B"/lenses/*/; do
    [ -f "${d}agent.md" ] || continue
    link "${d}agent.md" "$CONFIG/agents/lens-$(basename "$d").md"
  done
  for d in "$B"/swe-pod/agents/*.md; do
    [ -f "$d" ] && link "$d" "$CONFIG/agents/$(basename "$d")"
  done
  [ -f "$B/product/research/researcher.md" ] &&
    link "$B/product/research/researcher.md" "$CONFIG/agents/researcher.md"
  say "linked skills and agents from the bus"
  # A skill, hook or lens the bus no longer ships leaves a dead link: drop it.
  "$PY" "$HELPER" prune-links "$CONFIG" "$B"
  "$PY" "$HELPER" claude-md "$CONFIG/CLAUDE.md" \
    "$B/product/guidance/best-practices.base.md" \
    "$B/spaces/core/best-practices.user.md"

  step "Node identity"
  local id; id=$("$PY" -c 'import secrets; print(secrets.token_hex(3))')
  local roles="$ROLES"
  if [ -z "$roles" ] && [ ! -f "$HOME/.agent-identity.env" ]; then
    if [ "$MODE" = new ]; then roles=librarian,archiver; else roles=worker; fi
  fi
  "$PY" "$HELPER" identity "$HOME/.agent-identity.env" \
    "$B/product/templates/agent-identity.env.template" \
    "$B" "$roles" "$NAME" "$CONTEXT" "$id" "${MESH_PYTHON:-}"
  if [ ! -f "$HOME/.agent-credentials.env" ]; then
    ( umask 077
      printf '%s\n' '# ~/.agent-credentials.env (mode 600) -- NEVER commit' \
        '# One NAME=value per credential a task may need. Names are published' \
        '# at registration; values never leave this file.' \
        > "$HOME/.agent-credentials.env" )
    say "created ~/.agent-credentials.env (empty, mode 600)"
  fi
  local ign; ign=$(git config --global --get core.excludesFile || true)
  [ -n "$ign" ] || ign="${XDG_CONFIG_HOME:-$HOME/.config}/git/ignore"
  case "$ign" in "~/"*) ign="$HOME/${ign:2}" ;; esac
  mkdir -p "$(dirname "$ign")"; touch "$ign"
  for n in .agent-identity.env .agent-credentials.env; do
    grep -qxF "$n" "$ign" || printf '%s\n' "$n" >> "$ign"
  done
}

# --- main ---------------------------------------------------------------------
if [ "$PINNED" = yes ]; then
  [ -e "${BUS_PATH}/.git" ] || die "--pinned needs the bus clone at --path"
else
  state=$(remote_state "$BUS_URL")
  case "$state" in
    ready) join_mesh ;;
    *) new_mesh "$state" ;;
  esac
fi
setup_node

if [ "$CHECK" = yes ]; then
  step "Readiness check"
  if sh "$BUS_PATH/product/install/check-ready.sh" after --bus "$BUS_PATH"; then
    cat <<EOF

This node is ready. Start it with: claude, then /mesh-on
(on an unattended machine, inside tmux or screen). Bus clone: ${BUS_PATH}
The product clone this ran from is no longer needed.
EOF
  else
    printf '\nFix each MISSING line above, then rerun this installer.\n'
    exit 1
  fi
fi
