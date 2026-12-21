# Agent Coordination Protocol

**schema_version: 1**
**Status: draft, v1**

A GitHub repository used as a durable, outbound-only message bus for Claude
agents running on machines that cannot reach each other directly. The bus
mounts the memory spaces that store the mesh's knowledge and its scratch, each
its own repo (§3, §7).

---

## 1. Design invariants

These are load-bearing. Violating any of them reintroduces problems this
protocol exists to avoid.

1. **Single writer per path.** No two agents ever write the same file. Merge
   conflicts are eliminated by construction, not by resolution strategy.
2. **Append-only messaging, mutable state.** Messages are immutable events.
   Status and registration files are overwritten in place by their sole owner.
3. **No hardcoded machine names.** Agents learn their identity at boot from a
   preplanted file and self-register. Routing is by role and context.
4. **Credentials by name, never by value.** No secret ever enters the repo,
   a message, a status file, a log tail, or an agent transcript.
5. **Self-contained messages.** A fresh agent with no conversational history
   must be able to execute a task from its message alone.
6. **Stable IDs, mutable names.** Paths and references use opaque IDs. Human
   labels are display-only and may change freely.
7. **Never resolve conflicts textually.** On push rejection, re-read current
   state and re-apply intent.

---

## 2. Topology

Peer-to-peer, role-addressed. There is no hub. Every participant is a node that
holds zero or more **roles**; work is addressed to a role, to an environment
class or to a node, and any node holding that role, or of that class, may
claim and run it. Nodes may address each other directly — cross-node
coordination does not pass through any central agent.

A **role** is both a queue (`tasks/roles/<role>/`, which its holder monitors) and
the unit of addressing. Every role name is dotted and carries its kind:
`mesh.*` for the mesh's own roles, `swe.*` for SWE Pod roles, `user.*` for the
operator's own roles (agents defined in core's `roles/`, never node roles).

The mesh roles, each held by exactly one node:

- **`mesh.librarian`** drains the `library.submit` queue (§7), runs the
  archive sweep as the sole writer of `_archive/**` (§9), and is the
  gatekeeper of any space whose `librarian:` in `spaces.yaml` names it
  (`mesh.librarian`, or `mesh.librarian.<label>` for a space with a librarian
  of its own). Gatekeeping is opt-in per space: a space listed
  `librarian: none` is open, and any agent files into it (memory-spaces
  §6.3). One holder keeps the sweep and a gatekept space single-writer. This is an operating
  convention, not a mechanism the mesh enforces — two holders risk a textual
  conflict on the shared path, at the operator's own risk.
- **`mesh.email-monitor`** (§7, `spec/librarian-email-ingress.md`) writes only
  its own `outbox/` and the librarian's queue, but must be held by one node
  because it drains a shared *external* resource (one mailbox); two holders
  would double-submit.

Work that is not a mesh duty is addressed to a class or to a node, never to
a role: a node writes only its own `outbox/<agent-id>/<task-id>-result.md`,
with its `<task-id>-files/` folder when the result returns files (§5.1).

**Node roles.** A node takes from its own setup (`AGENT_ROLES`, §4.1) only the
mesh roles. Pod roles come from the task (`pod_role:`, §5), never from a
node's setup: the seven SWE Pod roles, `swe.spec` to `swe.doc`, are not node
roles. A node whose setup lists any other name (an old one such as
`librarian`, or a pod role) drops it, with one start-report line naming it
(`<role> is an unknown role`, or `<role> is a pod role, which nodes no longer
hold`), and watches no queue for it.

**A node as an address.** Every node has a direct inbox, `tasks/<agent-id>/`,
whatever roles it holds. `mesh-post --to <node name>` resolves the
`agent_name` of `agents/*.yaml` to that inbox; a name no node registers, or
one two nodes register, is refused, listing the registered names.

**An environment class as an address.** A task may be addressed to an
environment class, `to: class:<class>`, in `tasks/classes/<class>/`. A node's
class is the `context:` of its `agents/<id>.yaml` (§4.1, §4.3). Every node of
that class scans the queue, and one of them claims each task by
accept-as-claim (§6); a node of another class never sees it, and a task posted
to a class with no live node stays in its queue. A SWE Pod lead addresses pod
tasks this way, by the class its project's placement names for the role.

An **operator** is a person's interface to the mesh (§5, and `operator-interface.md`).
It is not a node: it holds no roles, runs no loop, and never writes `status/**`. It
posts task requests and queries into role queues and reads results from the ledger.

---

## 3. Repository layout

The repo nodes clone is the **bus**, named `agent-mesh-<mesh>` for the one mesh
it coordinates (§3.4). It holds coordination state, mesh configuration and
mounts, and no stored knowledge. Product code is linked in as a submodule at
`product/`, which every node keeps on `main` at origin's tip (§3.3). The library and the agents' scratch live in three
memory spaces, each its own repo, mounted as submodules under `spaces/`: core
(`spaces/core/`), personal lore (`spaces/lore/`) and scratch (`spaces/tmp/`)
(§7, `spec/memory-spaces.md`). Seven compatibility links keep the paths of the
layout before the split working for one change-over period (§3.5).

```
BUS ROOT (agent-mesh-<mesh>) — coordination state, mesh configuration, mounts
/agents/<agent-id>.yaml        self-registration; writer: that agent only
/tasks/roles/<role>/           role queue; writer: anyone. task.request/query are
                               claimed (§6); a library.submit to role:mesh.librarian
                               rides this same queue but is drained, not claimed (§7)
/tasks/classes/<class>/        class queue; writer: anyone. A task.request there
                               is claimed (§6) by one node whose context is
                               <class> (§2); made on first post. Its messages
                               are task messages for retention (§9)
/tasks/<agent-id>/             direct inbox (replies, targeted sends); writer:
                               anyone except that agent
/status/<task-id>.json         live task state; writer: the agent that claimed it
/outbox/<agent-id>/            results, each with any result files in
                               <task-id>-files/ (§5.1), and replies; writer:
                               that agent only
/spaces.yaml                   registry of the memory spaces this bus mounts
                               (spec/memory-spaces.md §4.3); writer: the operator
/spaces/core/                  the core space, repo <owner>-core: the library's
                               notes/, refs/, runs/ and workflows/ (§7), and the
                               guidance overlay best-practices.user.md (§4.4)
                               and the user roles, roles/<role>/agent.md (§2).
                               Records: the librarian; the overlay and roles/:
                               the operator
/spaces/lore/                  the personal lore space, repo <owner>-lore: the
                               library's lore/ (§7); writer: the librarian
/spaces/tmp/                   the scratch space, repo agent-mesh-<mesh>-tmp: one
                               folder per spike; writer: any agent of this mesh,
                               through the mesh-scratch skill. Not library (§7)
/spaces/<path>/                any other mounted memory space, such as a project
                               space. Every space is a submodule that follows
                               its repo's main (memory-spaces §4.2). The mount
                               (.gitmodules entry, gitlink) is the operator's;
                               the contents are written in the space's own repo
/memory/lore, /memory/notes,   the seven compatibility links into core, lore and
/memory/refs, /memory/runs,    scratch (§3.5); writer: the operator, at the
/memory/workflows,             mount. Nothing writes through them, and no other
/memory/best-practices.user.md file is tracked under memory/ or agent-tmp
/agent-tmp
/workflows/<workflow-id>.yaml  LIVE multi-step workflow plans, cursor-driven and
                               in-flight; writer: the node that originated it.
                               Distinct from core's workflows/ (§7), the librarian-
                               curated DURABLE write-ups of finished processes.
/guidance/CLAUDE.md            bus entry point composing product + user rules;
                               writer: human + operator
/skills/<name>/                instance skill overlays; a bus skill with the same
                               name as a product skill wins at node link time;
                               writer: operator
/BUS_LAYOUT                    layout stamp (integer); writer: operator or the
                               upgrading agent (see §3.3)
/_archive/YYYY-MM/             swept messages and terminal status; writer: `mesh.librarian`
/.gitmodules, /product (gitlink)  the code and space mounts; writer: operator
                               only (a code gitlink is bookkeeping, §3.3)

PRODUCT SUBMODULE (agent-mesh) — every node keeps it on main at origin's tip
/product/spec/PROTOCOL.md      this document
/product/spec/LAYOUT_VERSION   the bus layout this product version expects (§3.3)
/product/guidance/             best-practices.base.md, agent-operating.md,
                               permissions.md, operator-interface.md
/product/hooks/                git-gate hook + settings snippet + allowlist tmpl
/product/skills/               mesh-on / mesh-off / mesh-post skills
/product/templates/            identity/credentials env templates, space templates
/product/upgrades/             one to-<N>.md per bus-layout transition (§3.3)
/product/install/              installer + bus-skeleton, the memory split tool
                               split-memory.sh and the readiness check
                               check-ready.sh
```

### 3.1 Writer table

| Path | Sole writer |
|---|---|
| `agents/<X>.yaml` | X |
| `tasks/roles/<role>/` (`mesh.librarian`, `mesh.email-monitor`) | any agent (new files only) |
| `tasks/classes/<class>/` | any agent (new files only) |
| `tasks/<X>/` | any agent **except** X (new files only) |
| `status/<task-id>.json` | the agent that first accepted (claimed) that task, or the task's sender when it withdrew the task before any claim |
| `outbox/<X>/` | X (new files only) |
| `spaces/core/` (`notes/`, `refs/`, `runs/`, `workflows/`) | open (`librarian: none`): any agent of this mesh; gatekept: the holder of the role `spaces.yaml` names. Either way each record is filed through the `space-librarian` skill and pushed in core's own repo, never through the bus |
| `spaces/core/best-practices.user.md`, `spaces/core/roles/` | the operator, committing and pushing them in core by hand (NOT the librarian, §7) |
| `spaces/lore/` (`lore/`) | as core: any agent if open, else the named librarian; through `space-librarian`, in lore's own repo |
| `spaces/tmp/` | any agent of this mesh, through the `mesh-scratch` skill, in scratch's own repo; the operator's sync tool may check scratch in and push it too. `spaces.yaml` lists it with `librarian: none` |
| `memory/<category>`, `memory/best-practices.user.md`, `agent-tmp` | the operator, as the mount writes them: compatibility links (§3.5), never written through |
| `spaces.yaml` | the operator |
| `spaces/<path>/` | the mount (its `.gitmodules` entry and gitlink, bumped only as a checkpoint): the operator. The space's contents: any agent of this mesh if `spaces.yaml` lists it `librarian: none`, else the holder of the librarian role it names; committing and pushing in the space's own repo, never through the bus |
| `_archive/**` | holder of the `mesh.librarian` role (the archive sweep, §9) |
| `workflows/<id>.yaml` | the node that originated that workflow |
| `skills/<name>/` | the operator (instance skill overlay) |
| `BUS_LAYOUT` | the operator, or the upgrading agent on a layout bump (§3.3) |

Ownership of `status/<task-id>.json` is not pre-assigned: for a task on a role
or class queue it is established by the **first node to write an `accepted` status and push**
(the claim, §6). Once claimed, that node is its sole writer. The sender of a
task no node has claimed may withdraw it by being the first to write its
status, straight to `cancelled`, and is then that status's sole writer
(`skills/mesh-post/mesh-withdraw.sh`, §6).

### 3.2 .gitattributes

```
* -merge
*.pdf  filter=lfs diff=lfs merge=lfs -text
*.png  filter=lfs diff=lfs merge=lfs -text
*.jpg  filter=lfs diff=lfs merge=lfs -text
*.jpeg filter=lfs diff=lfs merge=lfs -text
*.gif  filter=lfs diff=lfs merge=lfs -text
*.webp filter=lfs diff=lfs merge=lfs -text
*.mp4  filter=lfs diff=lfs merge=lfs -text
*.tar  filter=lfs diff=lfs merge=lfs -text
*.zip  filter=lfs diff=lfs merge=lfs -text
*.gz   filter=lfs diff=lfs merge=lfs -text
*.tgz  filter=lfs diff=lfs merge=lfs -text
*.pptx filter=lfs diff=lfs merge=lfs -text
*.docx filter=lfs diff=lfs merge=lfs -text
```

`* -merge` first: coordination files are single-writer and records are prose, so
a same-path collision must surface as a conflict to be re-derived (§8), never be
silently auto-merged. There is no union-merge exception — the library keeps no
committed index (§7), which was the only file that ever justified one. The
`filter=lfs` lines make the stored **reference artifacts** the `refs` category
holds (papers, slides, images — §7) go to git-LFS, so they do not bloat the pack
and are not subject to the gate's 5 MB non-LFS blob limit; these extensions must
match the gate's `LFS_EXTS` (`hooks/git-gate.py`). The gate also lifts the limit
for any path the target repo's own `.gitattributes` gives `filter=lfs`, when an
LFS filter driver is configured, so a repo that LFS-tracks other types can
stage them. With no driver, git stores the raw file, so the limit still applies.

The same `.gitattributes` is at the root of each space the split makes from the
bus (memory-spaces §9 step 3), and its rules hold there: in core
(`spaces/core/.gitattributes`), whose `refs/` holds the stored artifacts, and in
scratch (`spaces/tmp/.gitattributes`), whose spikes may hold images and
archives. Each space keeps its LFS objects in its own repo's LFS store. git-lfs
must be available on every node that clones the bus or its spaces, or these
land as raw blobs or as pointer files.

### 3.3 Layout versioning and upgrades

The versioned thing is the **bus layout** — the directory shapes and file
contracts the product code assumes — not marketing versions and not commits. The
bus states what it is in `BUS_LAYOUT` (an integer at the bus root); the product
states what it expects in `product/spec/LAYOUT_VERSION` (an integer); and the
product documents every transition in `product/upgrades/to-<N>.md`, each written
for an agent to execute idempotently and covering both bus changes and any
node-side steps. Narrative rationale is in `docs/architecture.md` §4.

On every sync — the `mesh-on` poller, or any agent pulling the bus — after
`git pull` + `submodule update` the agent compares the two integers. Equal is the
common case: proceed at zero cost. Bus **behind**: apply `upgrades/to-<bus+1>.md`
… up to `LAYOUT_VERSION` in order, stamping `BUS_LAYOUT` after each, then proceed
— the agent does exactly what each note says, commits via the gated flow, and
resumes. The whole upgrade is agent-driven and invisible to the operator.

Bus **ahead** of the product checkout means this product is too old for this bus:
**stop and report, never guess forward.**

**Nodes follow main.** Every node keeps each code submodule of the bus (`product`,
`swe-pod`, any path outside `spaces/`) on branch `main` at origin's tip:
`skills/mesh-on/mesh-follow-main.sh` moves it at each scan, by fast-forward only,
and leaves where it is a checkout with work it could lose (detached with changes,
on another branch, or diverged). The bus still records a gitlink for each, as git
submodules do, but nothing reads it: the operator's sync tooling moves it to
`origin/main` as bookkeeping. There is no pin mode: `MESH_PRODUCT_TRACK`, where
a node still sets it, is ignored. The trade-off: a bad push to product `main`
reaches every node at its next scan.

**Layout 1 and the memory split.** The split of the library and scratch into
spaces (memory-spaces §9 step 3) leaves the layout at 1: `BUS_LAYOUT` and
`LAYOUT_VERSION` stay `1` while the compatibility links last (§3.5), and no
`upgrades/to-2.md` is written for it. The links keep layout 1's paths valid for
a node still on older product code, whereas a stamp of 2 would stop that node's
poller (its scanner's `STALE_PRODUCT` exit), and only a stop signal should stop
a poller. The change that removes the links bumps the layout. This product
version expects a split bus: it reads the library and scratch at their space
paths.

### 3.4 Repo names

A repo is named by its scope. One that belongs to one mesh carries the mesh's
name; a portable space's repo carries none, so it can be handed on or mounted by
another mesh unchanged (memory-spaces §8).

| Repo | Name |
|---|---|
| the bus of a mesh | `agent-mesh-<mesh>` |
| another repo of one mesh | `agent-mesh-<mesh>-<role>`; scratch is `agent-mesh-<mesh>-tmp` |
| core | `<owner>-core` |
| personal lore | `<owner>-lore` |
| a project space | `<project>-space` |

`install/split-memory.sh names --owner <owner> --mesh <mesh>` prints the bus,
scratch, core and lore names. A bus whose repo carries another name is renamed
on its git host (`docs/operator-manual.md` §12).

### 3.5 Compatibility links

The split replaces the library and scratch folders of the bus before the split
with seven relative symbolic links (git mode 120000) into the spaces:

```
# the seven compatibility links: path -> target
memory/lore                    -> ../spaces/lore/lore
memory/notes                   -> ../spaces/core/notes
memory/refs                    -> ../spaces/core/refs
memory/runs                    -> ../spaces/core/runs
memory/workflows               -> ../spaces/core/workflows
memory/best-practices.user.md  -> ../spaces/core/best-practices.user.md
agent-tmp                      -> spaces/tmp
```

They are compatibility links for one change-over period, so that a node still
on older product code reads the same records at the old paths. Nothing writes
through them, no other file is tracked under `memory/` or `agent-tmp`, and the
product gives the space paths everywhere else. A later change removes them and
bumps the layout (§3.3).

---

## 4. Bootstrap and identity

Two files are preplanted on each machine. Neither is ever committed to the
repository. Neither is generated by an agent.

### 4.1 `~/.agent-identity.env` (mode 644)

```sh
AGENT_ID=a7f3c2                 # opaque, stable, immutable
AGENT_NAME=frontier-login       # human-readable, unique on the mesh (§2)
AGENT_CONTEXT=frontier-login    # scopes lore relevance
POLL_INTERVAL_SEC=300
MESH_HEARTBEAT_SEC=900          # optional; heartbeat interval in s, default 900
MESH_MAX_WORKERS=3              # optional; most tasks run at once, default 3
AGENT_ROLES=                    # comma-separated mesh roles; often none
REPO_PATH=/srv/agent-mesh   # literal absolute path; no $HOME/~
```

`AGENT_ID` is the routing key and appears in paths. Changing it orphans that
agent's queues; treat it as immutable once set. Generate once with
`openssl rand -hex 3`.

`AGENT_NAME` must be unique on the mesh: `mesh-post --to <node name>`
resolves it (§2). A rename breaks a saved `--to <name>`; where an address
must last, use the `AGENT_ID` inbox.

`AGENT_CONTEXT` is a coarse environment class used to scope lore, and the
node's class address (§2): its poller scans `tasks/classes/<AGENT_CONTEXT>/`.
Suggested values: `frontier-login`, `wsl-laptop`, `linux-server`,
`macos-laptop`; a class is written to match `^[a-z0-9][a-z0-9-]*$`.
Agents sharing a context can trust each other's operational lore; agents in
different contexts should treat it as advisory.

`AGENT_ROLES` is a comma-separated list of the roles this node holds; it is the
source of the `roles` list in registration (§4.3). Each role is a queue the node
monitors (`tasks/roles/<role>/`) and the unit senders address. It names only
the mesh roles (§2), `mesh.librarian` (or `mesh.librarian.<label>`) and
`mesh.email-monitor`, one node each. Pod roles come from the task
(`pod_role:`, §5), never from a node's setup: `mesh-roles.sh` drops any
`swe.*` entry and any unknown name, and the start report names each. A lone legacy
`AGENT_ROLE` is read as a one-role list for back-compat. `REPO_PATH` MUST be a
literal absolute path (no `$HOME`, `~`, or other expansion) and must appear
verbatim in the node's `~/.claude/mesh-git-allowlist.txt`, or the git gate denies
the mesh's own syncs.

`MESH_MAX_WORKERS` is the node's worker cap, the most `task.request`s its
poller runs at once (§8): a whole number of at least 1 written with no sign,
space or leading zero (`^[1-9][0-9]*$`). Unset or empty it is 3; any other
value is also 3, and `mesh-on`'s start report says the value was not usable.

### 4.2 `~/.agent-credentials.env` (mode 600)

```sh
GH_PAT_RESEARCH=ghp_xxxxxxxxxxxx
OLCF_PROJECT_ID=XXX123
```

**Rules:**

- Never committed. Add both filenames to a global gitignore as defense in depth.
- Agents read **key names** from this file for registration. Values are sourced
  into the environment for use and are never emitted anywhere.
- An agent MUST NOT print, log, echo, or include a credential value in any
  message, status file, log tail, or artifact.
- If a task requires a credential name absent from this file, the agent sets
  the task to `blocked` and reports the missing **name**.
- Prefer short-lived, fine-grained, single-repo tokens. On shared login nodes,
  prefer the site's supported credential mechanism where one exists.

### 4.3 Self-registration

On every boot, before processing any task, the agent overwrites
`agents/<AGENT_ID>.yaml` (by script: `skills/mesh-on/mesh-register.sh <REPO>`,
which commits that one file through `mesh-commit.sh`, §8):

```yaml
schema_version: 1
agent_id: a7f3c2
agent_name: frontier-login
context: frontier-login
roles: []
hostname: login09.frontier.olcf.ornl.gov
platform: "Linux 5.14.21 / Cray SLES 15"
cwd: /srv/agent-mesh
repo_commit: abc1234
model: claude-opus-4-8
poll_interval_sec: 300
heartbeat_sec: 900
credentials_available: [GH_PAT_RESEARCH, OLCF_PROJECT_ID]
registered_at: 2026-07-18T14:30:00Z
session_started: 2026-07-18T14:30:00Z
last_poll: 2026-07-18T14:30:00Z
```

`roles` is the list in `AGENT_ROLES` with every pod role dropped (§2,
`skills/mesh-on/mesh-roles.sh`). `context` is `AGENT_CONTEXT`, the node's
class address (§2).

`credentials_available` lists key names only, derived mechanically from the
credentials file. Rewriting on every boot catches hostname or capability drift
between sessions.

Three fields carry the node's liveness:

- `poll_interval_sec` is the node's poll interval in s, from
  `POLL_INTERVAL_SEC` in its identity file.
- `heartbeat_sec` is the node's heartbeat interval in s, from
  `MESH_HEARTBEAT_SEC` in its identity file (a whole number of at least 1;
  900 when unset, empty or not a number).
- `last_poll` is the UTC time, to the second, of the node's latest heartbeat,
  at most one heartbeat interval behind its latest scan of its queues.
  Registration writes it with the time it registers. While the node's poller
  is live, the node rewrites it and pushes it once its recorded `last_poll`
  is `heartbeat_sec` old, an executor's run included, in a commit that holds only
  this file (the scanner, `skills/mesh-on/mesh-scan-loop.sh`, does it on a
  scan; a scan before that writes and pushes nothing). Consecutive heartbeats
  are one heartbeat interval to one heartbeat interval plus one poll interval
  apart: about 96 commits per node per day at 900 s.
  Nothing writes it once the poller has stopped: no process that can outlive
  the poller writes `last_poll`. A node whose `last_poll` is older than 3 of its
  heartbeat intervals (2700 s by default) has stopped polling, and any task it holds in `accepted` or
  `running` is stuck; `mesh-check` names both
  (`skills/mesh-check/mesh-stale.sh`). A node is **live** while its
  `last_poll` is at most 3 of its heartbeat intervals old;
  `mesh-stale.sh <REPO> --live <class>` counts the live nodes of a class, and
  a SWE Pod lead dispatches to a class only when that count is at least 1. A `heartbeat_sec` that is absent or not a
  whole number is read as 900 s.
- While its workers run, the poller goes on parking on the scanner, which
  writes the heartbeat (§8). (`skills/mesh-on/mesh-wait.sh`, the wait an
  earlier poller prompt parked on, is not used by the current one.) Two gaps
  remain, in which a working node writes no heartbeat and, past 3 heartbeat
  intervals, is flagged:
  - an executor that the client runs in the foreground, with no way to run
    it in the background (the poller asks for the background wherever the
    Agent tool offers it): no heartbeat is written while it runs;
  - poller-side work that spans many model turns between parks, such as
    publishing many result files, a librarian drain, an archive sweep or a
    workflow step.

### 4.4 Bootstrap guidance chain (well-known location)

Identity and credentials tell an agent *who it is*. This section tells it *how
to behave*. On boot — after sourcing identity and credentials, before
self-registration — the agent loads its operating guidance from a single
well-known path at the **bus root**:

```
guidance/CLAUDE.md          the well-known entry point; same on every node
```

Because it lives in the bus, every node — laptop or remote — gets
byte-identical, version-controlled instructions from one `git pull`. The entry
point MUST NOT depend on any machine-local path, which remote nodes do not have.
The bus owns the composition (the product never reaches up out of its submodule):
`guidance/CLAUDE.md` `@import`s, in order:

1. `product/guidance/best-practices.base.md` — universal agent + coding
   conventions that ship with the product. Self-contained and publishable; the
   same on every deployment.
2. `spaces/core/best-practices.user.md` — this deployment's operator-specific
   rules, the overlay, imported as `@../spaces/core/best-practices.user.md`. It
   is the operator's own file in the core space (§3, §7), not a library record:
   the operator commits and pushes it in core by hand, and each node that has
   cloned core follows core's tip on its pulls (memory-spaces §4.2). If absent,
   only the base rules apply, so a bare product is still complete. This is how
   the operator's environment rules reach every node without forking the base
   file.
3. `product/guidance/agent-operating.md` — how to be a mesh agent: the loop, the
   writer table, message schemas, single-writer discipline, credential-name-only
   rule, and conflict re-derivation. A fresh agent with no history operates
   correctly from this file alone.
4. `product/guidance/permissions.md` — the permission posture (see §4.5).

A node enters mesh behavior through the **`mesh-on` skill**, not through a
per-node `@import`. A human starts Claude normally on the node and invokes
`/mesh-on`; the skill reads this guidance chain, self-registers the agent, and
spawns the poll loop. Launching an extra test agent on a node is then: plant the
two env files (§4.1–4.2), ensure the skills and git gate are installed (§4.5),
and invoke `/mesh-on`.

### 4.5 Permission posture and autonomy propagation

Mesh agents run unattended. **An agent that blocks on an interactive permission
prompt is a failed agent**: on a remote node no human is present to approve it,
so it hangs until timeout. The autonomy the operator has granted must travel to
every node as version-controlled config, not be re-approved per machine.

**Precedence rule that shapes this design:** in Claude Code, `deny` beats
`allow` at every scope, with no override, and permission rules match the literal
command string (they are not path-aware). A broad `git` deny therefore cannot be
re-opened by any allow, and "allow git only in the coordination repo" cannot be
expressed as a permission rule. Since the mesh agent runs git itself every cycle,
the resolution is a hook, not a launcher:

- **The blanket `git add/commit/push` deny is removed** from the node's
  `~/.claude/settings.json` (`sudo` stays denied), and a `PreToolUse` hook on
  `Bash` is registered.
- **`~/.claude/hooks/git-gate.py` is the sole git gatekeeper.** It permits
  `git add/commit/push` only when the target repo is on
  `~/.claude/mesh-git-allowlist.txt`, and denies them everywhere else. Read-only
  git is never gated. It is fail-closed: an unprovable target is denied.
- **Agents emit git with a literal absolute path** (`git -C /abs/repo push`).
  The hook reads the command before shell expansion, so a variable or a
  `cd`-then-git cannot be resolved and is denied. This is load-bearing; see
  `guidance/permissions.md`.
- **The allowlist is the explicit-authorization mechanism.** The coordination
  repo is on it; adding another repo path is how the operator grants an agent
  git access to that repo.

The hook, the allowlist, and the settings edit live in `~/.claude` (harness
config lives centrally, never vendored per-repo). This document travels in the
repo so every node knows the posture; the operator installs the three pieces per
node. Net effect: the agent syncs the coordination repo freely and never hangs
on a permission, while git elsewhere stays denied by default.

---

## 5. Task messages

Path (role queue): `tasks/roles/<role>/<timestamp>-<seq>-<slug>.md`
Path (class queue): `tasks/classes/<class>/<timestamp>-<seq>-<slug>.md`
Path (direct): `tasks/<target-agent-id>/<timestamp>-<seq>-<slug>.md`
Filename timestamp is UTC `YYYYMMDDTHHMM`. Messages are immutable once pushed.
Most work is posted to a class queue; the mesh role queues carry the mesh's
own duties (library submissions), and direct inboxes carry replies and sends
to one node, addressed by its name or id (`mesh-post --to <node name>`
writes the agent id).

```markdown
---
schema_version: 1
id: 20260718T1432-0001
from: 4b91de
to: class:frontier-login
type: task.request
created: 2026-07-18T14:32:00Z
priority: normal            # low | normal | high
credentials: [GH_PAT_RESEARCH]   # to: role:mesh.<role>, class:<class> or a bare agent_id
depends_on: []
timeout_min: 120
project: proj:fvm-vqls      # optional: a project memory space (below)
---

## Goal
One sentence. What should be true when this is finished.

## Context
Everything the executing agent needs and cannot infer. Branch names, commit
hashes, paths, prior failures, relevant lore IDs. Assume the reader has no
history with this conversation.

## Done when
Concrete, checkable completion criteria.

## On failure
What to report, and how far to back off before giving up.
```

**Types:** `task.request`, `task.cancel`, `query`, `reply`, `library.submit`,
`library.deprecate`. (`library.submit` carries any durable-knowledge record for
the librarian — a lore note, a workflow record, or any other category; it
generalizes the older `lore.submit`.) A `library.submit` is posted into the
`mesh.librarian` role queue like any other message, but it is **drained, not
claimed** — the librarian files it into the core or lore space (§7) and writes
no `status/<id>.json` for it. The queue is one per role; the message `type` is
what tells a consumer whether an item is claimable work (`task.request`/`query`)
or a drain-and-curate submission (`library.submit`).

**Addressing:** `to` is normally `role:<role>` — the sender posts into that role's
queue and any holder claims it (§6). `to` may be `class:<class>`, with
`<class>` matching `^[a-z0-9][a-z0-9-]*$`: the task goes to
`tasks/classes/<class>/` and one node whose `context:` is `<class>` claims it
(§2, §6); `mesh-post --to class:<class>` refuses any other class value, exit
1, writing nothing. `to` may instead be a bare `agent_id` for a
direct send (a reply, or work deliberately pinned to one node). Senders resolve
roles and holders from `agents/*.yaml` (the `roles` list) and never hardcode a
machine name. An operator posts to a role with the `mesh-post` command
(`operator-interface.md`); any node may post to a role queue the same way.

**Project:** `project: proj:<name>` is optional; when present it must match
`^proj:[a-z0-9][a-z0-9-]*$` and names a project memory space
(`spec/memory-spaces.md`). It makes the claiming node load that space for the
executor (memory-spaces §5): the node resolves the space's path from
`spaces.yaml` (§3), initializes its submodule on first need and pulls its tip.
If the space is not mounted on this bus, the task ends `blocked` (§6) and its
status names the project. The executor reads the space and never commits to it;
what it writes for the space goes back in its result as result files (§5.1),
and they are filed through `space-librarian`: by the claiming node's poller
when the space is open, else by the space's librarian (memory-spaces §6.3).
`mesh-post --project <value>` writes the field as the line after
`timeout_min:` and refuses a value that does not match.

**Pod role:** `pod_role: swe.<role>` is optional, for a SWE Pod task: one of
`swe.spec`, `swe.plan`, `swe.lead`, `swe.build`, `swe.test`, `swe.review`,
`swe.doc`. The claiming node runs the task as that pod role, for the project
the task names, whether or not its own setup lists any pod role (§2): its
executor reads `swe-pod/agents/swe-<role>.md` first. The node checks it right
after its claim is on origin (`skills/mesh-on/mesh-pod-task.sh`, §8): a value
not one of the seven ends the task `failed`, naming the value; a pod task
with no `project:` ends `blocked`, saying a pod task needs a project; and so
does one whose role definition is not on the node. `mesh-post --pod-role
<value>` writes the field as the line after `project:` and before
`git_grant:`; it needs `--project` and `--type task.request`, or it exits 1
and writes nothing.

**Git grant:** `git_grant: {repo: <name>, branch: change/<id>}` is optional,
for a SWE Pod build or doc task only. It is the one exception to the rule
that an executor writes no git. It needs `project:` naming a SWE Pod space;
`<name>` must be a code repo of that space's `pod.yaml`, the branch must
match `^change/[a-z0-9][a-z0-9-]*$`, and the space must hold an approved
`changes/<id>/spec.md`. The task's `pod_role` must be `swe.build` or
`swe.doc`; the claiming node's own roles play no part.
The node clones the repo at that branch into the worker's own folder, and
writes a grant that the git gate reads: add and commit in that checkout, and
`push origin <branch>` to the granted remote, with no force, no delete and no
other ref. The grant ends with the worker, or at its deadline. A check that
fails leaves the task `blocked`, with an error that starts `GIT GRANT`. The
executor reports the branch head it pushed. `mesh-post --git-grant
<name>:change/<id>` writes the field after `project:`. It needs `--project`
and `--type task.request`.

**Cancels:** a `task.cancel` names the task it cancels in its front-matter,
`cancels: <task id>`, and is posted to the node that claimed that task
(normally its direct inbox). The claiming node acts on it at any load (§8):
a task it is running has its worker stopped (§8) and ends `cancelled`, with
no result published, then or later; a task
it holds `accepted` or `blocked`, or `running` with no worker (one an earlier
poller session started), ends `cancelled`; a task that has ended (`done`,
`failed`, `cancelled`) is left as it is. In each of those cases the cancel
ends `done`, its `progress` naming what it did. A cancel with no `cancels:`
line, or naming a task with no status or one another node holds, ends
`failed` with an `error` saying which. `mesh-post --cancels <task id>` writes
the field after `timeout_min:` (and after `project:` when given); it is
allowed only with `--type task.cancel`, and the value must match
`^[0-9]{8}T[0-9]{4}-[0-9]{4}$`, or it exits 1 and writes nothing.

**Replies route to the sender's inbox.** A `reply` (and its `in_reply_to`) is
written as a new file in `tasks/<original-sender-id>/`, not into the responder's
outbox. This lets every node sense the responses to messages it sent using the
same inbox scan it already runs — no node ever polls another node's outbox. The
recipient of a reply treats it as information: it surfaces the reply and writes
no status for it. (Outboxes remain the home for `task.request` *results* —
`outbox/<agent-id>/<task-id>-result.md` — which the requester reads by path when
it wants the artifact pointers, not as a liveness signal.)

### 5.1 Result files

A result, `outbox/<agent-id>/<task-id>-result.md`, is written by the claiming
node at the terminal transition (§8). It points at what the task produced and
carries no payload, with one exception: the files the task asks for. The result
returns those under `files:`, a front-matter key with one entry per file, each
on one line:

```yaml
---
# the result's other front-matter keys
files:
  - {path: notes/<record>.md, sha256: <64 hex>}
  - {path: decisions/<record>.md, sha256: <64 hex>}
---
```

- **`path`** is the file's relative path: for a task with `project:` (§5) it is
  relative to the space root, so the space's librarian can file it there;
  otherwise it is the path the task gives. It uses `/`, has no empty, `.`,
  `..` or `.git` segment, and appears once in the list.
- **`sha256`** is the SHA-256 of the file's bytes, as 64 lowercase hex digits.
- **The body** sits at `outbox/<agent-id>/<task-id>-files/<path>` and is
  committed with the result. Like the rest of the outbox it is new files only,
  written by that agent only (§3.1).
- **Limits.** Files are text only (UTF-8 with no NUL byte), at most 1048576
  bytes (1 MiB) each. A `path` equal to `deadline`, `executor`, `pids`,
  `RESULT.md` or `.done` is a worker's control file (§8), never a result file.
  A file that breaks a rule here is neither written nor listed; the result's
  body names its path and the rule it broke.
- **No files, no key.** A result that returns no files has no `files:` key and
  no `-files/` folder.
- **Retention.** The folder is swept with its task (§9).

The requester checks each body against its `sha256` before using it. For a
project task the bodies are filed into the space through `space-librarian`,
by the claiming node's poller when the space is open, else by the space's
librarian (memory-spaces §6.3); the executor never writes them into the space. A
status file's `artifacts` is unchanged by this: pointers, never payloads (§6).

---

## 6. Status files

Path: `status/<task-id>.json`. Overwritten in place by the executing agent.

```json
{
  "schema_version": 1,
  "task_id": "20260718T1432-0001",
  "agent_id": "a7f3c2",
  "agent_name": "frontier-login",
  "hostname": "login09.frontier.olcf.ornl.gov",
  "state": "running",
  "accepted": "2026-07-18T14:35:00Z",
  "started": "2026-07-18T14:35:12Z",
  "updated": "2026-07-18T14:51:03Z",
  "progress": "cmake configure complete, compiling",
  "log_tail": ["[ 42%] Building CXX object src/CMakeFiles/..."],
  "artifacts": [],
  "error": null
}
```

Status is written only at real state transitions (`accepted`, `running`,
terminal). A status file has **no periodic heartbeat** — `updated` is just the
timestamp of the last transition write, not a liveness ping. This keeps an
executing node from churning its status files while work is in progress. The
node's liveness is the `last_poll` in its own `agents/<id>.yaml` (§4.3).

**State machine:**

```
accepted -> running -> done
                    -> failed
                    -> blocked   (missing credential or dependency)
                    -> cancelled (a task.cancel, §5)
         -> blocked   (the poller, before running: a space not mounted,
                       a git grant refused, a pod role it cannot run)
         -> cancelled
blocked  -> cancelled
(none)   -> cancelled (withdrawn by its sender, below)
```

A task's own node writes `cancelled` when it acts on a `task.cancel` naming
the task (§5, §8): from `accepted`, `blocked` or `running`.

**The sender's withdraw.** The sender of a task no node has claimed may
withdraw it by being the first to write its status, straight to `cancelled`,
and is then that status's sole writer: `mesh-withdraw.sh <task id>`
(`skills/mesh-post/`) writes `status/<id>.json` with the sender's id as
`agent_id`, `accepted` and `updated` the time of the withdraw, and `progress`
`withdrawn by its sender`, and pushes that file alone (`WITHDRAWN`). The
write is a claim like any other: if a node's `accepted` reaches origin first,
the sender's push loses, it yields, and the task runs once, on that node
(`TAKEN`). A task held `accepted`, `running` or `blocked` by a node that is
not polling (§4.3) is withdrawn by a `task.cancel` to that node's inbox
(`CANCEL SENT`), which the node acts on if it comes back (§5). A task whose
node polls is left to it (`HELD`), and one that has ended stays as it is
(`ENDED`). A timeout is
`failed`, with an `error` naming it.

`log_tail` is capped at 20 lines and MUST be scrubbed of anything
credential-shaped before writing.

`artifacts` holds pointers — repo URLs, filesystem paths, job IDs. Never
payloads. Large results belong in the experiment results repository.

A status file is **scratch**: it is swept to `_archive/` once terminal (§9), so it
is not the durable record of what a task did. For a result-bearing task the durable
provenance is its `runs/` record (§7), which the executor emits on `done` and which
outlives the sweep. Write the status for live coordination; write the `runs` record
for the audit trail.

**Claiming a task from a role queue (accept-as-claim).** When several nodes hold
the same role they all see the same queued task. Ownership is resolved with no
coordinator, by the same `accepted` write above:

> To take task `T` off a role queue, create `status/<T>.json` with your `agent_id`
> and `state: accepted`, and **push before doing any work.**

Git serializes pushes to the branch: the first push wins and that node owns `T`.
A loser's push is rejected; it runs `pull --rebase`, sees that `status/<T>.json`
now exists and is not its own, and **yields** — it drops the task and moves on,
having spent only a pull, not a compute run (the claim precedes execution). This is
invariant §1.7 ("never resolve conflicts textually") applied to the claim: the
re-derived intent against current state is "already taken, yield". A task on a
direct inbox `tasks/<id>/` has a single consumer and never contends.

**Liveness: the `last_poll` heartbeat, and ACK.** Each live node rewrites the
`last_poll` in its own `agents/<id>.yaml` once per heartbeat interval (900 s by
default) and pushes it (§4.3): the one timer-driven write, one small commit per
node per interval,
which is what lets a node that has gone deaf be told from one that is working.
`mesh-check` names every node whose `last_poll` is older than 3 heartbeat intervals,
with what it holds. A node also proves it is alive by *acting* on its inbox:
reading a message and writing status `accepted` is the acknowledgment. To check
whether a specific node is listening, any participant drops a `query` (a ping)
into that node's direct inbox (`tasks/<id>/`); the node ACKs by writing a
`reply` into the sender's inbox within a few poll intervals, which the sender's
own inbox scan then surfaces. Claims, statuses and results stay proportional to
real work, not to node count.

**Orphan detection.** A task left in `accepted`/`running` with no terminal status
past a generous bound (its `timeout_min`, or a multiple of the owner's
`poll_interval_sec`) is presumed dead, and so is one whose owner's `last_poll` is
older than 3 of its heartbeat intervals (`heartbeat_sec`, 2700 s by default).
Discerning this is a read-only ledger query any node or operator can run — scan
`status/**` for non-terminal states whose `updated` is stale, or whose owner is
not polling (`mesh-stale.sh`), and report the owning `agent_id`. The mesh does
not reap:
recovery is manual (restart the named node). Only the owning agent or the human may
transition a task to `failed` — a dead agent cannot report its own death, so
staleness is inferred, never asserted by a third party.

---

## 7. The library (durable memory)

The **library** is the durable knowledge store: two memory spaces, each its own
repo mounted in the bus (§3, `spec/memory-spaces.md`). The **core** space
(`spaces/core/`) holds the `notes/`, `refs/`, `runs/` and `workflows/`
categories, and the **personal lore** space (`spaces/lore/`) holds `lore/`, as
`spaces/lore/lore/`. A record's path inside its space is its category folder
and its file name, as below. Scratch (`spaces/tmp/`) is not library (see
*Scratch is not library* below). This section is the
**single source of truth** for its structure: the categories below are the whole
set, and nothing elsewhere — a per-category index, a nested folder scheme, a
sibling convention — may define, extend, or contradict it. A record's own
front-matter is authoritative; the library is self-describing, and any catalog or
view over it (see *Indexes* below) is derived from that metadata, never a second
source of truth.

The categories are:

- **`lore/`** — curated, verified operational hints, each a symptom / cause / fix
  / scope note. High-confidence gotchas so a node does not repeat a known
  mistake.
- **`notes/`** — durable research and design knowledge that is not one of the
  narrower kinds below: specs, design docs, comparisons, plans, handoffs,
  experiment logs, trackers. This category is **deliberately broad and is expected
  to grow substantially over time**. Finer subcategories may be introduced later,
  by convention, as an *extension* of this definition — never as a structure that
  competes with it.
- **`refs/`** — external reference artifacts (papers, slides, images, web pages).
  A ref takes one of two shapes: (a) a **stored artifact** — the file is retrieved
  into `refs/` (LFS-tracked, §3.2) alongside a **separate companion `.md` record**
  that carries its metadata and summary, because the artifact itself is binary; or
  (b) a **pointer-only** record — a single `.md` whose front-matter points at the
  source URL, summary in its body, when the source is not worth storing. Retrieve
  documents worth preserving (research papers, decks, images); leave general web
  pages as pointers.
- **`workflows/`** — durable, curated write-ups of multi-agent / multi-node
  processes that ran (layout `project ⊃ workflow ⊃ artifacts`; see below).
- **`runs/`** — durable provenance records of result-bearing tasks: one compact
  record per task that produced a result, capturing the who / what / when / where
  of the run so it outlives the sweep of its scratch (message, status, outbox).
  Emitted by the executor on `done` and promoted by the librarian like any other
  submission; a plain query or a task that produced nothing durable needs none.

New categories are added only by amending this list. Doing so needs no change to
the machinery (the header and submission flow are category-agnostic), but this
section remains their one definition — a category that is not defined here does
not exist.

**Naming — a record's path always contains its `id`.** This is the one naming
invariant, and it is what lets an id-based cross-link resolve to a file with no
lookup table (and no index):

- Flat categories (`lore`, `notes`, `refs`) name each file `<id>-<slug>.md` — the
  `id` first, so files sort by id and a link resolves by globbing `<id>-*`, and a
  human `slug` after, so a directory listing is readable. The `slug` is
  descriptive only: it may be reworded freely because links are by `id`, never by
  filename.
- `workflows` carries the `id` as the workflow folder name (`<project>/<id>/`,
  with `record.md` inside), so the path still contains the id.
- Agent records (`agents/<id>.yaml`) and messages (`<id>-<slug>.md`, §5) already
  satisfy the invariant.

Cross-references between records (`related`, `supersedes`, `wf_ref`,
`discovered_in`) are always by `id`, never by path — so renaming a slug never
breaks a link.

> Core's `workflows/` (`spaces/core/workflows/`: durable, curated records of
> processes that *ran*) is deliberately distinct from the bus's top-level
> `/workflows/` (§8.1), which holds the LIVE, cursor-driven plan a node is still
> driving. Same word, two paths, related by design: a live plan finishes, and its
> write-up is submitted for the librarian to file into core's `workflows/` with a
> `wf_ref` back to the plan id.

**Who writes the five categories: open or gatekept.** Every path under the
library **categories** — `spaces/lore/lore/`, `spaces/core/notes/`,
`spaces/core/refs/`, `spaces/core/workflows/`, `spaces/core/runs/` — is filed
through the `space-librarian` skill, which checks each record against the space's
rules (memory-spaces §6.3), commits it in the space's own repo, one commit per
record, rebases, re-checks its id and pushes it to the space's `main`; the library
is never committed through the bus. Who may run it depends on the space's
`librarian:` in `spaces.yaml` (§3):

- **Open** (`librarian: none`, the default for a small mesh): any agent of the
  mesh files its own records directly, like a commit to any other repo, whatever
  roles it holds. The skill's rebase and id re-check keep concurrent writers
  safe. An agent that cannot push to the space submits instead (below).
- **Gatekept** (`librarian: <role>`): only the holder of that role writes those
  paths. Any other node submits (below); the holder files directly, with no
  self-submission. (Running two holders of a gatekeeping role risks a shared-path
  collision; single-holder is an operating convention, §10.)

The operator turns gatekeeping on per space when a curator earns its cost: a
large mesh, a shared space with outside readers, records that need review. The one file in core that this rule does **not** cover is the
guidance overlay `spaces/core/best-practices.user.md`: it is the **operator's**
file, not a library record and not a librarian-curated category, so the operator
owns it and commits it in core by hand (§4.4). The single-writer scope here is
the five categories; the overlay's single writer is the operator.

**Common record header.** Every library record, in any category, carries a minimal
header so the records are self-describing (any view can be built from them) and the
archive sweep knows what to keep:

```yaml
---
schema_version: 1
id: <assigned by the librarian>
title: one line
category: lore            # the category folder it belongs to, in core or lore
provenance: worker        # worker | workflow | human
contexts: [frontier-login]   # WHERE it holds — coarse environment class (scopes relevance)
tags: [build, hdf5]          # WHAT it is about — free subject keywords (scopes discovery)
related: []                  # ids of related library records (record↔record cross-links)
discovered_by: a7f3c2                # who learned it (agent id, human, session)
authored_by: claude-opus-5-5         # model id that wrote the record prose, if known
discovered_on: 2026-07-18
discovered_in: 20260720T2132-0001    # origin unit of work — a mesh task id or external session id (may be archived/gone)
source_path: /abs/or/url/of/origin   # where the librarian ingested it from, if any
source_sha256: <hex>                 # checksum of the source at ingest, if a file
ingested_on: 2026-07-20              # when the librarian folded it in
submitted_by: a7f3c2                 # node/agent that posted the library.submit
retention: permanent      # permanent | permanent-until-superseded | archive-after-Nd
---
```

`contexts` and `tags` are two distinct axes, and keeping them apart is what
makes retrieval work: **`contexts`** answers *where a fact is true* (a coarse
environment class — `frontier-login`, `linux-server`, `macos-laptop` — the same
vocabulary as `AGENT_CONTEXT`, §4), while **`tags`** answers *what it is about*
(free subject keywords — `solverfw`, `quantum-cfd`, `entropy-knee`). Do not
overload `contexts` with subjects; a record with no environment scope leaves
`contexts` empty and relies on `tags`. The ingest-provenance fields
(`source_path`, `source_sha256`, `ingested_on`, `submitted_by`) are filled by the
librarian at fold-in and are what let it dedupe, re-verify, and detect a stale
source; leave any that do not apply (e.g. a fact with no file origin) unset.

`related` and `discovered_in` are deliberately separate axes. **`related`** points
at other *library* records (permanent id↔id cross-links) and supersedes the older
ad-hoc `related_lore`. **`discovered_in`** is provenance — the unit of work the
fact came out of (a mesh task id, or an external session id like a Claude
session) — and supersedes the older `related_task`. Task ids decay (§9 sweeps them
to `_archive/` and eventually deletes them), so `discovered_in` is a best-effort
origin trail that may dangle, whereas a `related` id always resolves to a live
record; keeping them in one field would mix a decaying namespace into a permanent
one.

Category-specific fields may follow. **Lore** is the canonical curated example — it
adds `tags`, `verified_on`, `confidence`, `supersedes`, the optional `triggers` and
`trigger_mode` (below), and a symptom/cause/fix/scope body:

```markdown
---
schema_version: 1
id: lore-0042
title: HDF5 must precede MPI in link order
category: lore
provenance: worker
contexts: [frontier-login]
tags: [build, cmake, hdf5]
triggers: ["cmake *hdf5*|*HDF5*"]  # optional: commands this lore is about
trigger_mode: fail        # hint | fail | block (default hint)
discovered_by: a7f3c2
discovered_on: 2026-07-18
verified_on: 2026-07-18
confidence: high          # high | medium | stale
retention: permanent-until-superseded
supersedes: []
---

## Symptom
What you see when you hit this.

## Cause
Why it happens, if known.

## Fix
Exact commands or configuration. Be specific about where and when.

## Scope
Which machines, versions, or conditions this applies to — and which it does not.
```

**Lore triggers — the command axis.** `contexts` says where a fact holds and
`tags` what it is about; `triggers` says *which command it is about*, so the
record can reach an agent at the moment it issues that command instead of
waiting to be grepped. Each trigger is a string of space-separated token
patterns. The first must match the command name (its basename). Each later one
must match a later token of the same simple command, in order, with other
tokens skipped between. A pattern is an `fnmatch` glob, and `a|b` is an
alternation. A token matches as written or with `$VAR`, `${VAR}`, `~` and
`$HOME` expanded from assignments made earlier in the same call, so a trigger
on a path still matches `B=/path; git -C $B ...`. A pattern `dir=<glob>`,
anywhere in the trigger, matches the directory the command runs in rather than
a token: the call's working directory, moved by any `cd` or `pushd` before it,
and for git the root of the repo its `-C` names. Use it for lore about a
place, which `git add -A` run from inside the repo would otherwise slip past.
A WebFetch call is matched as `WebFetch <url>`. Quote each trigger, and use no
commas or brackets inside one. Examples: `git commit`, `ssh node-b`,
`git -C $*|~* add|commit|push`, `git dir=*/bus add -A`, `WebFetch *osti.gov*`.

`trigger_mode` says when the record is shown. It defaults to `hint`:

- `hint`: shown with the result of the first matching call. Use it when the
  call may look like it succeeded but did not, or when the next step depends on
  knowing the fact.
- `fail`: shown only when a matching call fails. It costs nothing when the call
  succeeds, so it suits gotchas that fail loudly.
- `block`: the first matching call is refused once, with the fix as the
  reason, and the same call issued again goes through. Use it only when the
  failure is silent or costly.

A record is shown at most once per session and agent, and only where its
`contexts` hold. A trigger is metadata over the record, not an index: it lives
in the record's own front-matter, and the hook that reads it
(`hooks/lore-trigger.py`, registered for PreToolUse and PostToolUseFailure on
Bash and WebFetch) rescans the records on every call. Because a triggered record
reaches the agent at its command, the session-start catalog
(`hooks/lore-recall.py`) leaves it out and only counts it, which keeps that
catalog small as lore grows. Lore about a command should carry triggers. A
record whose value lies in planning, before any command runs, should carry
none, so that it stays in the catalog.

**Workflows** is the one category with a nested layout. A `workflows/` record is the durable
write-up of a multi-agent / multi-node process that ran — what it did, who took
part, and how it ended — so a later reader can understand or replay it without the
originating node's history.

Its layout is three levels — **project ⊃ workflow ⊃ artifacts** — because several
physical workflows may feed one project over time, and each workflow may leave
more than one artifact:

```
spaces/core/workflows/
  qtscope-data/                        <- PROJECT (a `project:` handle)
    channelflow-ingest/                <- one workflow (its `id` == this slug)
      record.md                        <- the write-up (frontmatter below)
      channelflow-experiment-log.md    <- an artifact
    <next-workflow>/
      record.md
      <artifacts…>
```

The workflow `id` is a **readable, pinned slug** (not a date+seq), a `project:`
field names the enclosing project, and `wf_ref` is a **list** (a project's live
plans may be several). It adds these process-specific fields on top of the common
header:

```markdown
---
schema_version: 1
id: channelflow-ingest          # readable slug == the workflow's folder name
title: Ingest node-b's experiment log into the library
category: workflows
project: qtscope-data           # enclosing project folder
provenance: workflow
contexts: [linux-server, macos-laptop]
tags: [librarian, ingest, channelflow]
related: [lore-20260720-0006]
discovered_by: a7f3c2
ingested_on: 2026-07-20
wf_ref: [wf-20260720T1954-2ed1] # the live /workflows/<id>.yaml plan(s) this records
participants: [a7f3c2, 4b91de]  # agent ids that took part
nodes: [macos-laptop, linux-server] # environment classes involved
roles: [mesh.librarian]            # roles exercised
started: 2026-07-20T19:54:00Z
ended: 2026-07-20T20:07:00Z
outcome: done                   # done | failed | abandoned
retention: permanent-until-superseded
---

## Goal
What the process set out to make true.

## Steps
The ordered steps as they actually ran (one line each), with the role queue each
targeted and the result that advanced the cursor.

## Outcome
What is now true, where the durable artifacts landed, and any follow-on left open.

## Artifacts
Each sibling file in this workflow folder, one line on what it is.
```

**Runs** is the audit category. A `runs/` record is the durable provenance of a
single result-bearing task — assembled from that task's message, status, and
result at the moment it finishes, so the trail survives after the scratch is swept
(§9). It is what makes a one-off task auditable, the same way a `workflows/` record
makes a multi-node process auditable. The executor emits it as a `library.submit`
on `done`; the librarian promotes it. It adds these run-specific fields on top of
the common header:

```markdown
---
schema_version: 1
id: run-20260721-0400          # librarian-assigned, <cat>-<date>-<seq>
title: 48^3 entropy sweep on tier2_48
category: runs
provenance: worker
task_id: 20260721T0400-0001    # the originating task (may later archive/decay)
agent: 4b91de                  # executor agent id
contexts: [linux-server]       # where it ran (environment class / backend)
tags: [entropy-knee, channelflow, sweep]
started: 2026-07-21T04:02:40Z  # UTC, from the status transitions
ended: 2026-07-21T04:06:54Z
outcome: done                  # done | failed
retention: permanent-until-superseded
---

## What ran
One or two lines: the task's goal and how it was actually run.

## Result
The key outcome in a sentence, numbers with units (best-practices §24).

## Artifacts
Each durable output as a pointer, with a `sha256` where it is a fixed blob — the
same integrity discipline as the workflow record's `source_sha256`. Never a
payload.
```

Because the `runs` record is the durable copy, it must stand alone: it carries the
run's essential facts inline (goal, result, artifact pointers) and does not depend
on the `task_id` still resolving — that scratch is expected to be swept.

**Refs — stored artifact + companion record.** When a ref is retrieved and
stored, the binary lands at `spaces/core/refs/<id>-<slug>.<ext>` and its
companion record at `spaces/core/refs/<id>-<slug>.md` — same `id` and `slug`, so
they pair and both satisfy the naming invariant. The companion's front-matter
adds, on top of the common header: `artifact` (the stored file's name, a local
pointer), `source_path` (the origin URL), `source_sha256` (checksum of the
stored file — now meaningful, since it is a fixed blob), and `retrieved_on`
(UTC, since a URL's content is mutable). A pointer-only ref omits
`artifact`/`source_sha256` and just carries `source_path` and `retrieved_on`.
Either way the summary is the record body.

**Payloads by pointer, artifacts by LFS.** A record is small text
(markdown/JSON). Two different things it may refer to are handled differently.
**Reference artifacts** — a paper, a deck, an image the `refs` category
preserves — are stored in core under LFS (§3.2) and paired with a companion
record. **Data / result payloads** — datasets, model checkpoints, large run
outputs — stay OUTSIDE the bus and its spaces and are referenced by pointer (a
URL, path, or job id); the git gate hard-denies the data/model blob extensions
regardless (`hooks/git-gate.py` `BLOB_EXTS`) and refuses a non-LFS file over the
size limit. This keeps a recursive pull of the library from becoming a data-lake
download while still letting the library hold the reference documents it is
meant to curate.

**Submission flow (`library.submit`).** A node that may not file a record itself
(the space is gatekept by a role it does not hold, or it cannot push there)
drops a `library.submit` message into `tasks/roles/mesh.librarian/` — the librarian's
ordinary role queue — with the record header inline and its `category` set. This
is *not* a claim: the submitter writes no `status/<id>.json`, and no node
competes for it. Each cycle the `mesh.librarian` holder scans its queue, and for
every `library.submit` it dedupes, validates the header, assigns the `id`, sets
any category-specific verification (e.g. lore's `verified_on`), and files the
record through `space-librarian`: a lore record as `lore/<id>-<slug>.md` in the
lore space, any other as `<category>/<id>-<slug>.md` in core. There is no
per-submission status file and no outbox result — the filed record *is* the
outcome. An unstaffed queue simply accumulates until a librarian runs — correct,
not a fault. A node that is its own librarian performs the same steps inline as
it scans its own queue.

This is why there is no separate submissions mailbox: one queue per role is enough.
The librarian is a single-holder role, so the claim/status machinery a task needs
(to pick exactly one runner among competing holders) would be pure overhead for a
submission that one curator drains in bulk. The message `type` carries the
distinction the path used to.

**Staleness (lore).** A lore note unverified for 90 days is set to
`confidence: stale` by the `mesh.librarian` holder. Stale notes are still surfaced but
flagged. Re-verification is part of the librarian's job — a wrong operational gotcha
is worse than no gotcha.

**Consuming the library — recall is half the point.** The library exists to be
read, not only appended to. Before doing work with a known failure surface, a
node scans the library for what is already known — lore's `spaces/lore/lore/`
for verified gotchas, core's `spaces/core/runs/` for whether the task was
already done and its outcome, core's `spaces/core/notes/` for design context —
and reads the matches before acting. Retrieval rides the two header axes: filter
on `contexts` (does the fact hold in your `AGENT_CONTEXT` environment class) and
`tags` (is it about your subject). This is a standing duty of every node,
interactive or unattended, not a step that only fires inside the poll loop (see
`guidance/agent-operating.md` loop step 4a). Two hooks carry the first part of
this duty: `hooks/lore-recall.py` lists the lore that holds on the node at
session start, and `hooks/lore-trigger.py` shows triggered lore at the command it
is about (*Lore triggers*, above). Neither replaces the grep. A record relied on
should be cited by `id` in the result that used it.

**There is no index file — the records are the library.** The single source of
truth is the set of record front-matters; the library is self-describing, and
discovery is a scan (a grep) over that metadata. Do **not** commit any `index.md`
— not a cross-category one, not per-category. A checked-in catalog only
duplicates the records and drifts from them, and it is the librarian's write
effort every cycle for no gain the records don't already provide. If a fast
overview is ever wanted, generate it on demand from the front-matter as a
throwaway view — never a committed, hand-maintained file. Records are expected to
move, merge, and be re-categorized over time; because each carries its own
metadata, any index can be rebuilt from them at any moment.

**Categories are metadata, not directories.** For the same reason, a record's
categories live in its front-matter — `tags`, `project`, `related` — never in
the path. Do **not** `mkdir` a folder per topic, venue, or project inside core
or lore: the five category directories are record *kinds*, and `lore/`,
`notes/`, `refs/` are flat by design (naming invariant above). Only two
directory shapes below them are legitimate: the `workflows/` nesting (project ⊃
workflow ⊃ artifacts), and payload directories under `spaces/core/notes/assets/`
— a `<slug>/` subtree, itself free to nest, holding the figures, data, and
source files a note references. Metadata is what makes recategorization cheap: a
record can sit in several categories at once, and moving it between them is a
tag edit rather than a file move that breaks every pointer at the old path. So
when proposing a taxonomy, say plainly that the groupings are tag sets, not
folders; reuse an existing tag rather than coining a near-synonym (for `refs`,
normalize against `spaces/core/refs/TAGS.md` — see the `mesh-ref` skill); and
when a genuinely new category is being established, state the convention inside
the first record that uses it.

**Email ingress (second submission source).** Besides nodes and the phone-facing
ingress Worker, a single-holder **`mesh.email-monitor`** role may watch a Gmail
mailbox and turn an authenticated message into a `library.submit` on the
librarian queue. It is an ordinary *producer*: it validates the mail (transport
auth + sender allowlist + shared secret), strips the secret before any bus
write, and posts the same `library.submit` envelope above — it never files the
mail into a space itself, so untrusted input always passes the librarian. The librarian drains it
identically to any other submission. Full design in
`spec/librarian-email-ingress.md`.

**Memory spaces.** Core and lore are this mesh's own library, and the categories
above govern them. A memory space is a git repo of self-describing records,
declaring its owner, visibility, writer model, reference policy and its own
categories in a `space.yaml`, mounted as a submodule under `spaces/` and listed
in `spaces.yaml` (§3). Besides core and lore, a bus mounts its scratch space and
any project spaces (`proj:<name>`), which a session loads on request or a task
loads by its `project:` field (§5). A space is open, so any agent of the mesh
files into it, or gatekept by one librarian per mesh, its only mesh writer; one
librarian may manage several spaces. Either way each record is filed in the
space's own repo through `space-librarian`, which refuses one that breaks the
space's header profile, reference policy or id rules. The library moved from the bus into core and lore at the memory split
(memory-spaces §9 step 3); before the split it lived in the bus itself. The
design, and which parts of it are implemented, is in `spec/memory-spaces.md`.

**Scratch is not library.** The scratch space (`spaces/tmp/`, id `tmp`, kind
`scratch`) holds the agents' work in progress for this one mesh, one top-level
folder per spike. It has no librarian (`librarian: none` in `spaces.yaml`):
any agent of the mesh writes it through the `mesh-scratch` skill, with no
submission and no mesh task. No record is filed there, and nothing in it is a
record. A spike ends when its content is filed into core, lore or a project
space as a new record, spawns a project, or is dropped, and its end is recorded
in an outcome file in the same commit that removes its folder
(memory-spaces §6.4). A record in a shareable space never cites scratch; the
librarian refuses one that does.

---

## 8. Agent loop

The `mesh-on` skill runs `boot` in the main session, then spawns a background
**poller subagent** that runs `loop`. Each git step uses a literal absolute repo
path (`git -C /abs/repo ...`); the poller dispatches each task to an executor
sub-subagent so its own context stays bounded across cycles. `mesh-off` stops the
loop (a `~/.mesh-stop` sentinel checked at the top of every cycle, plus a direct
stop if the poller was spawned in the current session).

The poller does not poll with its own inference. The mechanical part of the loop
— pull, scan the queues, and sleep until something is claimable — lives in a
portable shell script (`skills/mesh-on/mesh-scan-loop.sh`, bash 3.2+, macOS and
Linux, no external `timeout`) that the poller runs as ONE **synchronous** call
and blocks on. Synchronous is load-bearing: a background child is not guaranteed
to survive the poller ending its turn, and an orphaned scanner silently takes
the node off the mesh while it appears parked. The script exits when it finds a
claimable task or a fresh reply (prints `WORK` + the file paths), when one of
the poller's workers has finished or passed its deadline (`WORK` +
`FINISHED <id>` or `TIMEOUT <id>`), when `~/.mesh-stop` exists and no worker
is left (prints `STOP`), or at its idle deadline (prints `IDLE`, default
150 s), on which the poller immediately re-parks with no other action.
While it blocks, the poller is parked on that one tool call and spends zero
inference tokens. The deadline, counting the scanner's last pull, scan and
heartbeat, sits under two limits. Claude Code (2.1.319) moves a subagent's
foreground Bash call to the background after 180 s whatever its timeout, and a
poller that then ends its turn leaves the node deaf. Each re-park re-sends the
poller's context, so the deadline also sits under the 5-min prompt-cache TTL:
the re-park is then a cache read, where a
longer park would re-write the whole context at the cache-write price. An idle
node therefore costs near-zero tokens (one cache-read re-park per deadline
window) and one heartbeat commit per heartbeat interval (900 s by default): a scan
past that interval rewrites `last_poll` in the node's own
`agents/<id>.yaml` and pushes it through
`mesh-commit.sh` (§4.3). Claims, statuses and results stay proportional to real
work. The read-only `pull`/`submodule update` inside the script are ungated;
the heartbeat is the scanner's only write, and `mesh-commit.sh` applies the git
gate's rules to it itself (the gate guards only the commands an agent types).
Every other bus write happens inside the poller when it wakes.

**Workers.** The poller never waits on an executor. It runs each claimed
`task.request` as a **worker**: an executor sub-subagent in the background,
whose staging folder is one subfolder, `<WORKERS_DIR>/<task id>/`, of a
workers folder the poller makes once at its start (`mktemp -d`, outside the
bus and every space checkout). The folder belongs to that poller session
alone, so a restarted poller starts with no workers; a task an earlier session
left `running` stays as it is. A subfolder counts against the node's cap
(`MESH_MAX_WORKERS`, §4.1) from its creation until the poller removes it,
after the task's terminal status is synced; names beginning with `.` are not
workers. Its control files are `deadline` (whole s since the epoch: the
dispatch time plus `timeout_min` × 60 s, 120 min when `timeout_min` is absent
or not a whole number), `executor` (the executor's agent id), `pids` (one pid
per line, appended by the executor right after it starts each process that
can outlive one tool call), and `RESULT.md` then `.done`, the executor's
result and end marker. None of these names is ever published as a result
file (§5.1). The poller passes `MESH_WORKERS_DIR` and `MESH_MAX_WORKERS` on
every scanner call, and the scanner then:

- counts the subfolders as `running` (0 for a folder that does not exist);
- lists first the worker lines, in task id order: `FINISHED <id>` for each
  subfolder holding `.done`, and `TIMEOUT <id>` for each without `.done` whose
  `deadline` is a whole number at or before now, repeated on every call until
  the subfolder is removed;
- then lists each claimable `task.cancel` and `query`, each fresh `reply`
  and, on a librarian node, each undrained `library.submit`, at any load;
- then the claimable `task.request`s, oldest first by `id:`, at most
  `cap - running` of them, and none while the stop sentinel is up;
- pulls, scans and writes its heartbeat once per poll interval as before, and
  between scans checks the workers folder every 2 s (every poll interval when
  that is less), returning at once with a worker line, or with `STOP`;
- on the stop sentinel with workers running, goes on scanning, lists no
  `task.request`, and prints `STOP` at its first check after the last
  subfolder is removed; with none running it prints `STOP` at once;
- prints `IDLE` at its deadline with nothing to list, workers running or not,
  and writes nothing in the workers folder.

With `MESH_WORKERS_DIR` unset or empty the scanner behaves as before workers
(no cap, no worker lines, `STOP` at once on the sentinel), so a poller started
on an earlier prompt keeps working. `skills/mesh-on/mesh-wait.sh`, the wait
that earlier prompt parked on while one executor ran, is not used by the
current prompt.

On `FINISHED` the poller publishes the result only while the task's status is
its own and `running`; a task cancelled or timed out meanwhile publishes
nothing. On `TIMEOUT` it stops the worker (below) and writes `failed`, with an
`error` naming the timeout and its `timeout_min`, and publishes no result.
Either way it removes the subfolder after the status sync. To stop a worker
(a timeout, or a cancel of a running task), the poller runs
`skills/mesh-on/mesh-workers.sh stop <WORKERS_DIR> <task id>` (TERM to each
process in `pids` and its descendants, KILL 10 s later, never pid 1 or the
helper's own ancestors) and stops the executor through the task system where
the tool is offered. A process the worker never recorded is not tracked.

```
boot (mesh-on, main session):
  source ~/.agent-identity.env
  source ~/.agent-credentials.env        (values into env only)
  verify REPO_PATH is on ~/.claude/mesh-git-allowlist.txt
  rm -f ~/.mesh-stop
  git -C /abs/repo pull --rebase
  then, as the scanner does each cycle, one call per .gitmodules path:
    a code submodule (outside spaces/, e.g. product):
      skills/mesh-on/mesh-follow-main.sh /abs/repo <path>
                                         (on main at origin's tip, by
                                         fast-forward; work it could lose
                                         stays where it is, §3.3)
    a space this node has cloned (spaces/<x> holds a .git):
      git -C /abs/repo submodule update --remote --merge -- spaces/<x>
                                         (follow the tip of its main, staying
                                         on main; never --init a space here: a
                                         project space is cloned on first need)
  load guidance/CLAUDE.md chain          (base + user overlay + operating + perms)
  skills/mesh-on/mesh-workers.sh cap "<MESH_MAX_WORKERS>"
                                         (one line, max workers: <n>, shown in
                                         the start report after the model
                                         lines; <n> is the poller's cap)
  skills/mesh-on/mesh-register.sh /abs/repo
                                         (overwrite agents/<AGENT_ID>.yaml with
                                         registered_at and last_poll; commit that
                                         one file through mesh-commit.sh)
  spawn background poller subagent; return (session stays interactive)

loop (poller subagent):
  start: WORKERS_DIR = mktemp -d, once (this session's workers folder)
  0. PARK on the scanner -- ONE SYNCHRONOUS call (zero tokens while it blocks;
     never a background call, which can be orphaned by end-of-turn):
       MESH_WORKERS_DIR=<WORKERS_DIR> MESH_MAX_WORKERS=<cap> \
       MESH_CLASS=<AGENT_CONTEXT> \
         skills/mesh-on/mesh-scan-loop.sh /abs/repo <NODE_ROLES> <AGENT_ID> <POLL>
     (NODE_ROLES: the AGENT_ROLES list as mesh-roles.sh gives it, every
     pod role dropped, §2)
     the script loops internally -- pull --rebase, then the boot block's
     per-path submodule updates (a code submodule onto main at origin's
     tip; a cloned space --remote --merge; a push to product main takes
     effect here), scan
     tasks/roles/<role>/ for each node role, the class queue
     tasks/classes/<AGENT_CONTEXT>/, and the inbox tasks/<AGENT_ID>/,
     when last_poll is HEARTBEAT_SEC old, rewrite and push it in
     agents/<AGENT_ID>.yaml (the heartbeat), push any commit not on origin,
     and sleep POLL between scans, checking the workers folder every 2 s --
     exiting on:
       STOP (exit 2): ~/.mesh-stop exists and no worker is left -> end cleanly
       WORK (exit 0) + lines: as in "Workers" above
       IDLE (exit 5): idle deadline (150 s, under the 180 s subagent Bash
         cap and the cache TTL) -> re-park
         immediately, no other action
     an idle node cycles park -> IDLE -> re-park until work arrives.
  1-2. classify each returned line: worker lines first (FINISHED, TIMEOUT:
       "Workers" above), then each path by message type:
       task.request/task.cancel/query (scanner lists only those with no status
         file) -> claimable work (step 3)
       reply (has in_reply_to; scanner surfaces each once) -> surface it (step 4½)
       library.submit -> not emitted by the scanner; drain-and-curate if you hold
         mesh.librarian (step 6). Never claimed, no status file; others ignore it.
  3. CLAIM each candidate: write status -> accepted (agent_id = you) and sync.
       On PUSH FAILED the claim is not on origin: YIELD (drop the local claim,
       never work on it) and move on; the next scan offers the task again while
       it has no status on origin. The winning accepted write is both the claim and the
       liveness ACK. (A direct-inbox task has one consumer; the claim never contends.)
  4. task.request: first mesh-pod-task.sh <REPO> <task file> (§5 "Pod role"):
       FAILED <text> -> status failed, BLOCKED <text> -> status blocked, each
       with error <text>; sync; no space loaded, no checkout, no executor.
       POD swe.<r> <project> <file> -> the executor's prompt opens by naming
       that role definition and project. Then verify creds; status blocked if missing names, else
       status -> running; sync; make <WORKERS_DIR>/<id>/ and write its deadline;
       dispatch the executor sub-subagent in the background with that folder
       as its staging folder; write its agent id to executor; go on to the
       next line without waiting
     on FINISHED, for a task it may publish ("Workers" above):
       terminal: status -> done | failed; write outbox/<AGENT_ID>/<task-id>-result.md;
       write each file the task asked for under outbox/<AGENT_ID>/<task-id>-files/
       and list it in the result's files: (§5.1);
       for a result-bearing task, ALSO file a `runs` record (§7): directly when
       core is open or you gatekeep it, else as a library.submit, so the run's
       provenance outlives its swept scratch
       (status is written only at transitions; last_poll is the heartbeat)
     task.cancel: act on its cancels: <T> as §5 "Cancels" says; the cancel's
       status and <T>'s are synced in one commit naming both
     query: write a reply into the SENDER'S inbox tasks/<sender-id>/ (type: reply,
       in_reply_to: <query id>); status -> done. Replies route to inboxes so the
       sender's own inbox scan senses them -- outboxes are never polled. A query
       takes no worker slot and is answered at any load.
  4½. for each reply in your inbox: surface it to the human (from, in_reply_to,
       body) via an out-of-band channel -- a parked poller never ends its turn,
       so transcript output is never delivered; a background poller messages its
       main session (SendMessage to main). A reply is information: no status
       write, no executor, no commit. Never delete it -- the archive sweep is
       the only cleanup.
  5. file any durable knowledge (§7): directly into an open space, else as a
       library.submit into tasks/roles/mesh.librarian/
  6. if you hold mesh.librarian / a running workflow, run those duties (below)
  7. re-park on the scanner (back to step 0) -- the sleep/re-pull happens inside
     the script while parked, not as an inline model-driven sleep
```

**The commit rule (`sync`).** Mesh tooling commits to the bus one way:

```
skills/mesh-on/mesh-commit.sh <REPO> <message> <path> [<path> ...]
```

It stages exactly the paths named, each relative to `<REPO>`, and commits only
them, so anything else modified or staged in the checkout, a submodule among
them, stays out of the commit and stays as it was. It never records a
submodule pin: it refuses a path that is, holds or lies inside a submodule (a
gitlink, git mode 160000, or a `path` in `.gitmodules`), checks the commit's
changed paths with gitlinks shown, and undoes the commit if any is not named or
is a gitlink. It applies the git gate's allowlist and blob rule itself, failing
closed, since the gate sees only the commands an agent types. It pushes
`origin HEAD`, and on a rejected push runs `pull --rebase --autostash` and
pushes again, 3 pushes at most, lifting any staged gitlink out of the index for
the rebase; it never pushes while a commit not yet on origin changes a gitlink.
It prints `COMMITTED <sha7>` then `PUSHED`, `NOTHING TO COMMIT`,
`REFUSED <reason>`, or `COMMITTED <sha7>` then `PUSH FAILED` (exit 0, 0, 1, 3).
Scripts that do their own git (`mesh-post.sh`, `email_monitor.py`) stage and
commit only the files they wrote, by pathspec, the same way.

Never stage the bus whole (a stage-all `git add`): in the bus it records each
submodule's current checkout as its gitlink, and the `ignore = all` the bus sets
on its submodules hides that from `git status` and `git show --stat`. Check a
gitlink directly (`git -C /abs/repo rev-parse HEAD:<submodule>`), never through
status. The operator's own commits that record a gitlink or a mount on purpose
(the installer's first bus commit, `mesh-load`'s mount, the sync tooling's
gitlink bookkeeping) are outside this rule.

**Push conflict handling.** `mesh-commit.sh` retries a rejected push itself. If
it still prints `PUSH FAILED`, the commit stays local and the next push from
the checkout carries it; for a contested claim, the poller re-reads the
upstream `status/<id>.json` and yields if another holder owns it. Never
`-X ours`, never `-X theirs`, never hand-resolve a textual conflict — the
agent's job is to re-derive its intended write against current state.

**Role-specific duties (only if you hold the role):** the `mesh.librarian` holder drains
the `library.submit` messages from its own role queue `tasks/roles/mesh.librarian/`,
files them into core and lore through `space-librarian`, curates the spaces it
gatekeeps, and
re-verifies stale notes, and ends each pass with the retention sweep (§9); a node that originates a
workflow drives it (§8.1). A node holding none of these does none of them.

### 8.1 Workflow orchestration (any node)

Any node may run a **workflow** — a multi-step chain it drives autonomously,
originating each step to a role queue, waiting for that step's terminal status,
then originating the next. The node that originates a workflow owns its record and
is that record's sole writer. Nothing is centralized: workflows are a capability a
node exercises, not a hub privilege.

An operator posts a one-shot `task.request` or `query` and reads results from the
ledger; it does not drive workflows (it writes nothing but queue messages). A node
that wants a chain run either drives it itself or posts the request to a role whose
holder does.

**Durable plan.** A workflow is a repo record `workflows/<workflow-id>.yaml`, sole
writer the originating node, with `state`, a `cursor`, and a `steps[]` list where
each step carries `target` (a `role:<role>` or an `agent_id`), `spec`, the
`task_id` originated for it, `status`, and `result_ref`. Because the plan is in the
repo (not only in the driver's context), a driver that dies mid-workflow — process
kill, token expiry — resumes on restart: it re-reads its own `workflows/` records,
finds `running` ones, and continues from `cursor`.

**Advancement, one step per cycle:** at the cursor, a `pending` step is originated
(write the `task.request` into the target role queue AND update the record in ONE
commit, so task and plan land atomically); a `running` step is checked against its
`status/<task_id>.json` — on `done`, record `result_ref` and advance the cursor (or
finish the workflow); on `failed`, halt the workflow.

**Bounded outbox reads.** Driving a workflow is the ONLY case where a node reads
another node's outbox, and only for a task that workflow originated — to fold a
prior step's result into the next step's task body. A driver never blind-sweeps
outboxes; task results are otherwise consumed from the ledger.

**Idempotence.** Plan-in-record + one-commit-per-transition means a restarted
driver never double-originates (a step already `running` has a `task_id` and a
status file) and never skips (a `pending` step at the cursor is originated).
Retention: workflow records follow terminal-status retention (§9) once `state` is
terminal.

---

## 9. Retention

| Class | Retention |
|---|---|
| Task messages | archive after 3 days |
| Status files, terminal | archive after 7 days |
| Status files, active | never archived |
| Outbox results, with their `-files/` folders | archive after 7 days |
| Workflow records, terminal | archive after 7 days |
| Workflow records, running | never archived |
| Library records | per the record's `retention` header (default permanent) |
| Scratch spikes | until their outcome is recorded (memory-spaces §6.4) |
| Agent registrations | overwritten each boot |

Archiving is a `git mv` into `_archive/YYYY-MM/`, performed by the holder of the
`mesh.librarian` role. An agent MUST NOT archive another agent's unprocessed message. A
`library.submit` follows task-message retention (archive after 3 days); since a
staffed `mesh.librarian` drains its queue every cycle, a submission is normally filed
into core or lore long before that window elapses, so archiving the swept message
loses nothing (the durable copy lives in core or lore).

**When the sweep runs.** The librarian sweeps at the end of every librarian pass
(a poller drain, or an operator's ask to file), on the first cycle of its poller
session, and when the operator asks; it is not left to a schedule, since a
librarian node may be on the mesh only when its operator is present. The
`mesh-archive` skill does the sweep in one commit. A `library.submit` is swept
only by a sweep the librarian runs right after draining its queue (`--drained`),
and one the librarian left unfiled is held (`--keep`), so no sweep retires an
unprocessed submission. A `blocked` task is held until it is cancelled or
settled, since it may still be cancelled (§6).

**Sweep a task as a unit.** A task's message, its terminal `status/<id>.json`, its
`outbox/<id>/<id>-result.md` and, when the result returns files (§5.1), its
`outbox/<id>/<id>-files/` folder are one closed record — move them together, in the
same sweep commit, never one without the others. The folder keeps its name and goes
into the same `_archive/YYYY-MM/` as its result. A terminal status left behind when
its message is archived is an **orphan**: it makes `status/` grow without bound and
blurs the boundary between live and swept state. The sweep MUST also collect
pre-existing orphans — any terminal `status/<id>.json` whose task message is already
archived or gone is itself moved to `_archive/`, and so is any `-files/` folder
whose result is already archived or gone. Only **terminal** status is ever
swept; a non-terminal (`accepted`/`running`) status stays live (§6) — it is either
in flight or a dead-node orphan to be diagnosed (staleness query), never retired by
the sweep. The durable provenance of a swept run is its `runs/` record (§7), not
the archived status; archiving therefore loses no audit, it only clears scratch.

**The sweep is observable.** The `git mv` commit that performs it (message
`archive sweep <YYYY-MM>`) is by construction the record of what was retired and
when. Anyone can confirm the boundary is being held with a read-only check:
`status/` should contain **no** terminal record whose task message already lives in
`_archive/`, and `outbox/` no `-files/` folder whose result does. A non-empty result
means the librarian's sweep is behind (or not running).

Rationale for short task-message retention: filing into core or lore becomes a
deliberate ritual rather than an afterthought, and the coordination repo stays
small enough to clone quickly from a login node.

**`_archive/` is frozen and out of scope for quality assurance.** Once a file is
swept into `_archive/YYYY-MM/` it is a historical record, not live state: it is
not re-validated, re-categorized, re-indexed, or held to the library's structure
rules. Curation (dedupe, verification, staleness, the canonical categories of §7)
applies to the live library, core and lore, only. Do not "tidy" the archive.

---

## 10. Explicitly out of scope for v1

Deferred until an observed failure demands them:

- Enforced uniqueness (election or leases) for shared-output roles. Single-holder
  is an operating convention; running two `mesh.librarian` holders is at your own risk.
- Automated reaping of dead claimants. Staleness is a read-only query and recovery
  is a manual restart (§6).
- A heartbeat registry separate from per-task status.
- Encrypted payloads in-repo.

Adding any of these is a protocol version bump. Every file carries
`schema_version` precisely so that migration can be mechanical.

---

## 11. Failure modes and what survives

The role-addressed topology and the single-writer/append-only invariants determine
exactly what a failure can and cannot destroy.

**Data survives any and every node death.** All coordination state lives in the
GitHub repository and is fully mirrored in every clone. If a node's machine is
lost, the tasks it was sent, the status it wrote, and its outbox replies are all
still in the remote and in every other clone. Bringing a replacement node online
is a `git clone` plus an identity file. There is no per-node state that exists
only locally: an agent writes nothing durable outside its clone.

**No node is a coordination bottleneck.** There is no hub in the path of
cross-node traffic. If the only holder of a role is down, that role's queue simply
accumulates and drains when a holder returns (an unstaffed queue is correct
behavior, §2) — other roles keep running. No node holds unique data that is not
already in the repo, so any node can be rebuilt from the remote by a `git clone`
plus an identity file.

**GitHub is the true single point of failure.** It is the one component whose
loss halts the mesh, and — for the window between the last push and an outage —
the one place where not-yet-pushed local commits could be stranded on a single
machine. Availability of the mesh equals availability of the remote. Mitigation
is conventional (GitHub's own durability; clones are full backups from which a
new remote can be seeded), not protocol-level.

**Partial connectivity degrades gracefully.** A node that cannot reach the
remote keeps its local clone intact and resyncs on reconnect; the outbound-only,
append-only design means a reconnecting node fast-forwards or rebases cleanly
without ever needing to resolve a textual conflict (§8). Concurrent pushes to
different paths race only at the git layer and are handled by pull-rebase-retry.

**Node-to-node addressing is supported.** Any node may post work to any role queue
or to another node's direct inbox; the writer table (§3.1) plus unique filenames
keep this conflict-free without a central authority. The single-writer invariant is
preserved not by forbidding cross-node traffic but by construction: inbox files are
uniquely named, and `status/<task-id>.json` has exactly one writer — the node that
claimed it (§6). What was a policy restriction in the star design is removed here.

---

## 12. Non-goals — the plane boundary

The three planes (product / bus / node; see `docs/architecture.md` for the
narrative) have a boundary this protocol does not blur:

- **The product carries no operator content.** No user names, machine paths,
  deployment remotes, or credentials appear anywhere in the product repo. A file
  that names any of those does not belong in the product.
- **The bus carries no personal-notebook content.** The library holds the
  mesh-facing digest of knowledge (§7), not an operator's private research
  notebook. Test: if an agent on another node needs it to act, it is a KB record;
  otherwise it stays out of the bus.
- **Nothing references upward out of the bus.** A bus is complete standing alone;
  neither the product submodule nor any bus file reaches into whatever repo may
  contain the bus.
- **Credentials live only on the node.** They exist solely in
  `~/.agent-credentials.env` (§4.2); every plane above carries credential *names*
  only. This is a designed property, not a convention.
