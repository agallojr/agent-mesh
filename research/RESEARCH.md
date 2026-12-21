# The research layer of a Project Space

- version: research-layer@1 (2026-12-17; §8 Refresh and the optional
  `stale_after`, `refs_since` and `refs_through` fields added 2026-12-21,
  compatible with @1)
- single source for the research layer: its files, categories, record
  formats and checks. The role that works it, `user.researcher`, is the
  operator's own and lives in core, at
  `<bus>/spaces/core/roles/researcher/agent.md` (agent `user-researcher`);
  it points here and does not restate it. `research-views.py` builds the
  views (§7) and runs the checks (§6) over a space. The product ships no
  researcher role.

A Project Space is a project's memory. Any space may carry a research layer,
a SWE Pod layer, both or neither, above the base every space has
(memory-spaces §3.1). A space declares the layer by listing its categories
in `space.yaml` and pinning this file's version in `research.yaml`. A space
that later builds code adds the pod layer; nothing here moves.

## 1. Files

| Path | Kind | Owner or writer |
|---|---|---|
| `research.yaml` | manifest | the operator |
| `CHARTER.md` | mutable, one owner | the operator; changes are decision records |
| `STATUS.md`, `FINDINGS.md` | generated views | anyone may regenerate; never edited by hand |
| `sources/src-<id>-<slug>.md` | one per source | `user.researcher` |
| `surveys/svy-<id>-<slug>.md` | one per survey pass | `user.researcher` |
| `findings/fnd-<id>-<slug>.md` | one claim per file | `user.researcher`; never edited once verified |
| `verifications/ver-<id>-<slug>.md` | one per event | `user.researcher`, not the finding's extracting session |
| `appraisals/apr-<id>-<slug>.md` | one per event | `user.researcher` |
| `syntheses/syn-<id>-<slug>.md` | one per version | `user.researcher`; a new version supersedes |
| `questions/oq-<id>-<slug>.md` | one per open question | `user.researcher` |
| `reports/rpt-<id>-<slug>.md` | one per report | `user.researcher` |
| `journal/jnl-<id>.md` | one per work session | `user.researcher` |

Every file is written to the space by its librarian (memory-spaces §6.3).
Ids are `<prefix>-<YYYYMMDDTHHMMZ>-<4 hex>` (memory-spaces §3.4).

## 2. research.yaml

```yaml
research: 1
layer: research-layer@1          # the pinned version of this file
topic: <one line>
vocabulary: applies_to.md        # optional: the tag list findings use
cites: [core, proj:<other>]      # spaces whose findings this one may cite
```

## 3. The charter

`CHARTER.md` has these sections, in order:

1. **Topic**: one paragraph.
2. **Program ties**: the projects and outputs the work bears on.
3. **Scope rule**: what is in, what is adjacent, what is out, and how
   sources are weighted.
4. **Questions**: `Q1` to `Qn`, each with why it matters, the projects it
   bears on, and what would change its answer. Question ids are never
   reused.
5. **Stance** (optional): the priors, the hunt list and what must be
   conceded. **The space defines the stance**: a researcher working in a
   space with a Stance section takes it for every practice there. A space
   with no Stance section is neutral.
6. **Seeds**: where the work starts.

## 4. Common header

Every record carries the PROTOCOL §7 common header (`schema_version`, `id`,
`title`, `category`, `provenance`, `contexts`, `tags`, `retention`) under
the space's header profile, plus:

```
by: <model id> <session id> <UTC ISO 8601>
```

`by` names the session that wrote the record. It is what the checks in §6
run on.

## 5. Record formats

### Source card

Front-matter: `core_ref` (when the library holds it), `citation`, `doi` or
`arxiv`, `venue`, `refereed` (yes, no, unknown), `published_version_checked`
(date and index), `evidence_kinds`, `relevance` (core, adjacent, primitive,
out), `depth` (key, standard, skim), `questions`. Body: what it is, in two
or three sentences, and why it is in scope.

### Finding

Front-matter: `aliases`, `kind` (theorem, numerical, hardware,
resource-estimate, review-opinion), `venue_weight` (refereed-journal,
refereed-conference, preprint, grey), `strength` (strong, moderate, weak,
contested), `questions`, `bears_on`, `stale_after`; `tags` hold the
`applies_to` vocabulary. Body sections, in order:

- **Claim**: one falsifiable sentence.
- **Numbers**: every value with its unit and its convention.
- **Conditions**: equation, dimension, Re or Pe, grid, kappa, precision,
  statevector, noisy simulation or which QPU, shots.
- **Source**: a source card id and a locator (section, figure, table,
  equation, theorem); or, until a card exists, the full citation.
- **Counter**: the best opposing evidence known, cited. Mandatory.

A finding imported from elsewhere keeps its original verification text in a
**Verification (imported)** section and lists the fields still to fill in
`x-backfill`.

### Verification

Front-matter: `findings` (ids), `result` (verified, corrected, failed),
and, for a `verified` result, an optional `stale_after` (an ISO date): the
finding's new expiry, since the finding itself is never edited. A
finding's effective `stale_after` is that of its newest `verified`
verification that sets one, else its own. Body: what was re-read, at which
locator, and any correction. A correction never edits the finding; it
supersedes it with a new finding.

### Appraisal

Front-matter: `finding`, `status` (corroborated, contested, superseded,
withdrawn), `links` (finding ids, local or qualified). Body: why.

### Synthesis

Front-matter: `question`, `supersedes`, `confidence` (high, medium, low).
Body: the current answer in three to five sentences; the comparison table
the question needs; the findings it rests on; contradictions; what would
change the answer.

### Report

Front-matter: `kind` (delta, question, brief, reading), `as_of` (the last
finding and synthesis it saw). Body: for the operator; every claim cites a
finding or synthesis id.

### Survey

Front-matter: `questions`, `indexes` (library, arXiv, Crossref, OpenAlex,
...), and for a library sweep `refs_since` and `refs_through`: the ref ids
the sweep began after and ended at (refs ids sort by date), so the next
sweep starts where this one stopped. Body: the selection rule and search
strings used, the sources found, included and excluded with a reason each,
and the **reading proposal**: the sources the library lacks, ranked. The
operator picks from it; picked sources enter the library through the ref
queue, never through the survey.

### Journal

Body: who (by), the task, what was read, what was written, what is left.

## 6. Checks

A record that fails a check is not filed, or, if already filed, is
superseded. `research-views.py` prints a `FLAG` line for the first three:

- a verification's `by` session is the session that wrote a finding it
  verifies;
- a synthesis cites a source card, survey or report instead of findings,
  appraisals and earlier syntheses;
- an event cites a finding id the space does not hold.

The writer and the librarian check the rest by reading:

- a report makes a claim with no finding or synthesis id;
- a record cites a space narrower than its own (memory-spaces §3.2), or a
  space `research.yaml` does not list in `cites`.

## 7. Views

`FINDINGS.md`: one row per finding: id, aliases, title, questions, current
status (from verifications and appraisals), strength, stale flag.
`STATUS.md`: per question, the current synthesis and its confidence, counts
of findings by status, open questions, and whether an update is due (§8);
then the as-of watermark of the last report and the `refs_through` of the
last library sweep. The stale flag uses each finding's effective
`stale_after` (§5, Verification). Both are rebuilt from the records.

## 8. Refresh

A refresh brings a space's understanding up to date. It runs only when the
operator asks for one, never on a schedule or a trigger.

- **Refs do not time out; analysis does.** A library ref is a stored
  source and stays as it is. Findings expire at their effective
  `stale_after`, and a synthesis is out of date once a finding on its
  question has changed since it was written: a new verified finding, a
  new verification or appraisal, or a finding that expired. New
  understanding updates the analysis by new records that supersede, never
  by edits.
- **Sources.** New library refs, always: the refs filed after the last
  library sweep's `refs_through`. A general web search only when the
  operator asks for it in the same request, and then only as a reading
  proposal: a source the library lacks enters through the ref queue on
  the operator's pick, never straight into a finding.
- **Two sessions.** A session never verifies its own findings, so a
  refresh is two researcher sessions. The first sweeps, extracts and
  re-verifies expired findings that other sessions wrote; the second,
  fresh, verifies the first's new findings and any expired ones the
  first wrote, appraises, writes the new
  synthesis versions and the delta report.
- **Renewal.** A re-verification that finds an expired finding still holds
  is `verified` with a new `stale_after`; one that finds it wrong is
  `corrected` with a superseding finding, or `failed`.
- **Close.** The second session's delta report states what changed and its
  `as_of`; `STATUS.md` then shows no question with an update due, except
  those the report names as waiting on a reading proposal.
