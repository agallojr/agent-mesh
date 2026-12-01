#!/usr/bin/env /usr/bin/python3
"""PreToolUse git gatekeeper for the agent-mesh.

Replaces the blanket `git add/commit/push` deny in settings.json with a
path-scoped gate: the three mutating git ops are permitted ONLY when their
target repository is on an allowlist; everywhere else they are denied.

Why a hook: Claude Code permission rules match the literal command string and
are NOT path-aware, and `deny` beats `allow` at every scope. So "allow git only
in one repo" cannot be expressed as a permission rule. A PreToolUse hook can
add a deny (best-effort), and — with the blanket deny removed from settings —
becomes the sole authority on these ops.

Blob layer: for an `add` that already targets an allowlisted repo, a second
enforcement layer rejects staging blob-class files (blocked extensions or
files over BLOB_SIZE_LIMIT). Large results belong by pointer in a record's
`artifacts` field, not committed into git. A file git will store through
git-lfs (an LFS_EXTS type, or a path the target repo's own gitattributes give
filter=lfs with an lfs filter driver configured) is staged as a small pointer,
so the size limit does not apply to it.

Contract (Claude Code PreToolUse):
  stdin  : JSON with tool_name, tool_input.command, and cwd.
  stdout : JSON permissionDecision "deny" to block; nothing (exit 0) to defer
           to the normal permission flow (broad Bash allow lets it through).

Posture: FAIL CLOSED. A gated op is denied unless its target repo can be
affirmatively proven to be on the allowlist. Ambiguity denies.

Allowlist: mesh-git-allowlist.txt in the Claude Code config dir (resolved via
CLAUDE_CODE_CONFIG_DIR / CLAUDE_CONFIG_DIR, else ~/.claude), one absolute repo
path per line, blank lines and #-comments ignored. Paths are resolved to real
paths; a target matches if it equals, or is nested under, an allowlisted path.

Grants: a SWE Pod build or doc task run by a mesh executor works in a code
checkout outside every allowlisted repo. The poller that dispatched it writes
a grant, mesh-git-grants/<task id> in the same config dir, with lines
path=<checkout>, branch=change/<id>, remote=<url> and expires=<epoch s>.
While the grant is live (its path exists and it has not expired), add and
commit are allowed in that checkout, and push only as
`push [-u] [-n] [-q] origin <ref>` with <ref> the granted branch (or
HEAD:<branch>), to an origin whose push URL is the granted remote. No force,
delete, mirror, tags, other refspec or `-c` override. Everything else in a
granted checkout is denied.
"""
# The hyphenated filename is fixed: settings.snippet.json and the install docs
# reference hooks/git-gate.py, and it is executed as a script, never imported.
# pylint: disable=invalid-name

# Lazy annotations so PEP 604 unions (str | None) work under the pinned
# /usr/bin/python3, which on some nodes is 3.9 (evaluates annotations eagerly
# otherwise). Must be the first statement after the docstring.
from __future__ import annotations

import json
import os
import re
import shlex
import subprocess
import sys
import time
from typing import NoReturn

GATED = {"add", "commit", "push"}

# Blob-rejection layer: extensions and size that must not be staged into git.
# Data/model blobs are always denied (belong outside the bus, by pointer).
BLOB_EXTS = frozenset({
    ".nc", ".h5", ".hdf5", ".ckpt", ".npy", ".npz", ".bin", ".pt", ".pth",
    ".safetensors",
})
# Media/archive/reference-document types handled via git-lfs: allowed at any
# size, so the BLOB_SIZE_LIMIT below does NOT apply to them. These are the
# reference artifacts the `refs` library category legitimately stores (papers,
# slides, images). Everything else is still subject to the size limit (catches
# oversized text/logs/unknown blobs). The bus `.gitattributes` must LFS-track
# these same extensions, or they land as raw blobs.
LFS_EXTS = frozenset({
    ".png", ".jpg", ".jpeg", ".gif", ".webp", ".mp4", ".tar", ".zip",
    ".gz", ".tgz", ".pdf", ".pptx", ".docx",
})
# 5 MB; not applied to LFS_EXTS, nor to a path the target repo's
# gitattributes route through git-lfs (_lfs_tracked)
BLOB_SIZE_LIMIT = 5 * 1024 * 1024

# Resolve the config dir the way Claude Code does, NOT via ~/.claude: on some
# hosts HOME is not the config-dir parent (e.g. HOME=/quantum-data/agallojr/
# install while config lives in /quantum-data/agallojr/.claude), so ~/.claude
# points at a DEPRECATED/empty config dir with no allowlist and the fail-closed
# gate would silently deny ALL gated git. The live config dir is set by
# CLAUDE_CODE_CONFIG_DIR (current var; CLAUDE_CONFIG_DIR is the legacy alias).
# Fall back to ~/.claude only if neither is set.
_CONFIG_DIR = (
    os.environ.get("CLAUDE_CODE_CONFIG_DIR")
    or os.environ.get("CLAUDE_CONFIG_DIR")
    or os.path.expanduser("~/.claude")
)
ALLOWLIST = os.path.join(_CONFIG_DIR, "mesh-git-allowlist.txt")
GRANTS_DIR = os.path.join(_CONFIG_DIR, "mesh-git-grants")
GRANT_BRANCH = re.compile(r"^change/[a-z0-9][a-z0-9-]*$")
PUSH_FLAGS = {"-u", "--set-upstream", "-n", "--dry-run", "-q", "--quiet",
              "-v", "--verbose", "--porcelain"}

# git global options that take a value; we must skip the value when scanning
# for the subcommand, and capture -C / --git-dir targets.
VALUE_OPTS = {
    "-C", "--git-dir", "--work-tree", "--namespace", "--exec-path",
    "--super-prefix", "-c", "--config-env",
}


def deny(reason: str) -> NoReturn:
    """Emit a PreToolUse deny decision and exit."""
    json.dump({
        "hookSpecificOutput": {
            "hookEventName": "PreToolUse",
            "permissionDecision": "deny",
            "permissionDecisionReason": reason,
        }
    }, sys.stdout)
    sys.exit(0)


def allow_flow() -> NoReturn:
    """Exit emitting nothing: defer to the normal permission flow (the broad
    Bash allow then lets the command through)."""
    sys.exit(0)


def load_allowlist() -> list[str]:
    """Read the allowlist file into resolved real paths ([] if missing)."""
    roots: list[str] = []
    try:
        with open(ALLOWLIST, encoding="utf-8") as fh:
            for line in fh:
                line = line.split("#", 1)[0].strip()
                if not line:
                    continue
                roots.append(os.path.realpath(os.path.expanduser(line)))
    except FileNotFoundError:
        return []
    return roots


def resolvable_literal(value: str) -> bool:
    """True only if the path token is a plain literal the hook can resolve the
    same way the shell will. Any shell-active metacharacter ($ ` ~ glob) means
    the shell will expand it into something the hook cannot see, so a gated op
    with such a target must be denied. The mesh skill always emits a literal
    absolute path, so this never blocks legitimate mesh git."""
    if not value:
        return False
    return re.fullmatch(r"[A-Za-z0-9_./+ @=-]+", value) is not None


def under_allowlist(target: str, roots: list[str]) -> bool:
    """True if target equals, or is nested under, any allowlisted root."""
    target = os.path.realpath(target)
    for root in roots:
        if target == root:
            return True
        if target.startswith(root + os.sep):
            return True
    return False


def load_grants() -> list[dict[str, str]]:
    """Live grants: each a dict with real path, branch, remote. A grant whose
    path is gone, that has expired, or that is malformed is ignored."""
    grants: list[dict[str, str]] = []
    try:
        names = sorted(os.listdir(GRANTS_DIR))
    except OSError:
        return []
    now = time.time()
    for name in names:
        fields: dict[str, str] = {}
        try:
            with open(os.path.join(GRANTS_DIR, name), encoding="utf-8") as fh:
                for line in fh:
                    key, sep, value = line.strip().partition("=")
                    if sep:
                        fields[key] = value
        except OSError:
            continue
        try:
            expires = int(fields.get("expires", ""))
        except ValueError:
            continue
        path = fields.get("path", "")
        if (expires < now or not os.path.isabs(path)
                or not os.path.isdir(path)
                or not GRANT_BRANCH.match(fields.get("branch", ""))
                or not fields.get("remote")):
            continue
        fields["path"] = os.path.realpath(path)
        grants.append(fields)
    return grants


def grant_for(target: str, grants: list[dict[str, str]]) -> dict | None:
    """The live grant whose checkout holds target, if any."""
    target = os.path.realpath(target)
    for grant in grants:
        root = grant["path"]
        if target == root or target.startswith(root + os.sep):
            return grant
    return None


def _norm_remote(url: str) -> str:
    """A remote URL without credentials, trailing slash or .git."""
    url = re.sub(r"^(https?://)[^/@]*@", r"\1", url.strip())
    url = url.rstrip("/")
    return url[:-4] if url.endswith(".git") else url


def check_grant_op(subcommand: str, sub_args: list[str], tokens: list[str],
                   target_dir: str, grant: dict[str, str]) -> None:
    """Deny (and exit) a gated op in a granted checkout unless the grant
    allows it; return when it does."""
    branch = grant["branch"]
    head = tokens[:len(tokens) - len(sub_args)]
    if any(t in ("-c", "--config-env") or t.startswith("--config-env=")
           for t in head):
        deny(f"git {subcommand} denied in a granted checkout: no -c or "
             f"--config-env override is allowed.")
    if subcommand == "add":
        check_add_blobs(sub_args, target_dir)
        return
    if subcommand == "commit":
        return
    flags = [a for a in sub_args if a.startswith("-")]
    args = [a for a in sub_args if not a.startswith("-")]
    bad = [f for f in flags if f not in PUSH_FLAGS]
    refs = {branch, "HEAD:" + branch, "HEAD:refs/heads/" + branch,
            branch + ":" + branch, "refs/heads/" + branch,
            "refs/heads/" + branch + ":refs/heads/" + branch}
    if bad or len(args) != 2 or args[0] != "origin" or args[1] not in refs:
        deny(f"git push denied in a granted checkout: only "
             f"`git -C <checkout> push origin {branch}` is allowed (with -u, "
             f"-n or -q at most); never force, delete, tags or another ref.")
    try:
        url = subprocess.run(
            ["git", "-C", target_dir, "remote", "get-url", "--push",
             "origin"], capture_output=True, text=True, timeout=10,
            check=False).stdout
    except (OSError, subprocess.SubprocessError):
        url = ""
    if _norm_remote(url) != _norm_remote(grant["remote"]):
        deny(f"git push denied: origin's push URL is not the granted remote "
             f"{_norm_remote(grant['remote'])}.")


def split_subcommands(command: str) -> list[str]:
    """Split a compound shell command on the operators Claude Code recognizes.

    We do not need a full shell parser: we only need to isolate each simple
    command so we can inspect any that invoke git. Splitting conservatively
    (treating each fragment independently) is the safe direction — it can only
    cause us to inspect more git invocations, never fewer.
    """
    # Order matters: match two-char operators before one-char.
    parts = re.split(r"\|\||&&|\|&|[;\n|&]", command)
    return [p.strip() for p in parts if p.strip()]


def _starts_with_git(fragment: str) -> bool:
    """True if the fragment's first command word is git (or a path ending
    /git), ignoring leading `env` and VAR=val assignment prefixes."""
    stripped = fragment.strip()
    # drop leading env-assignment / `env ` prefixes
    while True:
        m = re.match(r"^(env\s+|[A-Za-z_][A-Za-z0-9_]*=\S*\s+)", stripped)
        if not m:
            break
        stripped = stripped[m.end():]
    return bool(re.match(r"^(\S*/)?git(\s|$)", stripped))


def git_invocations(fragment: str) -> list[list[str]]:
    """Return tokenized git invocations within a fragment.

    Handles a leading `env VAR=x` and assignment prefixes, and treats the
    first bare `git` token as the start of a git command. If the fragment
    cannot be tokenized, we only force a deny when the fragment *looks like*
    it starts with a git command — otherwise it is unrelated shell (e.g. a
    multi-line Python heredoc whose quoting broke when split) and we defer.
    """
    try:
        tokens = shlex.split(fragment)
    except ValueError:
        if _starts_with_git(fragment):
            return [["\0UNPARSEABLE"]]
        return []
    out: list[list[str]] = []
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        # skip leading env assignments and `env`
        if tok == "env" or re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", tok):
            i += 1
            continue
        if tok == "git" or tok.endswith("/git"):
            out.append(tokens[i:])
            break
        # not a git command start; stop scanning this fragment
        break
    return out


# add flags that mean "stage everything" (trigger a working-tree scan).
_ADD_STAGE_ALL = {"-A", "--all", "-u"}


def _lfs_tracked(path: str, repo_dir: str) -> bool:
    """True if git in `repo_dir` will store `path` through git-lfs: its
    gitattributes give it filter=lfs AND an lfs filter driver is configured
    (with no driver git stages the raw file despite the attribute). Any
    error means False, so the size check still applies (fail closed)."""
    def git(*args: str) -> str:
        res = subprocess.run(["git", "-C", repo_dir, *args],
                             capture_output=True, text=True, timeout=10,
                             check=False)
        return res.stdout.strip() if res.returncode == 0 else ""
    try:
        attr = git("check-attr", "filter", "--", path)
        driver = (git("config", "--get", "filter.lfs.process")
                  or git("config", "--get", "filter.lfs.clean"))
    except (OSError, subprocess.SubprocessError):
        return False
    return attr.endswith(": filter: lfs") and bool(driver)


def _blob_reason(path: str, repo_dir: str | None = None) -> str | None:
    """Return a deny reason if `path` is a blob-class file, else None.
    Blob = blocked extension (regardless of existence), or an existing file
    over BLOB_SIZE_LIMIT that git in `repo_dir` would not store via LFS."""
    ext = os.path.splitext(path)[1].lower()
    if ext in BLOB_EXTS:
        return (
            f"git add denied: '{path}' has a blocked blob extension ({ext}). "
            f"Reference large results by pointer in the record's `artifacts` "
            f"field instead of committing them."
        )
    if ext in LFS_EXTS:
        return None  # git-lfs handles these at any size; skip the size check
    try:
        if os.path.isfile(path) and os.path.getsize(path) > BLOB_SIZE_LIMIT:
            if repo_dir and _lfs_tracked(path, repo_dir):
                return None  # staged as an LFS pointer, not as this file
            return (
                f"git add denied: '{path}' exceeds the "
                f"{BLOB_SIZE_LIMIT}-byte blob size limit. Reference large "
                f"results by pointer in the record's `artifacts` field "
                f"instead of committing them."
            )
    except OSError:
        return None
    return None


def _find_blob_in_tree(root: str) -> str | None:
    """Best-effort walk of `root` (skipping any `.git` dir) for the first
    blob-class file. Returns its path or None. Fail-safe: on any error return
    None so the hook defers rather than denying spuriously. Stops at the first
    offender."""
    try:
        for dirpath, dirnames, filenames in os.walk(root):
            if ".git" in dirnames:
                dirnames.remove(".git")  # never recurse into a .git dir
            for name in filenames:
                full = os.path.join(dirpath, name)
                ext = os.path.splitext(name)[1].lower()
                if ext in BLOB_EXTS:
                    return full
                if ext in LFS_EXTS:
                    continue  # git-lfs handles these at any size
                try:
                    if (os.path.getsize(full) > BLOB_SIZE_LIMIT
                            and not _lfs_tracked(full, root)):
                        return full
                except OSError:
                    continue
    except OSError:
        return None
    return None


def check_add_blobs(add_args: list[str], target_dir: str) -> None:
    """For an allowlisted `git add`, deny if it would stage a blob-class file.
    `add_args` are the tokens after the `add` subcommand token."""
    stage_all = False
    paths: list[str] = []
    for tok in add_args:
        if tok in _ADD_STAGE_ALL or tok == ".":
            stage_all = True
        elif tok.startswith("-"):
            continue  # other add flag (-f/--force, -p, --pathspec-*, etc.)
        else:
            paths.append(tok)

    # Explicit path args: check each plain resolvable literal.
    for p in paths:
        if not resolvable_literal(p):
            continue
        full = p if os.path.isabs(p) else os.path.join(target_dir, p)
        reason = _blob_reason(full, target_dir)
        if reason:
            deny(reason)

    # Stage-everything (or no explicit paths): best-effort working-tree scan.
    if stage_all or not paths:
        offender = _find_blob_in_tree(target_dir)
        if offender:
            deny(_blob_reason(offender, target_dir) or (
                f"git add denied: '{offender}' is a blob-class file. "
                f"Reference large results by pointer in the record's "
                f"`artifacts` field instead of committing them."
            ))


def _parse_git_target(tokens: list[str], cwd: str) -> tuple[
        str | None, list[str], str, bool, bool]:
    """Scan git global options up to the subcommand.

    Returns (subcommand, sub_args, target_dir, explicit_target,
    target_resolvable): the subcommand token (None if absent), the tokens
    after it, the effective repo dir after -C/--git-dir, whether the target
    was set explicitly, and whether every target path token was a plain
    literal the hook can resolve."""
    target_dir = cwd
    explicit_target = False  # set by -C / --git-dir
    target_resolvable = True  # cleared if a path token isn't a plain literal
    i = 1  # tokens[0] == git (or .../git)
    subcommand = None
    while i < len(tokens):
        t = tokens[i]
        if t == "-C" and i + 1 < len(tokens):
            # -C is relative to the prior -C / cwd
            nxt = tokens[i + 1]
            if not resolvable_literal(nxt):
                target_resolvable = False
            target_dir = nxt if os.path.isabs(nxt) else os.path.join(
                target_dir, nxt)
            explicit_target = True
            i += 2
            continue
        if t == "--git-dir" and i + 1 < len(tokens):
            gd = tokens[i + 1]
            if not resolvable_literal(gd):
                target_resolvable = False
            base = gd if os.path.isabs(gd) else os.path.join(target_dir, gd)
            # strip a trailing /.git to get the work tree root
            target_dir = re.sub(r"/\.git/?$", "", base) or base
            explicit_target = True
            i += 2
            continue
        if t.startswith("--git-dir="):
            gd = t.split("=", 1)[1]
            if not resolvable_literal(gd):
                target_resolvable = False
            base = gd if os.path.isabs(gd) else os.path.join(target_dir, gd)
            target_dir = re.sub(r"/\.git/?$", "", base) or base
            explicit_target = True
            i += 1
            continue
        if t in VALUE_OPTS:
            i += 2  # skip option and its value
            continue
        if t.startswith("-"):
            i += 1  # some other global flag/option=value form
            continue
        subcommand = t
        break

    sub_args = tokens[i + 1:] if subcommand is not None else []
    return subcommand, sub_args, target_dir, explicit_target, target_resolvable


def analyze_git(tokens: list[str], fragment: str, cwd: str,
                roots: list[str], cwd_trusted: bool,
                grants: list[dict[str, str]]) -> None:
    """Inspect one tokenized git invocation. Deny (and exit) if it is a gated
    op whose target repo is not provably on the allowlist. Otherwise RETURN so
    remaining invocations in a compound command are still inspected — never
    exit-allow here, or `git status && git push` would slip the push through.

    cwd_trusted is False when the command contains a directory-changing
    construct (cd/pushd/popd); a gated op that relies on cwd (no explicit
    -C/--git-dir) is then denied, since the effective directory at exec time
    may differ from the cwd the hook was given."""
    if tokens == ["\0UNPARSEABLE"]:
        # We could not tokenize this git fragment — almost always because a
        # quoted shell metacharacter (e.g. |, ;, & inside '...') made
        # split_subcommands cut through a quoted string, leaving a dangling
        # quote that shlex rejects. Only the three gated verbs justify failing
        # closed here; a read-only op (config/status/log/diff/...) that merely
        # tripped the splitter must NOT be denied. If the fragment names a
        # gated verb we still deny (can't trust the parse); otherwise defer.
        if re.search(r"(^|\s)(add|commit|push)(\s|$)", fragment):
            deny(
                "git command could not be parsed and names a gated op "
                "(add/commit/push); denying by policy. Emit a literal "
                "`git -C /abs/repo <add|commit|push> ...` on its own line."
            )
        return

    (subcommand, sub_args, target_dir, explicit_target,
     target_resolvable) = _parse_git_target(tokens, cwd)
    cleanly_gated = subcommand in GATED

    # Fail-closed on command substitution: $(...) or backticks make shlex
    # word-split the substitution, so subcommand detection can be fooled (e.g.
    # `git -C $(echo x) push` splits so `push` is missed and a junk token
    # looks like the subcommand). If a git fragment contains substitution and
    # names a gated keyword, but we did NOT cleanly parse a gated subcommand,
    # we cannot trust the parse — deny. A clean parse (`git -C /repo commit -m
    # "$(date)"`) is unaffected: substitution there is only in later args.
    if not cleanly_gated and re.search(r"\$\(|`", fragment) and \
       re.search(r"(^|\s)(add|commit|push)(\s|$)", fragment):
        deny(
            "git command uses command substitution ($(...) or backticks) the "
            "gate cannot reliably parse around a gated op. Emit a literal "
            "`git -C /abs/repo <add|commit|push> ...`."
        )

    if subcommand is None:
        # `git` with no subcommand (e.g. `git --version` consumed) — harmless.
        return

    if not cleanly_gated:
        return  # pull/fetch/status/log/etc were never gated

    # Gated op: require the target to be provably on the allowlist, or in a
    # live grant's checkout.
    if not roots and not grants:
        deny(
            f"git {subcommand} is gated: no mesh-git allowlist configured "
            f"({ALLOWLIST})"
        )
    if not explicit_target and not cwd_trusted:
        deny(
            f"git {subcommand} denied: command changes directory (cd/pushd) so "
            f"the effective repo can't be trusted from cwd. Use "
            f"`git -C <allowlisted-repo> {subcommand} ...` instead."
        )
    if not target_resolvable:
        deny(
            f"git {subcommand} denied: target path uses shell expansion "
            f"($VAR, $(...), ~, or a glob) the gate cannot resolve. Emit a "
            f"literal absolute path: `git -C /abs/path/to/repo {subcommand} "
            f"...`."
        )
    grant = grant_for(target_dir, grants)
    if grant is not None:
        check_grant_op(subcommand, sub_args, tokens, target_dir, grant)
        return
    if under_allowlist(target_dir, roots):
        # Allowlist passed. For `add`, run the additional blob-rejection layer
        # before deferring; commit/push are unaffected.
        if subcommand == "add":
            check_add_blobs(sub_args, target_dir)
        return
    deny(
        f"git {subcommand} denied: target repo '{target_dir}' is not on the "
        f"mesh-git allowlist. Use `git -C <allowlisted-repo> {subcommand} ...` "
        f"or add the repo to {ALLOWLIST}."
    )


def main() -> None:
    """Read the PreToolUse payload from stdin and gate any git invocations."""
    raw = sys.stdin.read()
    try:
        payload = json.loads(raw) if raw else {}
    except (json.JSONDecodeError, ValueError):
        # Can't read the request — do not silently allow a gated op.
        # Deferring is safe here: only actual git invocations get inspected,
        # and if we can't parse we simply defer to normal flow. But since the
        # blanket deny is gone, defer would ALLOW. So fail closed by denying
        # only when we cannot tell — however with no command we cannot even
        # know it is git. Safest: defer (non-git commands must not be blocked).
        allow_flow()

    if payload.get("tool_name") != "Bash":
        allow_flow()

    command = payload.get("tool_input", {}).get("command", "") or ""
    cwd = payload.get("cwd") or os.getcwd()

    # Fast path: no git token at all.
    if not re.search(r"(^|[\s;|&])git(\s|$)", command) and \
       "/git " not in command:
        allow_flow()

    # If the command changes directory, cwd can't be trusted for a gated op
    # that relies on it (must use explicit -C/--git-dir).
    cwd_trusted = not re.search(r"(^|[\s;|&(])(cd|pushd|popd)(\s|$)", command)

    roots = load_allowlist()
    grants = load_grants()
    for fragment in split_subcommands(command):
        for tokens in git_invocations(fragment):
            analyze_git(tokens, fragment, cwd, roots, cwd_trusted, grants)
    # No gated git invocation found → defer to normal flow.
    allow_flow()


if __name__ == "__main__":
    main()
