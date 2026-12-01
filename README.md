# agent-mesh

The Agent Mesh is a team of ***Claude Code agents*** spread across your own machines - a laptop, a Linux server, an HPC login node - that may or may not be able to reach each other directly. They coordinate through a private git repo, the ***bus***: tasks, claims, statuses and results are plain files, pushed and pulled with git. 

Work is addressed to ***roles***, not machines. Each node registers the roles it holds - `build`, `librarian`, `swe.test` - and whichever node holds a role claims the task and runs it, so a job that needs a GPU box or a cluster login simply goes to a role only that machine holds. You, the human ***operator***, steer from any Claude session, at a workstation or on a phone.

The mesh ***remembers***. Durable knowledge lands in memory spaces the bus mounts, each its own git repo: a library of notes, references and run records, a set of verified operational gotchas that reach an agent at the very command where they matter, and a scratch area for work in progress. A project can carry its own ***Project Space*** too - that is where the [SWE Pod](https://github.com/agallojr/swe-pod) keeps its specs, plans and tests for a given project effort.

The mesh is driven in ***natural language*** - "post to role build: run the nightly export", "what's new on the mesh?", "load the my-project space and let's continue working on it". Skills turn the words into well-formed files and git commits; there is no command set to learn.

An idle node costs almost nothing: its poller parks on a shell loop that spends zero inference tokens until there is work to claim.

This repo, agent-mesh itself, is the product - protocol, skills, git gate, templates and installer - and it is public. Your mesh is an additional private bus repo that pins a product commit as its `product/` submodule, so every node runs byte-identical code, and a mesh-wide upgrade is one pin bump. Project Spaces are also initially private to the user. 

Agent Mesh is similar to but not quite the same as other multi-agent frameworks ([`docs/positioning.md`](docs/positioning.md)). It was written for self, offered as-is, and fully expected to be superseded by something else and better, and soon.


## Mesh Roles

A role is a queue, `tasks/roles/<role>/`, and the unit of addressing. A node
may be assigned many roles and a role may be held by many nodes; when several hold
it, exactly one claims each task.

- **Node** - a machine running Claude Code with an identity file,
  `~/.agent-identity.env`, whose `AGENT_ROLES` lists its roles.
- **Librarian** - one node. Checks every record and files it; each space has
  one writer, its librarian.
- **Archiver** - one node. Sweeps finished task traffic into `_archive/`.


## Installation

You either stand up a new mesh or join one.

**A new mesh.** Create empty, private repos for the bus, `agent-mesh-<mesh>`,
and for its three spaces: `<owner>-core`, `<owner>-lore` and
`agent-mesh-<mesh>-tmp`. Then clone this product and run its installer:

```sh
git clone https://github.com/agallojr/agent-mesh
cd agent-mesh
PRODUCT_URL=https://github.com/agallojr/agent-mesh \
BUS_URL=<your empty private bus url> \
BUS_PATH="$HOME/agent-mesh-mymesh" \
./install/install.sh
```

It scaffolds the bus, pins this product into it (`--product-tag <tag>` pins a
tag), wires the git gate and skills, and prints the bus's first commit and
push for you to run - it never pushes on its own. This machine is the mesh's
first node. Details: [`install/README.md`](install/README.md).

**Joining a mesh.** Clone the bus and follow [`INSTALL.md`](INSTALL.md): init
the product and spaces, install the git gate, link the skills, plant the
identity and credentials files, check the node, and run `/mesh-on` - about
10 min. The product arrives as the bus's submodule; you never clone it on its
own.

Check a node at any time - it only reads and dry-runs:

```sh
sh <bus>/product/install/check-ready.sh after --bus <bus>
```


## Usage

These (and other /mesh-*) skills can be invoked with natural language. 

"/mesh-on" - join this node to the mesh and start polling for tasks for this node's assigned roles. Periodically write heartbeats.

"/mesh-off" leave the mesh. The node will write a bye-bye to the mesh.

"/mesh-post" sends a task message to a named node role. 

"/mesh-ref" produces a summary document from a named doc or URL and files both with the mesh Librarian.


## Memory Spaces

The bus mounts memory spaces under `spaces/`, each its own repo:

| Space | Holds |
|---|---|
| core, `spaces/core` | notes, references, workflow write-ups and run records - the audit trail of who ran what, where, with what outcome - plus your deployment's guidance overlay |
| lore, `spaces/lore` | verified operational gotchas: symptom, cause, fix, scope. A record with `triggers` is shown to an agent at the matching command, before it repeats a known mistake |
| scratch, `spaces/tmp` | work in progress, one folder per spike; any agent writes it, with no librarian |
| `proj:<name>` | one project's records. The operator mounts it by hand and lists it in `spaces.yaml`; a node clones it only when something first needs it |

Each space has one writer, its librarian, which runs the `space-librarian`
skill: it checks each record's profile, references and id, then commits it
alone. Records are small text; heavy payloads stay outside and are referenced
by pointer. Scratch belongs to one mesh, but core, lore and project spaces
carry no mesh name, so they can be handed on or used without the mesh. 