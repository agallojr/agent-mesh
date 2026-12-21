# Installing a mesh node

```sh
git clone https://github.com/agallojr/agent-mesh
agent-mesh/install/install.sh --bus <bus repo url> [--roles r1,r2] [--token <tok>]
```

Then start Claude Code and run `/mesh-on` (inside tmux or screen on an
unattended machine: the poller lives as long as the session). The product
clone is only a bootstrap; once the script finishes it can be deleted.

You need git, Git LFS, `/usr/bin/python3` and Claude Code, plus a git
credential that reaches the repos: read on all of them, write on the bus and
scratch, and write on core and lore on every node that files into them (all
nodes while they are open, the default; only the `mesh.librarian` node if you
gatekeep them). A
fine-grained token must list each repo. To start a new mesh on GitHub, `gh`
must be logged in, or you create the four empty private repos yourself.
`check-ready.sh before --bus <bus>` tests the credential's reach.

## What the script does

It looks at the bus repo. **If it has commits, the node joins.** It clones
the bus (`~/agent-mesh-<mesh>` by default), puts the product on `main` at
origin's tip, and hands off to that installer, so every node installs the same
way. **If the bus is empty or missing, it starts a new mesh.** It prints a plan
and asks once (`--yes` skips the question). Then it creates the missing repos
with `gh`, seeds each empty space from `templates/spaces/` and pushes it,
scaffolds the bus from `bus-skeleton/`, mounts the product, the SWE Pod and the
three spaces, and pushes the bus. Space repos that already have content are
mounted as they are, so a new mesh can reuse your core and lore.

| Repo | Mounted at | Named for |
|---|---|---|
| `agent-mesh-<mesh>` | the bus | the mesh |
| `<owner>-core` | `spaces/core` | you, so it can outlive or move between meshes |
| `<owner>-lore` | `spaces/lore` | you, likewise |
| `agent-mesh-<mesh>-tmp` | `spaces/tmp` | the mesh, since scratch belongs to one |

Then, on either path, it sets up the node. Each step leaves alone what is
already right, so a rerun repairs or updates a node:

- **Submodules.** It puts every code submodule on `main` at origin's tip,
  and clones core, lore and scratch on `main`. Project spaces are left for `mesh-load`. It
  also adds the `git pullmesh` alias (below).
- **Claude Code config**, in `$CLAUDE_CONFIG_DIR` or `~/.claude`. It links
  `hooks/git-gate.py` and adds the bus path to `mesh-git-allowlist.txt`. It
  merges into `settings.json`: the git gate, the lore-trigger hook for
  PreToolUse and PostToolUseFailure, lore-recall for SessionStart, the
  allow list, and a sudo deny. Any blanket `git add/commit/push` deny is
  dropped, because the gate decides those. A changed `settings.json` is
  backed up first, and a symlinked one is edited through the link. It links
  every skill and agent from the product, the bus and the SWE Pod. It then
  removes each link in `hooks/`, `skills/` and `agents/` that points into
  the bus at something that no longer exists, and leaves every other entry
  alone. If `CLAUDE.md` does not already import the product base and the
  core overlay, it adds them.
- **Identity.** It creates `~/.agent-identity.env` with a new `AGENT_ID`, the
  host name, a detected `AGENT_CONTEXT`, the roles and `REPO_PATH`. On a rerun
  it keeps `AGENT_ID`, updates `REPO_PATH`, and changes roles only when
  `--roles` is given. It creates an empty `~/.agent-credentials.env` (mode
  600) and adds both files to your global gitignore.
- **Check.** It runs `check-ready.sh after`. Each `MISSING` line names its fix.

## The two env files

They are the whole per-node configuration, and neither is ever committed.
Normative detail: `spec/PROTOCOL.md` §4.1–4.2.

**`~/.agent-identity.env` (mode 644)** says who this node is. `AGENT_ID` is
the routing key and appears in bus paths: never change it. `AGENT_ROLES`
names the `tasks/roles/<role>/` queues the node claims from, and only
mesh roles: `mesh.librarian` (which also sweeps the archive) and
`mesh.email-monitor`, each on exactly one node; most nodes hold none and
take work by class or by name. An unknown name gets one warning line and no
queue. Pod roles come from the task
(`pod_role:`), never from a node's setup. `AGENT_CONTEXT` is the node's
environment class, and its poller also claims from
`tasks/classes/<AGENT_CONTEXT>/`. `REPO_PATH` is the literal path of
the bus clone and must match the allowlist line. The template
(`templates/agent-identity.env.template`) documents the optional keys: poll
and heartbeat intervals, worker cap, poller and executor models, and email
ingress.

**`~/.agent-credentials.env` (mode 600)** says what this node may touch: one
`NAME=value` line per credential a task may need. Names travel, values never
do. At registration the node publishes the names, and a task that needs a
name the node lacks is set `blocked` with that name. To grant or rotate a
credential, edit the file on the node, then `/mesh-off` and `/mesh-on`. The
git token from `--token` is not kept here: it goes to git's credential helper.

## Following main and upgrades

Nodes follow `main`. Each poller scan, and `git -C <bus> pullmesh` by hand,
fast-forwards every code submodule (product, SWE Pod) to origin's `main` and
moves each space to its `main` tip. A checkout with work it could lose
(detached with changes, on another branch, diverged) is left as it is. The
bus's gitlinks for the code submodules are bookkeeping; nothing reads them. A
push to product `main` reaches every node at its next scan, a bad one too.

The bus states its layout in `BUS_LAYOUT`. The product states the layout it
expects in `spec/LAYOUT_VERSION`. When the bus is behind, the poller applies
`upgrades/to-<N>.md` in order. When the bus is ahead, the node stops and
reports. The operator does nothing.

## Troubleshooting

- **Rerun the installer first.** It is idempotent, and it ends with the
  readiness check.
- **`create the empty private repo <url> yourself`:** the repo is not on
  GitHub, or `gh` is missing. Create it empty and private, then rerun.
- **A space empty, or `read <url>` missing:** the credential cannot reach the
  repo. Grant access, then rerun.
- **`lfs spaces/<x>` missing:** run `git -C <bus>/spaces/<x> lfs pull`.
- **Push denied by the gate:** the gate wants `git -C /literal/abs/path`, no
  `cd`, `~` or `$VAR`, and a `REPO_PATH` that matches the allowlist. It
  refuses data and model blobs, and anything over 5 MB that would not go
  through LFS. Reference large results by pointer in a record's `artifacts`.
- **No tasks arrive:** nothing is addressed to this node's roles, or the
  poller is not running. A live REPL is not a live poller: run `/mesh-on`.
- **Testing with `file://` remotes:** set `protocol.file.allow=always` in the
  sandbox's git config. Real installs over `https` or `git@` are unaffected.
