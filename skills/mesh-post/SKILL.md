---
name: mesh-post
description: Post one or more task/query messages into the agent mesh — addressed to a role (any holder claims it), an environment class (one node of that class claims it) or a specific node's direct inbox — in one turnkey step. Writes schema-correct message files into the coordination repo, assigns globally-unique ids, and pushes. Use when you (as an operator, or as a node) want to ask a role to do something, fan one request out to several roles/nodes, or ping a node, in the hubless role-addressed mesh. Does not run the poller loop; it just drops messages.
allowed-tools: Read, Write, Bash, Glob, Grep
---

# mesh-post — turnkey SEND for the mesh

The mesh is peer-to-peer and role-addressed: no hub. To get work done you drop a
message into a **role queue** (`tasks/roles/<role>/`) and whichever node holds that
role claims it; into a **class queue** (`tasks/classes/<class>/`) and one node
of that environment class claims it; or into a node's **direct inbox**
(`tasks/<agent_id>/`), addressed by the node's name or id, to ping or pin work
to one node whatever roles it holds. This skill sends such messages and pushes them. It is the
operator's SEND verb (`guidance/operator-interface.md`); a node may use it too. It
writes only the message file(s) it creates — never `status/**`, never anything else.

`mesh-post.sh` (next to this file) owns all the mechanics — identity, pull,
**globally-unique id assignment**, schema-correct frontmatter, queue placement,
scoped commit, and pull-rebase-retry push. Your only real job is the **body**:
expand the user's intent into a self-contained task the claiming node can run with
no history of this conversation.

## What you supply vs what the script does

You supply (judgment the script can't do):
- **body** — a markdown file with Goal / Context / Done when / On failure (for a
  `query`, Goal + Context is enough). Inline every path, commit, branch, prior
  result, and lore id the reader needs. This is the intelligence; write it well.
- **target(s), type, title** — and optionally priority, timeout, credentials,
  the project memory space the task works in (`--project`), a SWE Pod task's
  role (`--pod-role`), and for a `task.cancel` the task it cancels
  (`--cancels`).

The script does (every mechanical, error-prone part — do NOT do these by hand):
- resolves `from` (AGENT_ID from `~/.agent-identity.env`, else `op-main`) and the
  repo path (REPO_PATH, else `--repo`);
- `git pull --rebase` first;
- resolves a bare `--to <node name>` to that node's agent id, from the
  `agent_name` of `agents/*.yaml`; an unknown name, or one two nodes register,
  exits 1 listing the registered names, and writes nothing;
- assigns each message a **unique** id `<UTC-YYYYMMDDTHHMM>-<seq>`, where `<seq>`
  avoids every id already used this minute in any queue under `tasks/`, in `status/`, and
  earlier in the same run — so fanning one task out to N targets yields N distinct
  ids (status files are keyed by id in one global namespace, so shared ids collide);
- emits the §5 frontmatter (with `project:` as the line after `timeout_min:`
  when `--project` is given, and no `project:` line otherwise; then
  `pod_role:` and `git_grant:` when given; then `cancels: <task id>` when
  `--cancels` is given) and places each file in the right queue;
- **scope-commits only the files it wrote**, naming each on the add and the
  commit and never staging the bus whole, so it never records a submodule pin
  (PROTOCOL §8, "The commit rule"), with a plain-text message, and pushes with
  up to 3 pull-rebase retries. It lifts a staged gitlink out of the index
  around each rebase, and will not push while a commit not yet on origin
  changes a gitlink.

## Do this

1. Write the body to a temp file (e.g. `/tmp/mesh-post-body.md`). Make it
   self-contained; when fanning out to different OSes/nodes, write one body per
   variant and call the script once per variant.
2. Run the script:

```bash
<repo>/product/skills/mesh-post/mesh-post.sh \
  --to class:linux-server --to node-a \
  --type task.request --title trilinos-spack-build \
  --priority normal --timeout-min 300 \
  --body-file /tmp/mesh-post-body.md
```

   Flags: `--to` (repeatable) is `role:<role>` (a mesh role,
   `role:mesh.librarian`), `class:<class>`, a node's name (its registered
   `agent_name`) or its `<agent_id>` (a registered node, an existing inbox, or
   an operator's `op-*` id); `--type` is
   `task.request` | `query` | `reply` | `task.cancel` | `library.submit` | …;
   `--title` is a kebab-case slug; optional `--priority low|normal|high` (default
   normal), `--timeout-min N` (default 120), `--credentials K1,K2` (KEY NAMES only,
   never values), `--depends-on id1,id2`, `--project proj:<name>`,
   `--pod-role swe.<role>` and `--git-grant <repo>:change/<id>` (with
   `--project` and `--type task.request` only),
   `--cancels <task id>` (with `--type task.cancel` only), `--from <id>`,
   `--repo <path>`. Add `--dry-run` to write + stage without commit/push when you
   want to inspect first.

3. Report to the user in one line per target: the target, the assigned id, and the
   file path — and that they will see the outcome (status/reply) on their next
   CHECK of the ledger. You do NOT wait here; the claiming node's poller senses the
   message on its next scan and routes any `reply` into your inbox
   (`tasks/<from-id>/`).

## Notes

- **`--project` loads a project space for the executor.** Give it when the task
  works in a project memory space: `--project proj:<name>`, matching
  `^proj:[a-z0-9][a-z0-9-]*$`. The claiming node loads that space for its
  executor (PROTOCOL §5, `spec/memory-spaces.md` §5). The script checks the
  value while it reads its arguments, before it looks at the repo, so an
  invalid value exits 1 with `mesh-post: invalid --project value: <value>` and
  writes no message. The space must be mounted on the bus (`spaces.yaml`);
  posting does not check that, and a claiming node that cannot find it blocks
  the task.
- **`--to class:<class>` addresses an environment class.** The task goes to
  `tasks/classes/<class>/`, and one node whose `context:` (its
  `AGENT_CONTEXT`) is `<class>` claims it (PROTOCOL §2). `<class>` must match
  `^[a-z0-9][a-z0-9-]*$`; any other value exits 1 with
  `mesh-post: invalid class target: <value>` and writes no message. A SWE Pod
  lead posts pod tasks this way, to the class its project's placement names.
- **`--pod-role` names the pod role a SWE Pod task runs as.** One of
  `swe.spec`, `swe.plan`, `swe.lead`, `swe.build`, `swe.test`, `swe.review`,
  `swe.doc`, written as `pod_role:` after `project:`. The claiming node runs
  the task as that role, whatever its own roles: pod roles come from the
  task, never from a node's setup (PROTOCOL §2, §5). It needs `--project` and
  `--type task.request`; otherwise, or for any other value, it exits 1 with
  `mesh-post: invalid --pod-role value: <value>` and writes no message. A
  lead posts, for example,
  `--to class:linux-server --pod-role swe.build --project proj:<name>`.
- **`--git-grant` lets a SWE Pod build or doc task push its branch.** A pod
  lead gives it on a task whose `--pod-role` is `swe.build` or `swe.doc`:
  `--git-grant <repo>:change/<id>`, with `<repo>` a code repo of the space's
  `pod.yaml`. It needs `--project` and `--type task.request`. The claiming
  node checks the grant against the space, clones the branch for the
  executor and lets it push that branch only (PROTOCOL §5). An invalid value
  exits 1 with `mesh-post: invalid --git-grant value: <value>`.
- **`--cancels` names the task a `task.cancel` stops.** Post the cancel to
  the node that claimed the task (the `agent_id` in its `status/<id>.json`),
  in its direct inbox: `--to <agent_id> --type task.cancel --cancels <task id>`.
  The value must be a message id, `<YYYYMMDD>T<HHMM>-<NNNN>`
  (`^[0-9]{8}T[0-9]{4}-[0-9]{4}$`). The script checks it while it reads its
  arguments, and refuses `--cancels` with any other `--type`: either way it
  exits 1 and writes no message. The claiming node stops a running task's
  worker and the processes it recorded and sets the task `cancelled`; a task
  not yet running (`accepted`, `blocked`) is set `cancelled`; a task that has
  already ended is left as it is, and the cancel says so (PROTOCOL §8).
- **`mesh-withdraw.sh` takes back a task you posted.** Beside this file:
  `mesh-withdraw.sh <task id> [--from <id>] [--repo <path>] [--now <UTC>] [--dry-run]`,
  identity and repo resolved as above. If no node has claimed the task it
  writes its status straight to `cancelled`, as you, and pushes that file
  alone (`WITHDRAWN <id>`); if a node claimed it first it says
  `TAKEN <id>` and leaves it to that node; if the node holding it has
  stopped polling it posts a `task.cancel` to that node (`CANCEL SENT <id>`),
  and if that post fails it takes back the local commit and cancel file
  (`REFUSED the task.cancel for <id> was not posted`), so `mesh-stale.sh
  --lost` still names the task; a task whose node is polling, or that has ended, is left as it is
  (`HELD <id>: its node is polling`, `ENDED <id> <state>`). It refuses a
  task another sender posted (`NOT YOURS <id>`) and names one it cannot find
  (`UNKNOWN <id>`). Resend a withdrawn task only on `WITHDRAWN` or
  `CANCEL SENT`, so one copy at most ever runs (PROTOCOL §3.1, §6).
- **Type tells the consumer what it is.** `task.request`/`query`/`task.cancel` are
  claimable work (get a `status/<id>.json`); `library.submit` is drained by the
  librarian and gets no status; `reply` is information the recipient just surfaces.
- **Unstaffed role is fine.** Posting to a role no node currently holds just waits
  until one comes online. To check who holds a role:
  `grep -l "<role>" <repo>/agents/*.yaml`. A class works the same way; to
  count its live nodes, `mesh-stale.sh <repo> --live <class>` (mesh-check).
- **Git gate.** The script uses the literal `-C <repo>` form and a plain-text commit
  message, staging only its new files, so it stays inside the node git gate.
  Invoking mesh-post authorizes that one scoped commit+push — that is the skill's
  job; it does not touch the working tree's other changes.
