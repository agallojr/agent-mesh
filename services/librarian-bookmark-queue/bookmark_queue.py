"""Bookmark ingress for the librarian: scan the Chrome ref queue, reap filed.

Runnable part of the mesh-refq skill (spec/librarian-bookmark-ingress.md),
run on demand. It never writes core: the librarian files each paper the scan
lists through mesh-ref, then runs reap.

    scan            print a JSON worklist (ingest, filed, web_pages); read-only
    reap            delete each queued bookmark whose URL now has a ref, via
                    Chrome AppleScript, after checking its URL by guid; skipped
                    when Chrome is not running
    reap --dry-run  print what reap would delete; change nothing

Config: REPO_PATH, and optionally LIBRARIAN_BOOKMARKS_FILE and
LIBRARIAN_BOOKMARKS_QUEUE (a folder path below the bookmarks bar), in
~/.agent-identity.env.
Stdlib only.
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import re
import subprocess
import sys

IDENTITY = os.path.expanduser("~/.agent-identity.env")
DEFAULT_FILE = ("~/Library/Application Support/Google/Chrome/Default/"
                "Bookmarks")
DEFAULT_QUEUE = "*Read/*Ref-Queue"
ARXIV = re.compile(
    r"arxiv\.org/(?:abs|pdf|html)/"
    r"([0-9]{4}\.[0-9]{4,5}|[a-z\-]+(?:\.[A-Z]{2})?/[0-9]{7})", re.I)
PUBLISHER = re.compile(
    r"doi\.org|nature\.com|aps\.org|sciencedirect|quantum-journal\.org/papers|"
    r"springer|ieeexplore|dl\.acm|pubs\.acs|osti\.gov/(biblio|pages|servlets)|"
    r"iop\.org|wiley|siam\.org|aip\.org|openreview|semanticscholar|mdpi|"
    r"frontiersin|pnas|science\.org/doi|tandfonline|arc\.aiaa|"
    r"asmedigitalcollection|biorxiv|chemrxiv|ssrn|cambridge\.org/core", re.I)
CHROME_PROC = "Google Chrome.app/Contents/MacOS"


def load_env(path: str) -> dict[str, str]:
    out: dict[str, str] = {}
    if not os.path.exists(path):
        return out
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            k, v = line.split("=", 1)
            v = re.sub(r"\s+#.*$", "", v).strip().strip('"').strip("'")
            out[k.strip()] = v
    return out


def arxiv_id(url: str) -> str | None:
    m = ARXIV.search(url)
    return re.sub(r"v\d+$", "", m.group(1)) if m else None


def is_paper(url: str) -> bool:
    bare = url.lower().split("?")[0].split("#")[0]
    return bool(arxiv_id(url) or bare.endswith(".pdf") or PUBLISHER.search(url))


def load_refs(refs_dir: str) -> tuple[dict[str, str], dict[str, str]]:
    """Index core refs by bare arXiv id and by source_path URL."""
    by_ax: dict[str, str] = {}
    by_url: dict[str, str] = {}
    for f in glob.glob(os.path.join(refs_dir, "ref-*.md")):
        with open(f, encoding="utf-8") as fh:
            text = fh.read(4000)
        head = text.split("---", 2)[1] if text.startswith("---") else ""
        m = re.search(r"^id:\s*(\S+)", head, re.M)
        rid = m.group(1) if m else os.path.basename(f)[:17]
        for ax in ARXIV.finditer(text):
            by_ax.setdefault(re.sub(r"v\d+$", "", ax.group(1)), rid)
        m = re.search(r"^source_path:\s*(\S+)", head, re.M)
        if m:
            url = m.group(1).rstrip("/")
            by_url.setdefault(url, rid)
            # A publisher PDF (".../articles/x.pdf") also files its landing page
            if url.lower().endswith(".pdf"):
                by_url.setdefault(url[:-4], rid)
    return by_ax, by_url


def read_queue(path: str, qpath: str) -> tuple[list[dict], list[dict]]:
    """The queue folder's chain below the bookmarks bar, and its direct URLs.

    qpath is the folder path below the bar, "/"-joined. The chain is empty
    when no such folder exists.
    """
    with open(path, encoding="utf-8") as fh:
        node = json.load(fh)["roots"]["bookmark_bar"]
    chain: list[dict] = []
    for name in qpath.split("/"):
        node = next((c for c in node.get("children", [])
                     if c.get("type") == "folder" and c.get("name") == name),
                    None)
        if node is None:
            return [], []
        chain.append(node)
    items = [dict(bookmark_id=c["id"], guid=c["guid"], title=c["name"],
                  url=c["url"])
             for c in chain[-1].get("children", []) if c.get("type") == "url"]
    return chain, items


def scan(cfg: dict[str, str]) -> dict:
    chain, items = read_queue(cfg["file"], cfg["queue"])
    out: dict = {"queue": cfg["queue"], "found": bool(chain),
                 "ingest": [], "filed": [], "web_pages": []}
    if not chain:
        return out
    by_ax, by_url = load_refs(os.path.join(cfg["repo"], "spaces/core/refs"))
    for it in items:
        ax = arxiv_id(it["url"])
        ref = by_ax.get(ax) if ax else by_url.get(it["url"].rstrip("/"))
        if ref:
            out["filed"].append(dict(it, ref=ref))
        elif is_paper(it["url"]):
            out["ingest"].append(it)
        else:
            out["web_pages"].append(it)
    return out


def chrome_running() -> bool:
    r = subprocess.run(["pgrep", "-f", CHROME_PROC], capture_output=True)
    return r.returncode == 0


def osascript(script: str) -> tuple[int, str]:
    r = subprocess.run(["osascript", "-"], input=script, text=True,
                       capture_output=True)
    return r.returncode, (r.stdout if r.returncode == 0 else r.stderr).strip()


def reap(cfg: dict[str, str], dry: bool) -> dict:
    found = scan(cfg)
    out: dict = {"deleted": [], "would_delete": [], "skipped": []}
    if not found["filed"]:
        return out
    if not chrome_running():
        out["skipped"] = [dict(it, why="chrome not running")
                          for it in found["filed"]]
        return out
    chain, _ = read_queue(cfg["file"], cfg["queue"])
    folders = " of ".join(f'bookmark folder id "{f["guid"]}"'
                          for f in reversed(chain))
    for it in found["filed"]:
        spec = (f'bookmark item id "{it["guid"]}" of {folders} '
                f'of bookmarks bar')
        rc, url = osascript(f'tell application "Google Chrome" to get URL '
                            f'of {spec}')
        if rc or url != it["url"]:
            out["skipped"].append(dict(it, why=f"url check failed: {url}"))
            continue
        if dry:
            out["would_delete"].append(it)
            continue
        rc, msg = osascript(f'tell application "Google Chrome" to delete '
                            f'{spec}')
        if rc:
            out["skipped"].append(dict(it, why=f"delete failed: {msg}"))
        else:
            out["deleted"].append(it)
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("cmd", choices=["scan", "reap"])
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()
    env = load_env(IDENTITY)
    repo = env.get("REPO_PATH")
    if not repo:
        print("REPO_PATH not set in ~/.agent-identity.env", file=sys.stderr)
        return 2
    cfg = {"repo": os.path.expanduser(repo),
           "file": os.path.expanduser(
               env.get("LIBRARIAN_BOOKMARKS_FILE", DEFAULT_FILE)),
           "queue": env.get("LIBRARIAN_BOOKMARKS_QUEUE", DEFAULT_QUEUE)}
    res = scan(cfg) if args.cmd == "scan" else reap(cfg, args.dry_run)
    print(json.dumps(res, indent=1, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
