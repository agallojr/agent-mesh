#!/usr/bin/env /usr/bin/python3
"""Config edits for install.sh that are easier in Python than in shell.

Subcommands, each idempotent and printing one line per change:

  settings <settings.json> <gate> <lore-trigger> <lore-recall>
      merge the mesh hooks and permissions into Claude Code settings
  claude-md <CLAUDE.md> <base.md> <overlay.md>
      make the file's @-import chain reach the two guidance files
  spaces-yaml <spaces.yaml>
      list core, lore and tmp in the bus's spaces.yaml
  identity <file> <template> <repo> <roles> <name> <context> <new-id> [<py>]
      create the node identity file, or update REPO_PATH and roles in it;
      a non-empty <py> sets MESH_PYTHON, and an existing line is kept
  prune-links <config dir> <bus path>
      remove each link directly in the config dir's hooks, skills and
      agents that points into the bus and resolves to nothing

Runs under /usr/bin/python3, any Python 3.6 or later. Writes follow
symlinks, so a settings.json linked into a shared config is edited in place.
"""

import json
import os
import re
import shutil
import sys
import time
from typing import Dict, List, Optional, Set

ALLOW = ["Bash", "Read", "Edit", "Write", "Glob", "Grep", "WebSearch",
         "WebFetch"]
DENY = ["Bash(sudo)", "Bash(sudo:*)"]
# Only a blanket deny of a gated verb, such as Bash(git push:*), gives way to
# the gate. A narrower deny (force-push, say) is kept: the gate allows it.
GIT_DENY = re.compile(r"^Bash\(git (add|commit|push)(:\*| ?\*)?\)$")
IMPORT = re.compile(r"^@(\S+)\s*$")
SPACES_BLOCK = """spaces:
  - {id: core, path: spaces/core, access: rw, librarian: mesh.librarian}
  - {id: lore, path: spaces/lore, access: rw, librarian: mesh.librarian}
  - {id: tmp, path: spaces/tmp, access: rw, librarian: none}
"""


def say(msg: str) -> None:
    print("==> " + msg)


def write_through(path: str, text: str) -> None:
    """Write text to path, following a symlink, after a timestamped backup."""
    if os.path.exists(path):
        stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
        shutil.copyfile(path, "%s.bak-%s" % (path, stamp))
    with open(path, "w") as fh:
        fh.write(text)


def has_hook(groups: List[dict], key: str) -> bool:
    for group in groups:
        for hook in group.get("hooks", []):
            if key in str(hook.get("command", "")):
                return True
    return False


def settings(path: str, gate: str, trigger: str, recall: str) -> None:
    data = {}  # type: Dict
    if os.path.exists(path):
        with open(path) as fh:
            text = fh.read()
        data = json.loads(text) if text.strip() else {}
    changes = []  # type: List[str]
    perms = data.setdefault("permissions", {})
    allow = perms.setdefault("allow", [])
    for rule in ALLOW:
        if rule not in allow:
            allow.append(rule)
            changes.append("allow " + rule)
    deny = perms.setdefault("deny", [])
    for rule in [r for r in deny if GIT_DENY.match(r)]:
        deny.remove(rule)
        changes.append("drop deny %s (the git gate decides)" % rule)
    for rule in DENY:
        if rule not in deny:
            deny.append(rule)
            changes.append("deny " + rule)
    hooks = data.setdefault("hooks", {})
    wanted = [
        ("PreToolUse", "Bash", gate, "git-gate.py"),
        ("PreToolUse", "Bash|WebFetch", trigger, "lore-trigger.py"),
        ("PostToolUseFailure", "Bash|WebFetch", trigger, "lore-trigger.py"),
        ("SessionStart", None, recall, "lore-recall.py"),
    ]
    for event, matcher, command, key in wanted:
        groups = hooks.setdefault(event, [])
        if has_hook(groups, key):
            continue
        group = {"hooks": [{"type": "command", "command": command}]}
        if matcher:
            group = dict([("matcher", matcher)] + list(group.items()))
        groups.append(group)
        changes.append("hook %s %s" % (event, key))
    if not changes:
        say("settings.json already has the mesh hooks and permissions")
        return
    write_through(path, json.dumps(data, indent=2) + "\n")
    for change in changes:
        say("settings.json: " + change)


def reached(start: str, hops: int = 6) -> Set[str]:
    """Real paths the @-import chain from start reaches."""
    seen = set()  # type: Set[str]
    todo = [(start, 0)]
    home = os.path.expanduser("~")
    while todo:
        path, depth = todo.pop(0)
        real = os.path.realpath(path)
        if real in seen or not os.path.isfile(real) or depth > hops:
            continue
        seen.add(real)
        with open(real, errors="replace") as fh:
            lines = fh.read().splitlines()
        fence = False
        for raw in lines:
            line = raw.strip()
            if line.startswith("```") or line.startswith("~~~"):
                fence = not fence
                continue
            match = None if fence else IMPORT.match(line)
            if not match:
                continue
            ref = match.group(1)
            if ref == "~" or ref.startswith("~/"):
                target = home + ref[1:]
            elif os.path.isabs(ref):
                target = ref
            else:
                target = os.path.join(os.path.dirname(real), ref)
            todo.append((target, depth + 1))
    return seen


def claude_md(path: str, base: str, overlay: str) -> None:
    have = reached(path) if os.path.isfile(path) else set()
    missing = [p for p in (base, overlay) if os.path.realpath(p) not in have]
    if not missing:
        say("CLAUDE.md already loads the mesh guidance")
        return
    text = ""
    if os.path.isfile(path):
        with open(path) as fh:
            text = fh.read()
        if text and not text.endswith("\n"):
            text += "\n"
    else:
        text = "# Global Claude Code guidance\n"
    text += "\n# Agent mesh guidance: product base, then the core overlay.\n"
    text += "".join("@%s\n" % p for p in missing)
    write_through(path, text)
    for p in missing:
        say("CLAUDE.md: import " + p)


def spaces_yaml(path: str) -> None:
    text = ""
    if os.path.isfile(path):
        with open(path) as fh:
            text = fh.read()
    if re.search(r"^\s*-\s*\{id:\s*core\b", text, re.M):
        say("spaces.yaml already lists the spaces")
        return
    if re.search(r"^spaces:\s*\[\]\s*$", text, re.M):
        text = re.sub(r"^spaces:\s*\[\]\s*$\n?", SPACES_BLOCK, text,
                      flags=re.M)
    else:
        text = text + ("" if text.endswith("\n") or not text else "\n")
        text += SPACES_BLOCK
    with open(path, "w") as fh:
        fh.write(text)
    say("spaces.yaml: listed core, lore and tmp")


def set_key(lines: List[str], key: str, value: str) -> bool:
    """Set KEY=value on the first KEY= line (dropping any inline comment),
    else on the first commented-out #KEY= line, else on a new last line."""
    for pat in (r"^%s=", r"^#%s="):
        rx = re.compile(pat % re.escape(key))
        for i, line in enumerate(lines):
            if rx.match(line):
                if line.rstrip("\n") == "%s=%s" % (key, value):
                    return False
                lines[i] = "%s=%s\n" % (key, value)
                return True
    lines.append("%s=%s\n" % (key, value))
    return True


def get_key(lines: List[str], key: str) -> Optional[str]:
    for line in lines:
        if line.startswith(key + "="):
            return line.split("=", 1)[1].split("#", 1)[0].strip()
    return None


def identity(path: str, template: str, repo: str, roles: str, name: str,
             context: str, new_id: str, python: str = "") -> None:
    if not os.path.isfile(path):
        with open(template) as fh:
            lines = fh.readlines()
        for key, value in (("AGENT_ID", new_id), ("AGENT_NAME", name),
                           ("AGENT_CONTEXT", context),
                           ("AGENT_ROLES", roles), ("REPO_PATH", repo)):
            set_key(lines, key, value)
        if python:
            set_key(lines, "MESH_PYTHON", python)
        with open(path, "w") as fh:
            fh.writelines(lines)
        os.chmod(path, 0o644)
        say("identity: created %s (AGENT_ID=%s, roles %s)"
            % (path, new_id, roles))
        return
    with open(path) as fh:
        lines = fh.readlines()
    changed = []  # type: List[str]
    if set_key(lines, "REPO_PATH", repo):
        changed.append("REPO_PATH=" + repo)
    if roles and set_key(lines, "AGENT_ROLES", roles):
        changed.append("AGENT_ROLES=" + roles)
    if python and get_key(lines, "MESH_PYTHON") != python \
            and set_key(lines, "MESH_PYTHON", python):
        changed.append("MESH_PYTHON=" + python)
    if changed:
        with open(path, "w") as fh:
            fh.writelines(lines)
    say("identity: %s, AGENT_ID=%s, roles %s%s"
        % (path, get_key(lines, "AGENT_ID"), get_key(lines, "AGENT_ROLES"),
           ("; set " + ", ".join(changed)) if changed else ""))


def prune_links(config: str, bus: str) -> None:
    """Unlink dead links into the bus, one level down in hooks, skills and
    agents. A link counts as into the bus when its target, made absolute
    against the link's folder, starts with the bus path or its real path,
    or lies under the real path once its existing folders are resolved."""
    real = os.path.realpath(bus) + os.sep
    roots = []  # type: List[str]
    for root in (os.path.normpath(bus) + os.sep, real):
        if root not in roots:
            roots.append(root)
    for sub in ("hooks", "skills", "agents"):
        folder = os.path.join(config, sub)
        if not os.path.isdir(folder):
            continue
        for name in sorted(os.listdir(folder)):
            entry = os.path.join(folder, name)
            if not os.path.islink(entry) or os.path.exists(entry):
                continue
            target = os.path.normpath(
                os.path.join(folder, os.readlink(entry)))
            if any(target.startswith(root) for root in roots) \
                    or os.path.realpath(target).startswith(real):
                os.unlink(entry)
                say("removed dead link " + entry)


def main(argv: List[str]) -> int:
    cmds = {"settings": (settings, 4), "claude-md": (claude_md, 3),
            "spaces-yaml": (spaces_yaml, 1), "identity": (identity, 7),
            "prune-links": (prune_links, 2)}
    if len(argv) < 2 or argv[1] not in cmds:
        print(__doc__, file=sys.stderr)
        return 2
    func, nargs = cmds[argv[1]]
    if argv[1] == "identity" and len(argv) - 2 == nargs + 1:
        nargs += 1  # the optional MESH_PYTHON
    if len(argv) - 2 != nargs:
        print("%s takes %d arguments" % (argv[1], nargs), file=sys.stderr)
        return 2
    func(*argv[2:])
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
