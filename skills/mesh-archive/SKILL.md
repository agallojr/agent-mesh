---
name: mesh-archive
description: Run the librarian's retention sweep of the bus (PROTOCOL section 9) in one step - finished tasks with their status and outbox results, old replies, drained library submissions, orphans and finished workflow records, moved into _archive/YYYY-MM/ in one commit. Invoke at the end of every librarian pass (a poller drain, or an operator's ask to file, drain the queue, mesh-ref or mesh-refq), on the first cycle of a poller session on a mesh.librarian node, or when the user asks to archive, sweep or clean up the bus.
allowed-tools: Read, Bash
---

# mesh-archive: the retention sweep, in one step

`mesh-archive.sh`, beside this file, finds what PROTOCOL section 9 says is
due, moves it into `_archive/YYYY-MM/` and commits the moves in one
`archive sweep <YYYY-MM>` commit through `mesh-commit.sh`, which stages only
those paths, checks them with the git gate and pushes. It never moves a live
task, an unclaimed message or an unfiled submission.

## 1. Preconditions

- Read `~/.agent-identity.env`. `AGENT_ROLES` must hold `mesh.librarian`, the sole
  writer of `_archive/` (PROTOCOL section 3). Otherwise run step 2 as a dry
  run only, report it, and stop.
- The bus is its `REPO_PATH`. Write that literal absolute path as `«REPO»`.

## 2. Dry run

```
bash «REPO»/product/skills/mesh-archive/mesh-archive.sh --repo «REPO» [--drained] [--keep <queue path>]...
```

- Give `--drained` only when the librarian has just drained its queue in
  this pass (agent-operating.md, librarian). Without it, library submissions
  are held, never swept.
- Give one `--keep <path>` for each queue file the librarian left unfiled in
  this pass (refused, or waiting on the operator), as its path relative to
  the bus.

It prints `SWEEP <from> -> <to>` for each path due, `HOLD <path>: <reason>`
for each aged path it keeps, and a `SUMMARY` line. It changes nothing.

## 3. Apply

If the summary shows paths to sweep, run the same command with `--apply`.
It pulls, moves the paths, and prints mesh-commit's lines:
`COMMITTED <sha7>` then `PUSHED`. On `REFUSED` it has put every path back;
report the reason. `PUSH FAILED` leaves the commit local for the next push.

## 4. Report

Give the counts from `SUMMARY`, the commit hash, and every `HOLD` line as
written. A held blocked task needs a decision: cancel it (mesh-post
`task.cancel`) or settle it, and it sweeps on the next pass.
