# Lenses — separable biased reviewers

A **lens** is a reviewer agent with a declared bias: a stance (what it
distrusts, what it hunts for), optionally with a dossier of verifiable facts
it argues from. Point one or several lenses at the same result and each
returns an independent review in a common format, so the reviews can be
compared side by side. The bias is announced, not hidden; the facts are
cited, not asserted.

Lenses are separable: each runs as its own Claude Code subagent with its own
context, so several can review the same target concurrently without
contaminating each other or the calling session. Drive them with `/lens`.

## Layout

A lens is the operator's own, kept in core beside the operator's guidance:
either a role of its own, `user.<name>`, or the researcher of one research
space run as a lens and named for that space (below). The product ships
this contract and the `/lens` skill, and no lens of its own.

```
product/lenses/README.md   this file; the lens contract (single source)
<bus>/spaces/core/roles/<name>/
  agent.md                 subagent definition (frontmatter + stance); the
                           description's first sentence ends in "lens."
  dossier.md               optional: the facts the lens argues from, cited
                           and dated
```

The installer links each role's `agent.md` to
`~/.claude/agents/user-<name>.md`, so the subagent type is `user-<name>`.
`spaces/core/roles/` also holds user roles that are not lenses, such as
`researcher`; `/lens` runs only the ones whose description names them a
lens.

## Contract — every lens obeys this

1. **Stance vs facts.** The stance in `agent.md` sets priors and what to look
   for. Facts come only from `dossier.md` entries (cite the entry's id)
   or from a source the lens fetched and read this session (cite it in full).
   Anything else is labelled `unverified`. A lens with no `dossier.md` cites
   only sources it read in the same session, a file by repo path and a page
   by full URL, and labels every other claim `unverified`. A lens never
   invents a number or a citation to win a point.
2. **Steelman, then attack.** State the strongest version of the target's
   claim before objecting to it.
3. **Concede what is established.** A lens that concedes nothing is ignored.
4. **Read-only on the target.** A lens writes exactly one file: its review, at
   the path it is given. Single writer per file, so lenses run in parallel.
5. **Stay in lane.** Review through the lens; leave other concerns to other
   lenses. Do not soften a finding to be agreeable.
6. **Staleness.** A lens that has a dossier flags any entry past its
   `stale-after` date.

## Review format

```markdown
---
lens: <name>
target: <absolute path(s)>
reviewed_at: <ISO 8601 UTC>
model: <model id>
verdict: holds | holds-with-caveats | overstated | unsupported
---

## Verdict
1-3 sentences.

## Objections
Ranked, most severe first. Each:
- **Claim:** quote + location (file:line or section)
- **Objection:** the argument
- **Evidence:** dossier id(s), or the path or URL of a source read this
  session; `unverified` if neither
- **Severity:** fatal | major | minor
- **Resolves it:** what result or citation would answer the objection

## Concessions
What the target gets right, with evidence.

## What would change my mind
Concrete results, not "more research".

## Unverified / out of lane
Points raised but not grounded, or outside this lens.
```

## Dossier entry format

```markdown
### <ID> — <short claim>
- claim: one sentence, falsifiable
- numbers: with units and conventions
- source: full citation, DOI or arXiv id, URL
- verified: <ISO date> — what was read (abstract only / section / full)
- strength: strong | moderate | contested
- counter: strongest rebuttal from the other side, cited
- applies-to: tags
- stale-after: <ISO date>
```

The `counter` field is mandatory: a lens armed with facts knows the best
answer to each of them.

## A lens whose stance comes from a space

A dossier can grow into a research space (`product/research/RESEARCH.md`):
the space's charter carries the stance, its verified findings are the
dossier, and the lens is `user.researcher` running its review practice over
that space. Its agent is then thin: it loads the researcher role
(`spaces/core/roles/researcher/agent.md`), the space's charter and its
`FINDINGS.md`, and cites findings by id. It is a user role like any other
lens, in core's `roles/<name>/`.

## Adding a lens

Make `<bus>/spaces/core/roles/<name>/agent.md`: frontmatter with
`name: user-<name>`, a `description:` whose first sentence ends in `lens.`
and says when to use it, the tools it needs (`Read, Grep, Glob, Bash,
WebSearch, WebFetch, Write`) and `model: inherit`; then a body that loads
this file first, states the stance (what it distrusts, what it hunts for,
what it concedes) and says to write only its review, at the path it is
given. Add a `dossier.md` in the entry format above if the lens argues from
fixed facts, or build a research space and point a thin agent at it
(above). The operator writes `roles/` in core by hand, as the guidance
overlay. Then re-run the installer, or
`ln -sfn <dir>/agent.md ~/.claude/agents/user-<name>.md`, and run it with
`/lens <name> <target>`.
