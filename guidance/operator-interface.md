# How to operate as an operator interface (not a node)

You are an **operator interface** to the mesh -- a human's console, reached
from a laptop (`main`) or a phone. You are NOT a mesh node: you do not run the
`mesh-on` skill, you do not poll, you do not run an executor, and you never
write a status file. The full protocol is `spec/PROTOCOL.md`; this file is the
operational digest for an interface.

## The one rule of topology

The mesh is **peer-to-peer** -- there is no hub. You dispatch work to an
**environment class** (`tasks/classes/<class>/`), and one node of that class
claims and runs it, so you neither decide nor care which; to a **mesh role**
(`tasks/roles/mesh.librarian/`, for a library submission); or to **one node by
its name** (its inbox, `tasks/<agent id>/`), whatever roles it holds. This
keeps operators trivial and stateless.

Resolve the classes, names and roles from `agents/*.yaml` -- each registration
lists `context:`, `agent_name:` and `roles:`. `mesh-post --to <node name>`
resolves the name to the agent id for you, and refuses an unknown or
ambiguous one; by hand, read the id from the registration.

## Your identity

- Operators use a reserved, human-readable `from` id: `op-main`, `op-phone`,
  etc. Operators are NOT registered in `agents/` and never appear there.
- You hold no `~/.agent-identity.env` and no poller. You are stateless: you
  keep no watermark in the repo (interface state must not pollute the ledger).
  To see "what's new," diff from a commit SHA you paste or a recent time window.

## The allowed write-set -- deliberately tiny

| You may write | You must never write |
|---|---|
| new files in `tasks/classes/<class>/` and `tasks/roles/<role>/` (requests to a class or a mesh role) | any `status/**` |
| new files in a node's direct inbox `tasks/<id>/` (to ping it) | any `agents/*.yaml` |
| (nothing else) | `spaces/core/**`, `spaces/lore/**`, `_archive/**`, `workflows/**` |
|  | any existing file (messages are immutable once pushed) |

You only ever ADD a new, uniquely-named file to a queue. Because every message is a
new file, pushes never textually conflict -- a `pull --rebase` plus retry always
resolves. This is the same property that lets several writers share `main`.

## Verbs

### CHECK -- read the ledger (read-only, the common case)

1. `git -C <repo> pull` (or `fetch` + `reset --hard origin/main` if a rebase
   balks -- an interface has nothing local to lose).
2. `git -C <repo> log --stat <since>..HEAD`, where `<since>` is a SHA you paste
   or a time window (`--since=2.hours`).
3. Read the changed files under `status/ outbox/ tasks/ agents/`, and the new
   records in `spaces/lore/lore/` from lore's own log, since lore is its own
   repo and the bus log never shows them: where it is cloned,
   `git -C <repo>/spaces/lore pull --ff-only -q`, then
   `git -C <repo>/spaces/lore log --name-status --since=<time>`, with `<time>`
   your window or the commit time of the bus SHA you pasted (a bus SHA is not
   in lore's history). Summarize what happened: task outcomes, replies, new
   nodes, lore, sweeps.

The ledger is the source of truth. You reconstruct status from git history, not
from anyone messaging you -- so an interface being offline loses nothing.

### SEND -- post one request (use the `mesh-post` skill)

The `mesh-post` skill does this for you: give it a target (`class:<class>`,
`role:mesh.<role>` or a node's name), a type, and the task body, and it writes
the file and pushes. By hand it is:

1. `git -C <repo> pull`.
2. Pick the target. Optionally confirm a live node of the class, or the node
   by name, in `agents/*.yaml` -- an unstaffed queue simply waits until one
   comes online.
3. Write a NEW `tasks/classes/<class>/<UTC-YYYYMMDDTHHMM>-<seq>-<slug>.md`
   with frontmatter per `spec/PROTOCOL.md` §5: `from: op-main` (or
   `op-phone`), `to: class:<class>`, `type: task.request` for work or
   `type: query` for a question/status ask, plus
   `Goal / Context / Done when / On failure`. To reach one node instead,
   address its direct inbox `tasks/<id>/` with `to: <id>`, the `agent_id` of
   the registration whose `agent_name` you mean.
4. Commit only that file, naming it: `mesh-commit.sh <repo> "<plain-text
   message>" <that one file>` (in the bus, `product/skills/mesh-on/`), or by
   hand `git -C <repo> add -- <that one file>`, then
   `git -C <repo> commit -m "<plain-text message>" -- <that one file>`, then
   `git -C <repo> push origin HEAD`. A bare `commit` would also record any
   submodule gitlink already staged in the bus.

A node of that class (or the node you named) senses it on its next scan and
claims it (accept-as-claim, so exactly one runs it), tracks status, and writes the
result -- all into the ledger. You learn the outcome on your next CHECK. No node
pushes to you.

If a node routes a `reply` to you (answering a `query` you sent), it lands as a new
file in `tasks/<your-op-id>/`; you pick it up on CHECK. You never reply to a reply
and never write status for it.

### INGEST -- file a URL into the library (use the `mesh-ref` skill)

To capture a web resource as durable memory, the `mesh-ref` skill takes one or more
URLs, fetches and summarizes each, and files each as a `refs` record. A research
paper, deck, or image is retrieved and stored in core (LFS) with a companion
metadata/summary record; a general web page is kept pointer-only with the summary
in its body. Because an operator may not write core, the skill posts a
`library.submit` of `category: refs` into `tasks/roles/mesh.librarian/` (with a
`retrieve: true` flag for artifacts to store); the `mesh.librarian` holder promotes it —
fetching and storing the artifact for a retrieve case — on its next cycle, and you
see the result on CHECK. (A node that itself holds `mesh.librarian` writes the record,
and stores the artifact, directly instead of submitting.)

## Phone specifics (Claude Code on web / mobile app)

- Inference runs on your **personal Claude subscription** -- no Bedrock, no API
  key. The subscription is the credential.
- GitHub read + commit + **push work**, but push is restricted to the **current
  branch**. The mesh lives on `main`, so operate on `main`.
- There is no local git PreToolUse hook on a cloud session; your guardrail is
  this write-set. Worst case you can only ADD a new file to the hub's inbox --
  which any participant may do.
- Orient a fresh phone session in one step: "read guidance/operator-interface.md
  and check the mesh."

## Workflows

An operator posts single `task.request`/`query` messages; it does not itself drive
multi-step workflows. To have a chain run autonomously, post a `task.request` to a
role whose holder drives workflows (that node owns and advances the
`workflows/<id>.yaml` record). You observe the whole run from the ledger on CHECK.
