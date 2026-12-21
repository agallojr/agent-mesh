# agent-mesh

The Agent Mesh is a team of ***Claude Code agents*** spread across your own machines - a laptop, a Linux server, an HPC login node - that may or may not be able to reach each other directly. They coordinate through a private git repo, the ***bus***: tasks, claims, statuses and results are plain files, pushed and pulled with git. 

Work is addressed to ***environment classes***, to the mesh's own ***roles*** or to a node by name. Each node registers its class, such as `linux-server`, and the mesh roles it holds, such as `mesh.librarian`, and one node of the class, or the node holding the role, claims the task and runs it, so a job that needs a GPU box or a cluster login simply goes to a class only those machines have, or to the one node by name. A SWE Pod task names its pod role in the task itself, so any node of the class its project places that role on can run it. You, the human ***operator***, steer from any Claude session, at a workstation or on a phone.

The mesh ***remembers***. Durable knowledge lands in memory spaces the bus mounts, each its own git repo: a library of notes, references and run records, a set of verified operational gotchas that reach an agent at the very command where they matter, and a scratch area for work in progress. A project can carry its own ***Project Space*** too - that is where the [SWE Pod](https://github.com/agallojr/swe-pod) keeps its specs, plans and tests for a given project effort.

The mesh is driven in ***natural language*** - "post to role build: run the nightly export", "what's new on the mesh?", "load the my-project space and let's continue working on it". Skills turn the words into well-formed files and git commits; there is no command set to learn.

An idle node costs almost nothing: its poller parks on a shell loop that spends zero inference tokens until there is work to claim.

This repo, agent-mesh itself, is the product - protocol, skills, git gate, templates and installer - and it is public. Your mesh is an additional private bus repo that mounts the product as its `product/` submodule; every node keeps it on `main` at origin's tip, so a push to product `main` is a mesh-wide upgrade. Project Spaces are also initially private to the user.

Agent Mesh is similar to but not quite the same as other multi-agent frameworks ([`docs/positioning.md`](docs/positioning.md)). It was written for self, offered as-is, and fully expected to be superseded by something else and better, and soon.


## Mesh Roles

A role is a queue, `tasks/roles/<role>/`, and the unit of addressing. A node
may be assigned many roles and a role may be held by many nodes; when several hold
it, exactly one claims each task.

- **Node** - a machine running Claude Code with an identity file,
  `~/.agent-identity.env`, whose `AGENT_ROLES` lists its roles and whose
  `AGENT_CONTEXT` is its environment class. A node is addressed by its name
  or id through its own inbox, whatever roles it holds. It holds only the
  mesh roles below, one node each, or none. Pod roles (`swe.*`) come from
  the task (`pod_role:`), never from a node's setup, and the operator's own
  roles (`user.*`) are agents kept in core, not node roles.
- **`mesh.librarian`** - one node. Sweeps finished task traffic into
  `_archive/`, its sole writer, and files the submissions queued for it. It
  is the only writer of a space only when `spaces.yaml` makes it that space's
  gatekeeper; by default a space is open to every agent.
- **`mesh.email-monitor`** - one node. Turns mail to the librarian's mailbox
  into library submissions.


## Installation

```sh
git clone https://github.com/agallojr/agent-mesh
agent-mesh/install/install.sh --bus https://github.com/<owner>/agent-mesh-<mesh>
```

If the bus repo has commits, this machine joins that mesh. If it is empty or
does not exist, the script starts a new mesh. It shows a plan and asks once,
then creates any missing private repos with `gh` (the bus, `<owner>-core`,
`<owner>-lore` and `agent-mesh-<mesh>-tmp`), seeds and pushes them, and makes
this machine the first node. Either way it ends with a readiness check, and
`/mesh-on` in Claude Code starts the node.

Options you might want: `--roles mesh.librarian,mesh.email-monitor`
(defaults: `mesh.librarian` for a new mesh, none for a joining node), `--token <git token>` for https
remotes, `--path <dir>` for the bus clone. `--help` lists the rest. Rerun the
script at any time to repair or update a node. [`INSTALL.md`](INSTALL.md)
says what the script changes and how to run a node.


## Usage

These (and other /mesh-*) skills can be invoked with natural language. 

"/mesh-on" - join this node to the mesh and start polling for tasks for this node's assigned roles. Periodically write heartbeats.

"/mesh-off" leave the mesh. The node will write a bye-bye to the mesh.

"/mesh-post" sends a task message to a named node role, an environment class or a node.

"/mesh-ref" produces a summary document from a named doc or URL and files both with the mesh Librarian.


## Memory Spaces

The bus mounts memory spaces under `spaces/`, each its own repo:

| Space | Holds |
|---|---|
| core, `spaces/core` | notes, references, workflow write-ups and run records - the audit trail of who ran what, where, with what outcome - plus your deployment's guidance overlay |
| lore, `spaces/lore` | verified operational gotchas: symptom, cause, fix, scope. A record with `triggers` is shown to an agent at the matching command, before it repeats a known mistake |
| scratch, `spaces/tmp` | work in progress, one folder per spike; any agent writes it, with no librarian |
| `proj:<name>` | one project's records. The operator mounts it by hand and lists it in `spaces.yaml`; a node clones it only when something first needs it |

Every record is filed through the `space-librarian` skill: it checks the
record's profile, references and id, then commits it alone. Who runs it is
set per space in `spaces.yaml`: any agent of the mesh when the space is open
(`librarian: none`, the default), or only its librarian when you make it the
gatekeeper. Records are small text; heavy payloads stay outside and are referenced
by pointer. Scratch belongs to one mesh, but core, lore and project spaces
carry no mesh name, so they can be handed on or used without the mesh. 