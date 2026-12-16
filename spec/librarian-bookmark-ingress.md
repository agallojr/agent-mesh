# Bookmark ingress (librarian, on demand)

A librarian node that runs Chrome can take refs from a bookmark folder. The
operator bookmarks a paper into the folder `*Read/*Ref-Queue`. When the
operator asks (`/mesh-refq`), the librarian files each queued paper as a
`refs` record through `mesh-ref`, then deletes its bookmark. The poller does
not run it. The librarian writes the refs directly (no self-submission), so
there is no `library.submit` step as in email ingress
(`librarian-email-ingress.md`).

## 1. Scope

- **The queue** is the direct URL children of the folder at
  `LIBRARIAN_BOOKMARKS_QUEUE`, a path below the bookmarks bar (default
  `*Read/*Ref-Queue`). Its subfolders, such as a `Deferred` staging folder,
  are not read.
- **Papers only.** A URL is a paper when it is an arXiv URL, ends in `.pdf`,
  or is on a known publisher host (DOI, APS, Nature, Springer, IEEE, ACM,
  Elsevier and so on; the list is in the script). Anything else is a web page.
  A web page gets no ref and stays in the queue; the report names it so the
  operator can move it back to `*Read`.
- **One browser profile.** The bookmarks file is `LIBRARIAN_BOOKMARKS_FILE`,
  default Chrome's `Default` profile on macOS. It is read, never written.
- **No `read:` tag.** The facet is retired in `refs/TAGS.md`: a ref counts as read.

## 2. Why the bookmark is deleted, not moved

On Chrome 159 for macOS, AppleScript `make new` on a bookmark crashes the
browser and `move` uses the same insert path, so it is treated as unsafe.
AppleScript reads and `delete` work. A managed Chrome may also block
extensions, which leaves the `chrome.bookmarks` API to a person at the
DevTools console. Delete is the only change the skill can make on its own.
The ref keeps the URL and title, so nothing is lost.

## 3. One run (`skills/mesh-refq/SKILL.md`)

1. **Scan.** `bookmark_queue.py scan` prints a JSON worklist and changes
   nothing:
   - `ingest`: papers with no ref in core yet, each with `url`, `title`,
     `bookmark_id` and `guid`;
   - `filed`: queued bookmarks whose URL already has a ref, with the ref id;
   - `web_pages`: queued web pages, left in place.
   A ref matches by bare arXiv id, else by exact `source_path`, as in
   `mesh-ref` step 2.5.
2. **File.** For each `ingest` entry, run `mesh-ref` on its URL on the
   direct-write path. A URL that fails to fetch stays in the queue and is
   tried again on the next run.
3. **Reap.** `bookmark_queue.py reap` deletes each queued bookmark whose URL
   now has a ref. Before each delete it reads, through AppleScript, the URL
   of the bookmark with that guid and checks it. It does nothing when Chrome
   is not running, since an AppleScript `tell` would launch it.
4. **Report** the refs filed, any failures, what was deleted, and the web
   pages left queued.

## 4. Idempotency

The bookmarks file and core are the state. A run that stops after a ref is
filed and before the reap leaves the bookmark queued; the next scan lists it
under `filed`, and the next reap deletes it. A run that stops before the ref
is filed lists it under `ingest` again, and `mesh-ref`'s own dedup stops a
second record.

## 5. Configuration

Optional, in `~/.agent-identity.env` (non-secret, no credentials):

```
#LIBRARIAN_BOOKMARKS_FILE=~/Library/Application Support/Google/Chrome/Default/Bookmarks
#LIBRARIAN_BOOKMARKS_QUEUE=*Read/*Ref-Queue
```

## 6. Limits

- macOS and Chrome only, since the delete goes through Chrome's AppleScript.
- The operator moves web pages back to `*Read`; the skill only reports them.
