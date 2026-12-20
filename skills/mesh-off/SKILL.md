---
name: mesh-off
description: Leave the agent-mesh worker loop. Signals the background poller (a subagent or a CodeAgentSwarm tab, started by /mesh-on) to stop after its current task, and stops it directly if it is running in this session or when the user wants it stopped now. Use when the user wants this machine to leave or pause the mesh.
allowed-tools: Read, Write, Bash, TaskList, TaskStop, mcp__codeagentswarm-tasks__list_sessions, mcp__codeagentswarm-tasks__close_session
---

# mesh-off — leave the agent mesh

Stop the background poller that `/mesh-on` started. Use BOTH mechanisms so a stop
is reliable whether or not the poller was started in this same session.

## Step 1 — raise the stop sentinel (always do this)

The poller checks for `~/.mesh-stop` at the top of every cycle and ends cleanly
when it appears. This works across sessions and even from another terminal.

```bash
date -u +%Y-%m-%dT%H:%M:%SZ > ~/.mesh-stop
echo "stop sentinel raised: ~/.mesh-stop"
```

## Step 2 — stop the poller directly if it is in this session

If the poller was spawned in THIS session (its handle is known — check with
`TaskList`), stop it directly with `TaskStop` so it halts now rather than after
its current sleep. Identify it as the background agent running the mesh poller.
If no such task is listed, the poller is in another session (or already stopped);
the sentinel from Step 1 will stop it on its next cycle — that is expected, not an
error.

**A poller in a tab.** If `~/.mesh-poller-session` exists, the poller runs in
the CodeAgentSwarm tab it names. Read `AGENT_ID` and `REPO_PATH` from
`~/.agent-identity.env`. If `list_sessions` shows the tab open, check that it
still polls, as `/mesh-on` Step 2 does:

```bash
/abs/path/to/the/mesh-check/skill/mesh-stale.sh /abs/repo
```

A `NOT POLLING` or `NO LAST POLL` line naming `AGENT_ID` means the poller
has not polled within 3 heartbeat intervals and reads no sentinel: tell the
user it has stopped polling, and stop it now. Otherwise, by default leave the
tab to the sentinel: it claims nothing new, lets its running workers finish,
writes their statuses, then closes its own tab. If the tab is not open,
follow steps 2 to 4 of "Stop now" for any worker it left.

**Stop now**, when the user wants it stopped now or it has stopped polling,
each `close_session` with `user_requested: true` (their `/mesh-off` is the
ask; an error for a tab already closed is fine):

1. Close the poller tab, the id in `~/.mesh-poller-session`.
2. `~/.mesh-poller-workers` names the poller's workers folder. For each
   task subfolder `<id>` there, stop the processes its executor recorded,
   `/abs/path/to/the/mesh-on/skill/mesh-workers.sh stop <folder> <id>`, then
   close the executor tab whose session id is in `<folder>/<id>/executor`.
3. Remove `~/.mesh-poller-session` and `~/.mesh-poller-workers`.
4. Name to the user each `<id>` whose `status/<id>.json` in the repo says
   `running`: it stays `running`. A new poller does not settle it: it
   starts with no workers and leaves an earlier poller's task as it is. Give
   the step that settles each, both in the `mesh-post` skill: post this
   node a `task.cancel` (`--to <AGENT_ID> --type task.cancel --cancels <id>`),
   which the next poller here acts on; or its sender runs
   `mesh-withdraw.sh <id>`, which sends that cancel once this node has gone
   3 heartbeat intervals without polling, and frees the task to be resent.

## Step 3 — confirm and advise

Tell the user:
- The stop sentinel is set; the poller will stop by the end of its current cycle
  (worst case after one `POLL_INTERVAL_SEC`), or immediately if it was stopped
  directly in this session.
- Any task already mid-flight finishes its status write before the loop ends.
  After a tab stop now: that the poller had stopped polling, when it had,
  and each task left `running` with the step that settles it (Step 2).
- To rejoin later, run `/mesh-on` (which clears `~/.mesh-stop` before starting).

Do not delete `~/.mesh-stop` here — `/mesh-on` clears it on the next start. Leaving
it in place is what keeps a restarted-but-not-rejoined poller from running.
