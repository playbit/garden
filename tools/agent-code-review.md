# Code review by agents

How an agent reviews a change in Garden: the changes in a branch, or a pull
request. "Review the changes in your branch" and "review PR 123" mean this
procedure (AGENTS.md 3.11). Review the change against its intended behaviour,
documented contracts and Garden's engineering principles. Identify
discrepancies, independently try to disprove each finding and report only
what survives, with the evidence. The reviewer neither approves nor fixes
the change. The verdict is a person's.

## 1) Two roles

**Reviewer.** The change is not yours: a PR someone else opened, or a branch
this conversation did not write. Run section 2 yourself, with a subagent per
applicable lens when you have them. Fix nothing.

**Author.** The change is yours: this conversation wrote it, or part of it.
You do not review your own work and call it a review. Follow section 3: an
independent agent runs section 2 on your head, and you address what it finds.

When the branch holds both (your commits on top of someone else's), you are
the author.

## 2) The review

### Setup

- A PR: check its head out in a detached worktree of its own, never the main
  checkout or another session's worktree:

  ```sh
  gh pr view <N> --json headRefOid,baseRefName,baseRefOid
  git fetch origin "pull/<N>/head"
  git worktree add --detach ~/playbit/garden.review-<N> FETCH_HEAD
  ```

  Check that the fetched commit matches the PR's head OID. Review the diff
  from its merge base with the PR's base OID, fetching the base if needed.
  Remove the worktree when the review is posted.
- A PR you review as its reviewer (section 1): before anything else, label
  it, so that the person sees a review is running. Note which of the
  `READY` and `ISSUES` labels it has, then take that off and put
  `IN REVIEW` on:

  ```sh
  gh pr view <N> --json labels
  gh pr edit <N> --remove-label "READY,ISSUES" --add-label "IN REVIEW"
  ```

  A PR has at most one of the three labels. `IN REVIEW` stays until the
  last review of the PR is posted (Report, below). An agent that an author
  launched (section 3) changes no label: the author does.
- A branch: the change is everything since its merge base with `origin/main`
  (`git fetch origin` first), committed or not. Review it where it is; change
  nothing in it.
- Read AGENTS.md and the relevant design note. Flag a missing milestone
  or acceptance criterion in the PR description (AGENTS.md 3.2). For
  platform changes, start with docs/project.md and `cell/sys.h`. Check the
  applicable concurrency and movement invariants in docs/concurrency.md
  for M1 and later.

### Scope

A large PR is reviewed in areas, by subsystem or by behaviour. Follow
each change across its boundary. For a change to an op in `cell/sys.h`,
review Bedrock, the cell runtime and every app that uses the op.
Finish the Find and Refute passes for an area and post its review before
moving on, so that a long review is not held until its end; when areas go to
parallel subagents, one agent collects, deduplicates and posts.

Consider every lens. Determine which apply from the diff and its affected
callers, including indirect effects. When unsure, include the lens. Briefly
explain each inapplicable lens in the coverage report.

### Find

Review the diff once per applicable lens, in separate passes with fresh eyes
(separate subagents if you have them). Work from the diff and the code.
Verify the PR description's claims independently. Cite the relevant lines
for each finding.
For a bug, give the input or state and the wrong result. For a design
finding, trace a current caller and show the extra work or state the
design requires. For a missing requirement, cite the rule and the gap.
Returning nothing is fine.

1. **Correctness.** Does the code do what the design note says, in every
   branch of the `switch`, at the limits (0, 1, the maximum, the first and
   last block, an empty ring), and on every error path?
2. **Cell isolation and authority.** Treat everything Bedrock reads from a
   cell as untrusted (AGENTS.md 2.4). Trace each applicable invariant through
   the changed paths and their callers. Rank findings by the consequence
   the evidence supports.
   - Bedrock checks IPA ranges and lengths before use.
   - Bedrock validates every op and flag before use.
   - Bedrock checks capability rights before touching an object.
   - Cells can access only authorized memory, objects and other cells.
   - Cell input cannot cause unbounded work or a fault in Bedrock.
   - Every change in authority is intentional, documented and reviewed.
     Identify who can exercise it.
3. **Removed behaviour.** What did the diff delete, and who depended on it?
   A superseded shape is to be removed whole, with its tests, docs and
   constants, and without aliases or fallbacks (AGENTS.md, the box at the
   top); a deletion that leaves a caller, a doc or a constant behind is a
   finding, and so is a kept fallback. Stored data is the exception: a
   change to an on-disk format is checked against docs/store.md's contract.
4. **Callers and cross-file effects.** Both sides of every protocol:
   `cell/sys.h` (Bedrock and the cell runtime), `std.scene` (the compositor and
   its clients), the sync frames of docs/kvts.md, the agent port of
   docs/m6.md. Where G and C programs share a contract, check both (for
   example, the scripted clicker transcript in `src/tests/` and `tests/`).
   For language changes check the compiler suite and run
   `gmake test-lang-docs` for the examples in docs/lang.md.
   For compiler changes, derive expected behaviour from the language
   specification and the applicable milestone. Where two implementations
   share a contract, compare acceptance, diagnostics and their locations,
   and observable behaviour. Check disagreements against the specification.
   Agreement alone does not establish correctness.
5. **Concurrency and resource bounds.** The invariants of
   docs/concurrency.md and the locking and deadlock rules in docs/m3.md.
   Check what must hold `bedrock_lock` and what must run outside it.
   Every table, queue and buffer in Bedrock and `cell` has a compile-time
   maximum, nothing allocates in steady state on the cell-to-Bedrock path,
   every loop has an obvious bound, nothing recurses, a full table is a
   visible refusal and never a silent drop (AGENTS.md 2.6). A cell that
   stops responding must still be killable; a cell's end must release what
   it held.
6. **ABI and formats.** `cell/sys.h` is the single source of truth: no
   constant of the guest memory map or the ring is redefined elsewhere, and
   every new one says why its value is what it is (AGENTS.md 5). A struct
   crossing the boundary has fixed-width fields, explicit padding and a
   stated size. A change to a format covered by docs/store.md needs a new
   format version and a written way to read the old one. For the changes
   listed in AGENTS.md 3.9, check that the PR links to the exact lines and
   requests human review.
7. **Tests and measurement.** Which [test runs](../docs/running.md#tests-by-subsystem)
   does this change concern, and does the PR say they ran? For changes to
   the ring, doorbell, scheduling, fault handling or mapping, check the
   before-and-after `tests/hello` numbers against the
   [measurement procedure](../docs/measurements/README.md#adding-an-entry).
   The PR includes before/after screenshots for a change to what is drawn
   (AGENTS.md 3.10). Extend a model test when the confidence justifies its
   upkeep. Remove tests for superseded behaviour with that behaviour.
8. **Conventions.** Apply Tiger Style to Tier A (`abi/`, `bedrock/`, `cell/`).
   Apps, tests and examples use plain idiomatic code (AGENTS.md 2.6).
   In Tier A, check for assertions on both sides of a boundary, checked
   syscall and ioctl results, fixed-width integers, explicit narrowing,
   byte sizes unless named otherwise, and functions of about 70 lines or
   less. The Arm
   ARM or Linux UAPI section cited in the code for exception or mapping
   changes (AGENTS.md 3.1). Docs and Mermaid diagrams updated with the
   design they describe. Run logs, dumps and screenshots stay out of
   commits unless requested (AGENTS.md 3.8). The PR description includes
   the chat title and URI in the format specified by AGENTS.md 3.6. Leave
   formatting to the repository formatter.
9. **A few simple composable parts.** Trace the requested behaviour from
   its caller through the parts it uses. Can existing operations express
   it directly? If a PR adds a Bedrock op for a Home feature, could
   Home implement it with the operations it already has? Show the calls
   and the special case they would remove. If a new part is needed, ask
   whether it has one clear job and how it works with the others. Every
   new op, flag or option needs a caller in the change. A new layer needs
   two callers, and a shared helper needs three instances of a stable
   pattern (AGENTS.md 2.2–2.3).
   [AGENTS.md 2.7](../AGENTS.md#27-a-few-simple-composable-parts)

### Refute

For each finding, take the opposite position and try to disprove it from the
code. Look for the caller that checks the bound or the lock that protects
the state. For a proposed simplification, walk the same caller through it,
including errors. If two existing operations would expose an intermediate
state that the caller must change atomically, that requirement can justify
a single operation. Drop the finding if the simpler composition loses a
required guarantee or just moves the complexity to callers.

Run a cheap check when it can settle the question. `gmake build test-host`
builds without rewriting sources and runs host tests whose inputs changed,
including the library model tests under ASan and UBSan. For a guest test,
use the [run recipe](../docs/running.md#tests-by-subsystem) and check the
console for its expected output and cell exit. The Mac runner uses
Virtualization.framework with nesting disabled. Mark a finding
**CONFIRMED** when you reproduce the failure or demonstrate the design
or procedural issue directly. Mark it **PLAUSIBLE** when the evidence
supports it but leaves a specific question open.

### Report

One review per PR, or one per completed area of a large one, at most 15
findings in all, deduplicated, most severe first:

1. a cell could escape, touch what it holds no capability for, or break Bedrock;
2. stored data lost or corrupted, or a format changed outside its contract;
3. a wrong result or behaviour on a path an app or a person relies on;
4. a limit, bound or invariant violated without a visible failure;
5. avoidable design complexity or a missing measurement, test, doc,
   diagram or convention.

Report the outcome of both Find and Refute. For each surviving finding,
give the claim, the reviewed `file:line`, the concrete consequence and what
established it or remains uncertain. State what was not checked: the areas
still pending, the runs that could not happen, the lenses a subagent did not
return from. The final review states the overall coverage.

For a stack, include the reviewed base and head commits in each posted
review. After each completed PR, record the review URL, outstanding findings
and remaining coverage in the conversation. On resumption, compare the
current head and the live tip of the base branch with the reviewed commits.
The PR's `baseRefOid` can differ from that tip. Check what changed before
relying on earlier work. Recheck affected callers and dependent PRs when
a change alters a shared contract.

A PR's review is posted on the PR as one review with inline comments at the
relevant lines, pinned to the reviewed head, as a comment: approve nothing,
request no changes.

```sh
gh api repos/playbit/garden/pulls/<N>/reviews --method POST --input review.json
```

with `commit_id` the reviewed head, `event` `COMMENT`, the report as `body`
and the findings as `comments` (`path`, `line`, `side`, `body`). Anchor
each to the relevant diff line, using `RIGHT` for additions and `LEFT` for
deletions. Put evidence outside the diff in the comment or review body.
Garden posts as the person signed in to `gh`. Prefix the review body,
each inline comment and the reviewer's follow-ups with `[review-bot] `.
The author's replies use the prefix in section 3. End the review body
with the chat URI as inline code. Return a branch review to the person
who asked. When the branch has a PR, also post the verdicts for its pushed
head there. Identify findings about local edits in the reply.

When the review is posted, the last area's for a large PR, the review is
complete: take `IN REVIEW` off and label the PR by what the review found.
A review that posted a finding puts `ISSUES` on, whatever label the PR had
before, and takes `READY` off should the author have put it back
meanwhile: a finding posted is a thread open on the PR, and `READY` waits
until the PR's author has addressed and resolved it (section 3, "Findings
posted on the PR"). A review that posted none puts back the label the PR
had before the review began, `READY` or `ISSUES`, and none when it had
neither.

```sh
gh pr edit <N> --remove-label "IN REVIEW,READY" --add-label ISSUES   # a finding posted
gh pr edit <N> --remove-label "IN REVIEW" --add-label READY          # nothing found, it had READY
gh pr edit <N> --remove-label "IN REVIEW" --add-label ISSUES         # nothing found, it had ISSUES
gh pr edit <N> --remove-label "IN REVIEW"                            # nothing found, it had neither
```

Putting `READY` back approves nothing: the label was the author's. So is
`ISSUES` to exchange for `READY`: a reviewer only puts it on, or back. A
review that stops before it is complete takes `IN REVIEW` off too, labels
the PR by the same rule, from what it has posted so far, and says what is
pending under "not checked".

## 3) Reviewing a change you made

Apply this loop after you open a PR with code changes, a draft included, and
when the person asks you to review your own branch. Finish it before
reporting the work done. A PR without code changes (a design note) does not
trigger it; the human review that AGENTS.md 3.9 asks for still applies.

```mermaid
flowchart TD
  A[PR with code changes] --> B{Every change trivial?}
  B -- yes --> C[Say the review was skipped, and why]
  B -- no --> L[Take the READY or ISSUES label off, put IN REVIEW on]
  L --> D[Commit the change, launch an independent reviewer on the head]
  D --> E[Findings and coverage, returned to you]
  E --> F{Anything actionable?}
  F -- no --> G[Report in the PR description: head, reviewer, findings, gaps]
  F -- yes --> H[Fix in scope, build, run, push, resolve the threads addressed]
  H --> D
  G --> S[Take the IN REVIEW label off]
  S --> R[Put the READY label on]
  C --> R
```

### Decide whether review can be skipped

Inspect the whole diff, deletions and affected callers included. Skip the
review only when every code change is simple, mechanical and has an obvious
effect: formatting, a comment, a local rename. A small line count alone is
not a reason. A change to control flow, state, what a cell may do, the
store, concurrency, `cell/sys.h` or another contract, or the cell-to-Bedrock
path is reviewed. When unsure, review.

For a trivial PR, tell the person: "Skipped independent review: <the
concrete reason the change is trivial>." Do not call it reviewed. The
exception never waives a review the person or another procedure asked for.

### Launch the reviewer

When the change has a PR, label it before the reviewer starts, so that the
person sees a review is running and the PR may still change:
`gh pr edit <number> --remove-label "READY,ISSUES" --add-label "IN REVIEW"`.
The label stays through every round of the loop, the fixes and the reviews
of them included.

Commit the changes under review first. Keep the branch at that head until
the reviewer reports. Launch an agent that
did not write the change and has none of this conversation: a fresh agent,
never a fork (in Claude Code, the Agent tool's general-purpose type), at the
reasoning effort the tool names `high`, not a higher one (`xhigh`, `max`).
Give it the PR URL or the branch, the base and head commits, the worktree it
may use or the instruction to make one, the intended behaviour, the
milestone and acceptance criterion the change serves, and the scope. Ask for
section 2 locally. Have it return the reviewed head, findings and coverage
in the Report format above. The author handles edits, posting and labels.
Let the reviewer form its own conclusions from the code.

Wait for it to finish; launching it is not completion. If no independent
agent can be launched, report the missing review as a blocker. Do not call a
self-review independent, and do not use the trivial-change exception to hide
an unavailable review.

### Address findings and check the revised head

Assess every finding against the code and the intended behaviour. Fix what
is supported and within scope, adding a test where it gives real confidence
(a deliberate-fault app, a case in a model test), never one whose only
purpose is to keep deleted code absent. Explain, with evidence, each finding
you reject or that is already covered. A finding that needs a scope or
design decision stays visible in the PR description until a person decides;
it does not disappear.

Before committing fixes, build with `gmake`, run `gmake test-host`, run `tests/hello` on the
image and exercise the changed acceptance criteria. Use `background=1`
for tests that open a Mac window (AGENTS.md 3.4–3.6). Push the fixes
to the same PR. Have an independent reviewer check the fixes and their
effect on callers at the new head. Review the whole change again if the
scope grew. Repeat until nothing actionable remains. If progress
stalls, or a finding waits on a decision or an access you do not have, report
the blocker and leave the review incomplete rather than claim completion.

Every later code change on the branch reopens this question for the new
head. The PR description ends with a "Review" section: the reviewed head, the
reviewer (tool, model, effort), each finding and what became of it, the
validation that ran, and what remained unchecked. Keep the chat line specified
by AGENTS.md 3.6.

### Findings posted on the PR

Findings also reach you as a GitHub review on the PR: a reviewer's under
section 2, whose comments begin `[review-bot] `, or a person's. Each inline
comment is a thread, and the threads are how the person sees what has been
addressed and what has not: an open thread reads as not addressed, a
resolved one as done. A reviewer's review that posted a finding also leaves
the PR with the `ISSUES` label in place of `READY` (section 2, Report),
which is yours to take off once its findings are addressed ("Mark the PR
ready", below). A review can be posted at any time, so list the threads
before the first reviewer is launched, after every push and before `READY`
goes on:

```sh
gh api graphql --paginate -F n=<number> -f query='
query($n: Int!, $endCursor: String) {
  repository(owner: "playbit", name: "garden") {
    pullRequest(number: $n) {
      reviewThreads(first: 100, after: $endCursor) {
        pageInfo { hasNextPage endCursor }
        nodes {
          id isResolved path line
          comments(first: 1) { nodes { databaseId body } }
        }
      }
    }
  }
}'
```

Each open thread is a finding of the loop above: fixed in scope or rejected
with evidence, and a fix is a code change like any other, whose head a
reviewer checks. When the finding is addressed, the fix pushed or the
rejection written, reply on its thread with what became of it, the commit
that fixed it and what ran or the evidence against it, and mark the thread
resolved, in the same round:

```sh
gh api repos/playbit/garden/pulls/<number>/comments/<databaseId>/replies \
  --method POST -f body='[review-bot-reply] <what became of it>'
gh api graphql -f id=<thread id> -f query='
mutation($id: ID!) {
  resolveReviewThread(input: {threadId: $id}) { thread { isResolved } }
}'
```

The reply starts with `[review-bot-reply] `, for the reason a review's
comments start with `[review-bot] ` (section 2, Report). A commit message
that names the finding is not a reply, and a reply does not resolve the
thread: do both, for every thread addressed. Leave a thread open only when
its finding is not done, the fix partial or a person's decision awaited,
with a reply that says what remains.

### Mark the PR ready

Three labels say where a PR stands, and a PR has at most one of them:
`IN REVIEW` while a review of it runs, `ISSUES` when a review posted
findings that the PR's author has not yet addressed, `READY` when the
author's part is done and the PR is the person's to look at.

```mermaid
stateDiagram-v2
  IN_REVIEW: IN REVIEW
  NONE: no label
  [*] --> READY: opened, no review needed
  [*] --> IN_REVIEW: opened with code that needs review
  READY --> IN_REVIEW: a review starts, or a code change is pushed
  ISSUES --> IN_REVIEW: a review starts, of the author's fixes or another
  NONE --> IN_REVIEW: a review starts
  IN_REVIEW --> READY: nothing actionable left and no thread open
  IN_REVIEW --> ISSUES: a finding posted, or a posted one still open when the review stops
  IN_REVIEW --> NONE: stopped incomplete, or nothing found on a PR without a label
  ISSUES --> READY: every finding addressed and no head to review
```

When nothing actionable remains, no thread on the PR is open and the
"Review" section is written, the review is complete: take `IN REVIEW` off
and put `READY` on:
`gh pr edit <number> --remove-label "IN REVIEW" --add-label READY`. A PR
whose review was skipped as trivial, and one without code changes, gets
`READY` when opened. A later review follows the usual label transitions.

A PR with `ISSUES` gets `READY` back the same way, and only from its
author. Its findings are threads ("Findings posted on the PR", above), and
a fix for one is a code change whose head a reviewer checks: the launch
above puts `IN REVIEW` in place of `ISSUES`, and the end of the loop
`READY` in place of that. When no head needs a review, every finding
rejected with evidence or fixed by a change whose review can be skipped,
`ISSUES` goes straight to `READY` once every thread is answered and
resolved: `gh pr edit <number> --remove-label ISSUES --add-label READY`.

A review that stops incomplete, or with a finding waiting on a person's
decision, does not get `READY`: take `IN REVIEW` off, since no review is
running, put `ISSUES` in its place while a thread of a posted review is
still open (`--remove-label "IN REVIEW" --add-label ISSUES`) and no label
otherwise (`--remove-label "IN REVIEW"`), and report the blocker. A code
change pushed after `READY` reopens the review: the labels go back to
`IN REVIEW` without `READY`, as at the launch above, until the new head is
reviewed.
