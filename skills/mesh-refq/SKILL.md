---
name: mesh-refq
description: Check and process the Chrome bookmark ref queue (*Read/*Ref-Queue) on a librarian node. Files each queued paper as a refs record through mesh-ref, then deletes its bookmark; web pages are reported and left queued. Invoke only when the user types /mesh-refq or asks to check, process or drain the ref queue or the bookmark queue. Never run it from the poller or on your own.
allowed-tools: Read, Write, Bash, Glob, Grep, WebFetch, Agent, Skill
---

# mesh-refq: process the bookmark ref queue, on demand

The operator bookmarks papers into the Chrome folder `*Read/*Ref-Queue`. This
skill files them as refs and deletes their bookmarks. It runs only when asked;
the poller does not run it. Design: `product/spec/librarian-bookmark-ingress.md`.

## 1. Preconditions

- Read `~/.agent-identity.env`. `AGENT_ROLES` must hold `mesh.librarian`; refs are
  filed on mesh-ref's direct-write path. Otherwise say so and stop.
- The bus is its `REPO_PATH`. Write that literal absolute path into every
  command below (`«REPO»`).
- Python: the bus's venv if it has one, else `python3`. The script is stdlib only.

## 2. Scan

```
python3 «REPO»/product/services/librarian-bookmark-queue/bookmark_queue.py scan
```

It only reads the Bookmarks file and core refs. It prints JSON:

- `found: false`: no queue folder at that path. Say so and stop.
- `ingest`: papers with no ref yet (`url`, `title`, `bookmark_id`, `guid`).
- `filed`: queued bookmarks that already have a ref (`ref`).
- `web_pages`: queued links that are not papers.

An empty `ingest` and `filed` with no `web_pages` means the queue is empty:
say so and stop.

## 3. File each paper

For each `ingest` entry, run the `mesh-ref` skill on its `url`, one paper at a
time, on its direct-write path, as written there: dedup, retrieve, summaries,
tags normalized against `refs/TAGS.md`, one commit per record through
`space-librarian`. Add no `read:` tag: the facet is retired, since a ref
counts as read. Use the bookmark `title` only as a hint; the record's title
comes from the source. If a fetch fails (paywall, 404, timeout), leave that bookmark queued
and note the reason.

## 4. Reap

```
python3 «REPO»/product/services/librarian-bookmark-queue/bookmark_queue.py reap
```

It deletes, through Chrome AppleScript, each queued bookmark whose URL now has
a ref, after reading the bookmark's URL by guid to confirm it. If Chrome is not
running it deletes nothing and lists the bookmarks as skipped: they are
deleted the next time the skill runs with Chrome open. Never create or move a
bookmark through AppleScript (lore-20261215-0001); `reap` only reads and
deletes.

## 4.5 Finish the librarian pass

Run it once, after the last paper: drain `tasks/roles/mesh.librarian/` as the
librarian duty says (agent-operating.md), then run the `mesh-archive` skill
with `--drained`.

## 5. Report

One line per queued bookmark: filed (ref id), already stored (ref id),
failed (reason), or web page (left in the queue for the operator to move to
`*Read`). Then what `reap` deleted and what it skipped, with the reason.
