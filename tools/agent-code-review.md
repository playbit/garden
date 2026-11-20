# Code review by agents

How an agent reviews a change in Garden: the changes in a branch, or a pull
request. "Review the changes in your branch" and "review PR 123" mean this
procedure (AGENTS.md 3.11). It is adversarial: the reviewer's job is to find
what is wrong, then to try to disprove its own findings, and to report only
what survives, with the evidence. Nothing is approved and nothing is fixed by
the reviewer; the verdict is a person's.

## 1) Two roles

**Reviewer.** The change is not yours: a PR someone else opened, or a branch
this conversation did not write. Run section 2 yourself, with a subagent per
lens when you have them. Fix nothing.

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

  The worktree starts without `_build/`: copy `_build/linux/Image` and
  `_build/linux/gen_init_cpio` in from a built checkout, or the first
  `make` rebuilds the kernel (about a minute and a 160 MB download).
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
- Read AGENTS.md (sections 2 and 5 are the rules a change must meet),
  docs/project.md and the design note of the milestone the change serves
  (docs/m*.md, docs/kv*.md, docs/stacks.md, docs/mailbox.md, docs/lang.md),
  and docs/concurrency.md 8 for what every milestone must respect. The PR
  description names the milestone and the acceptance criterion (AGENTS.md
  3.2); if it does not, that is a finding.

### Scope

A large PR is reviewed in areas, by subsystem (`sv/`, `cell/`, `lib/`,
`lang/`, `apps/`, `tests/`, `docs/`) or by behaviour. An area includes its callers and
its effects across the boundary: a change to `cell/sys.h` is reviewed on both
sides, in `sv` and in the cell runtime, and in every app that uses the op.
Finish the Find and Refute passes for an area and post its review before
moving on, so that a long review is not held until its end; when areas go to
parallel subagents, one agent collects, deduplicates and posts.

### Find

Review the diff once per lens, in separate passes with fresh eyes (separate
subagents if you have them). Work from the diff and the code, not from the PR
description's claims: its "Verified" section says what the author believes
ran, not what the code does. Every finding has `file:line` at the reviewed
head and a concrete failure scenario (the inputs or state, then the wrong
result). Returning nothing is fine.

1. **Correctness.** Does the code do what the design note says, in every
   branch of the `switch`, at the limits (0, 1, the maximum, the first and
   last block, an empty ring), and on every error path?
2. **The cell boundary.** Everything `sv` reads from a cell is untrusted: is
   every IPA bounds-checked before use, every op and flag validated, every
   length distrusted, every capability's rights checked before the object is
   touched (AGENTS.md 2.4)? Could a cell reach memory, an object or a cell
   it holds no capability for, or make `sv` loop, allocate or fault? Was
   what a cell may do broadened, silently or not? These are the most severe
   findings there are: a violated invariant in Tier A means a cell escapes,
   data is corrupted or authority is bypassed (AGENTS.md 2.6).
3. **Removed behaviour.** What did the diff delete, and who depended on it?
   A superseded shape is to be removed whole, with its tests, docs and
   constants, and without aliases or fallbacks (AGENTS.md, the box at the
   top); a deletion that leaves a caller, a doc or a constant behind is a
   finding, and so is a kept fallback. Stored data is the exception: a
   change to an on-disk format is checked against docs/store.md's contract.
4. **Callers and cross-file effects.** Both sides of every protocol:
   `cell/sys.h` (sv and the cell runtime), `cell/scene.h` (the compositor and
   its clients), the sync frames of docs/kvts.md, the agent port of
   docs/m6.md. The `.g` twins beside the C apps (`tests.clicker` must still
   print the C clicker's transcript). The language: a change in `lang/` is
   checked by `lang/test.sh` and the examples in docs/lang.md.
5. **Concurrency and resource bounds.** The invariants of
   docs/concurrency.md; everything under the one lock; the deadlock rule.
   Every table, queue and buffer in `sv` and `cell` has a compile-time
   maximum, nothing allocates in steady state on the cell-to-`sv` path,
   every loop has an obvious bound, nothing recurses, a full table is a
   visible refusal and never a silent drop (AGENTS.md 2.6). A cell that
   stops responding must still be killable; a cell's end must release what
   it held.
6. **ABI and formats.** `cell/sys.h` is the single source of truth: no
   constant of the guest memory map or the ring is redefined elsewhere, and
   every new one says why its value is what it is (AGENTS.md 5). A struct
   crossing the boundary has fixed-width fields, explicit padding and a
   stated size. A change under docs/store.md keeps what a person stored
   readable, or the contract is updated in the same change and the PR says
   so. High-blast-radius changes (AGENTS.md 3.9) are flagged in the
   description with links to the lines; a missing flag is a finding.
7. **Tests and measurement.** Which [test runs](../docs/running.md#tests-by-subsystem)
   does this change concern, and does the PR say they ran? A
   change on the cell-to-`sv` path (ring, doorbell, exit handling, MMU
   setup) has before-and-after numbers in an entry of its own under
   docs/measurements/ with the machine, kernel, page size and nesting, or
   it is a finding (AGENTS.md 2.5); so is an entry appended to another
   one's file, and a moved number whose row in
   docs/measurements/README.md still has the old value. A change to what is drawn has frame hashes or screenshots. A change
   in `lib/` has its model test extended when the confidence is worth the
   cost; a removed behaviour has its test removed with it.
8. **Conventions.** Tiger Style in Tier A (`sv/`, `cell/`), not in `apps/`
   and `tests/`, which are written plain and earn no finding for a missing assertion.
   Assertions paired across a boundary. Every syscall and ioctl result
   checked. Fixed-width integers, no implicit narrowing, sizes in bytes
   unless the name says otherwise, functions under about 70 lines. The Arm
   ARM or KVM API section cited in a comment wherever MMU, exception or KVM
   code changed (AGENTS.md 3.1). Docs and Mermaid diagrams updated with the
   design they describe. No run logs, dumps or screenshots in the diff
   (AGENTS.md 3.8). The chat URI in the PR description (AGENTS.md 3.6).
   Formatting is not a finding: `make` runs `tools/format.sh` first.

### Refute

For each finding, take the opposite position and try to disprove it from the
code: the caller that already checks the bound, the lock that is held, the
limit that cannot be reached. Where a check is cheap, run it: `make`
runs the model tests of `lib/` under ASan and UBSan and the language's test
suite on every build; `./run.sh _build/tests/<name>.bin` runs the test that
exercises the path; a deliberate-fault app written in the review worktree,
never committed, reproduces a cell-boundary finding. A run needs nested
virtualization on the Mac; without it, say so under "not checked". Keep
only what survives, marked **CONFIRMED** (reproduced) or **PLAUSIBLE** (not
disproved).

### Report

One review per PR, or one per completed area of a large one, at most 15
findings in all, deduplicated, most severe first:

1. a cell could escape, touch what it holds no capability for, or break `sv`;
2. stored data lost or corrupted, or a format changed outside its contract;
3. a wrong result or behaviour on a path an app or a person relies on;
4. a limit, bound or invariant violated without a visible failure;
5. a missing measurement, test, doc, diagram or convention.

For each finding: the claim, the evidence (`file:line` at the reviewed head,
the failure scenario), the verdict. State what was not checked: the areas
still pending, the runs that could not happen, the lenses a subagent did not
return from. The final review states the overall coverage.

A PR's review is posted on the PR as one review with inline comments at the
relevant lines, pinned to the reviewed head, as a comment: approve nothing,
request no changes.

```sh
gh api repos/rsms/garden/pulls/<N>/reviews --method POST --input review.json
```

with `commit_id` the reviewed head, `event` `COMMENT`, the report as `body`
and the findings as `comments` (`path`, `line`, `side` `RIGHT`, `body`),
each on a line the diff touches. Garden has no bot identity: the review
posts as whoever `gh` is signed in as, and would read as that person's own
words. So everything the agent writes on GitHub in a review starts with the
prefix `[review-bot] `: the review's `body`, the `body` of every inline
comment, and any later comment or reply in the review's threads. The
review's body ends with the chat's URI as inline code, as AGENTS.md 3.6
asks of PR descriptions. A branch's review goes to the person who asked, in
the reply, and on the branch's PR too when it has one.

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
  L --> D[Commit everything, launch an independent reviewer on the head]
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
store, concurrency, `cell/sys.h` or another contract, or the cell-to-`sv`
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

Commit everything first; the reviewer reads a head, not a working tree, and
you change nothing on the branch until it has reported. Launch an agent that
did not write the change and has none of this conversation: a fresh agent,
never a fork (in Claude Code, the Agent tool's general-purpose type), at the
reasoning effort the tool names `high`, not a higher one (`xhigh`, `max`).
Give it the PR URL or the branch, the base and head commits, the worktree it
may use or the instruction to make one, the intended behaviour, the
milestone and acceptance criterion the change serves, and the scope. Ask for
section 2, local only: findings and coverage returned to you, each with the
reviewed head, `file:line`, the failure scenario, the evidence and the
verdict; nothing posted, nothing edited, nothing approved, no label
changed. Let it form its own conclusions from the code.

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

Before pushing the fixes to the same PR, `make` passes and the apps the
change concerns run (AGENTS.md 3.6). Then have a reviewer of the same kind
check the new head: the fixes, their effect on callers, and the whole change
again if the scope grew. Repeat until nothing actionable remains. If progress
stalls, or a finding waits on a decision or an access you do not have, report
the blocker and leave the review incomplete rather than claim completion.

Every later code change on the branch reopens this question for the new
head. The PR description ends with a "Review" section: the reviewed head, the
reviewer (tool, model, effort), each finding and what became of it, the
validation that ran, and what remained unchecked; the chat URI stays, as
AGENTS.md 3.6 asks.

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
gh api graphql -F n=<number> -f query='
query($n: Int!) {
  repository(owner: "rsms", name: "garden") {
    pullRequest(number: $n) {
      reviewThreads(first: 100) {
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
gh api repos/rsms/garden/pulls/<number>/comments/<databaseId>/replies \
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
  [*] --> IN_REVIEW: opened with code changes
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
whose review was skipped as trivial, and one without code changes, never
has `IN REVIEW` and gets `READY` when it is opened.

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
