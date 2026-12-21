#!/usr/bin/env python3
"""Rebuild a space's research-layer views, FINDINGS.md and STATUS.md.

Usage: research-views.py <space dir> [--today YYYY-MM-DD]

Reads findings, verifications, appraisals, syntheses, questions and reports
(RESEARCH.md §5) and writes the two views (§7). Stdlib only. Prints one line
per view written and one line per provenance-check flag (§6).
"""
import argparse
import re
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Dict, List, Optional

FIELD = re.compile(r"^([A-Za-z_][\w-]*):\s?(.*)$")
FND = re.compile(r"\bfnd-\d{8}T\d{4}Z-[0-9a-f]{4}\b")
UTC = re.compile(r"\d{8}T\d{4}Z")


def front(path: Path) -> Dict[str, object]:
    """Parse the flat front-matter of a record: scalars and [a, b] lists."""
    lines = path.read_text().splitlines()
    out = {}  # type: Dict[str, object]
    if not lines or lines[0] != "---":
        return out
    for line in lines[1:]:
        if line == "---":
            break
        m = FIELD.match(line)
        if not m:
            continue
        key, val = m.group(1), m.group(2).strip()
        if val.startswith("[") and val.endswith("]"):
            out[key] = [v.strip() for v in val[1:-1].split(",") if v.strip()]
        else:
            out[key] = val
    out["_path"] = path
    out["_body"] = "\n".join(lines)
    return out


def records(space: Path, sub: str) -> List[Dict[str, object]]:
    """Every record in a category folder, sorted by id (ids sort by time)."""
    folder = space / sub
    if not folder.is_dir():
        return []
    recs = [front(p) for p in sorted(folder.glob("*.md"))]
    return sorted((r for r in recs if "id" in r), key=lambda r: str(r["id"]))


def utc_of(rid: str) -> str:
    """The UTC minute in a record id (YYYYMMDDTHHMMZ), or ""."""
    m = UTC.search(rid)
    return m.group(0) if m else ""


def as_list(val: object) -> List[str]:
    """A front-matter value as a list of strings."""
    if isinstance(val, list):
        return val
    return [str(val)] if val else []


def session(rec: Dict[str, object]) -> str:
    """The model and session of a record's by: field, without its time."""
    parts = str(rec.get("by", "")).split()
    return " ".join(parts[:2]) if len(parts) >= 3 else ""


def charter_questions(space: Path) -> List[List[str]]:
    """The (id, text) rows of the charter's Questions table."""
    path = space / "CHARTER.md"
    rows = []
    if not path.exists():
        return rows
    for line in path.read_text().splitlines():
        m = re.match(r"^\|\s*(Q\d+)\s*\|\s*([^|]+)\|", line)
        if m:
            rows.append([m.group(1), m.group(2).strip()])
    return rows


def build(space: Path, today: str) -> List[str]:
    """Write the two views; return the check flags."""
    finds = records(space, "findings")
    vers = records(space, "verifications")
    aprs = records(space, "appraisals")
    syns = records(space, "syntheses")
    oqs = records(space, "questions")
    rpts = records(space, "reports")
    flags = []  # type: List[str]

    def flag_once(line: str) -> None:
        if line not in flags:
            flags.append(line)

    by_id = {str(f["id"]): f for f in finds}
    status = {fid: "extracted" for fid in by_id}
    expiry = {fid: str(f.get("stale_after", "9999")) for fid, f in by_id.items()}
    touched = {}  # type: Dict[str, str]
    events = []
    for v in vers:
        ids = as_list(v.get("findings")) or FND.findall(str(v["_body"]))
        events.append((str(v["id"]), "ver", v, ids))
    for a in aprs:
        events.append((str(a["id"]), "apr", a, as_list(a.get("finding"))))
    for eid, kind, rec, ids in sorted(events, key=lambda e: e[0]):
        for fid in ids:
            if fid not in by_id:
                flags.append(f"FLAG {eid}: cites unknown finding {fid}")
                continue
            if kind == "ver":
                own, theirs = session(by_id[fid]), session(rec)
                if not theirs:
                    flag_once(f"FLAG {eid}: its by: line names no session, "
                              "so it verifies nothing")
                    continue
                if not own:
                    flag_once(f"FLAG {eid}: a finding it verifies names no "
                              "session in its by: line, so it is not counted")
                    continue
                if own == theirs:
                    flags.append(f"FLAG {eid}: verified by the session "
                                 f"that wrote {fid}; not counted")
                    continue
                res = str(rec.get("result", "verified"))
                status[fid] = {"corrected": "superseded",
                               "failed": "failed"}.get(res, "verified")
                if res == "verified" and rec.get("stale_after"):
                    expiry[fid] = str(rec["stale_after"])
            else:
                status[fid] = str(rec.get("status", status[fid]))
            touched[fid] = max(touched.get(fid, ""), utc_of(eid))
    for s in syns:
        for cid in re.findall(r"\b(?:src|rpt|svy)-\d{8}T\d{4}Z-[0-9a-f]{4}",
                              str(s["_body"])):
            flags.append(f"FLAG {s['id']}: a synthesis cites {cid}")
    stamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%MZ")
    head = (f"<!-- generated by research-views.py at {stamp}; "
            "do not edit by hand -->\n")
    rows = ["| id | aliases | title | questions | status | strength | stale |",
            "|---|---|---|---|---|---|---|"]
    for fid, f in by_id.items():
        stale = "yes" if expiry[fid] < today else ""
        rows.append(f"| {fid} | {', '.join(as_list(f.get('aliases')))} | "
                    f"{f.get('title', '')} | "
                    f"{', '.join(as_list(f.get('questions')))} | "
                    f"{status[fid]} | {f.get('strength', '')} | {stale} |")
    (space / "FINDINGS.md").write_text(
        head + f"# Findings\n\n{len(by_id)} findings, as of {stamp}.\n\n"
        + "\n".join(rows) + "\n")
    superseded = set()
    for s in syns:
        superseded.update(as_list(s.get("supersedes")))
    qrows = ["| Q | question | synthesis | confidence | findings by status "
             "| open questions | update due |", "|---|---|---|---|---|---|---|"]
    for qid, text in charter_questions(space):
        live = [s for s in syns if qid in as_list(s.get("question"))
                and str(s["id"]) not in superseded]
        syn = live[-1] if live else None  # type: Optional[Dict[str, object]]
        counts = {}  # type: Dict[str, int]
        for fid, f in by_id.items():
            if qid in as_list(f.get("questions")):
                counts[status[fid]] = counts.get(status[fid], 0) + 1
        tally = ", ".join(f"{k} {n}" for k, n in sorted(counts.items()))
        nq = sum(1 for o in oqs if qid in as_list(o.get("questions")))
        on_q = [fid for fid, f in by_id.items()
                if qid in as_list(f.get("questions"))]
        since = utc_of(str(syn["id"])) if syn else ""
        due = any(expiry[fid] < today for fid in on_q) or any(
            max(touched.get(fid, ""), utc_of(fid)) > since for fid in on_q)
        qrows.append(f"| {qid} | {text} | {syn['id'] if syn else ''} | "
                     f"{syn.get('confidence', '') if syn else ''} | "
                     f"{tally or 'none'} | {nq} | {'yes' if due else ''} |")
    last = rpts[-1] if rpts else None
    watermark = (f"{last['id']}, as of {last.get('as_of', '')}" if last
                 else "no report yet")
    sweeps = [s for s in records(space, "surveys") if s.get("refs_through")]
    refs = (str(sweeps[-1]["refs_through"]) if sweeps
            else "no library sweep yet")
    (space / "STATUS.md").write_text(
        head + f"# Status\n\nAs of {stamp}. Last report: {watermark}. "
        f"Refs swept through: {refs}.\n\n"
        + "\n".join(qrows) + "\n")
    return flags


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("space", type=Path)
    ap.add_argument("--today",
                    default=datetime.now(timezone.utc).strftime("%Y-%m-%d"))
    a = ap.parse_args()
    if not (a.space / "research.yaml").exists():
        sys.exit(f"{a.space}: no research.yaml, not a research space")
    flags = build(a.space, a.today)
    print(f"wrote {a.space / 'FINDINGS.md'}")
    print(f"wrote {a.space / 'STATUS.md'}")
    for f in flags:
        print(f)


if __name__ == "__main__":
    main()
