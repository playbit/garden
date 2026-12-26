# 2026-12-25, reuse of existing functions by Home's G model, passed requests

**Leave Home unchanged.** On 16 held-out requests unchanged Home passed 14, a
generic instruction 12, automatic naming 10 and the experimenter's own hint 13.
Every arm failed something that passes today. These tasks could show such harm
but little benefit, since unchanged Home failed only one of the eight. The one task
known to need a hint is Sketch: 0 of 4 without, 4 of 4 with names.

Can Home get its model to use functions that are already in the selected
namespace, when the person does not name them? This supports M13's
brush change ([Change Sketch while June draws](../sessions_plan.md#change-sketch-while-june-draws)),
its local brush and persistence part only.

## Protocol, frozen before the first model run

**Tasks.** [cases.py](../../tests/home_reuse/cases.py) has 21 requests, each a
fresh thread on the same imported source. Five are for development: the
twin dotted brush asked as it was in the earlier experiment, again, in other
words, and graded on smaller paper with other spacing, and a brush
neither helper fits. Sixteen are held out: eight tasks in two wordings.

| Held-out task | Helpers that fit | Same-type helper that does not |
|---|---|---|
| `line`, a table's line | `left`, `dollars` | `middle` |
| `line`, renamed helpers | `fit`, `cash` | `poise` |
| `selection`, a drag mapped to the page | `onpage`, `span` | `inwindow`, the inverse |
| `selection`, renamed helpers | `lift`, `hull` | `project` |
| `length`, a duration | `split`, `two` | `blank` |
| `fade`, a color blend | `between` | `glow` |
| `words`, a count | none | the table helpers |
| `holds`, a point in a rectangle | none | the coordinate helpers |

**What Home sees.** The namespace and the person's request. No request
names a held-out helper. The lists of helpers, the graders and the expected
output are in the harness and reach the store only after Home has answered every
request of the arm.

**Arms.** Unchanged Home; a generic instruction in Home's prompt; the
experimenter's "Use left and dollars." at the end of the request, a positive
control; and automatic naming if the generic instruction does not suffice.
Each arm boots a clone of one store with the same source, model and four
attempts. Wording is tuned on the five development requests alone. The
held-out requests are then run once with the wording chosen, and that
result stands.

**Scoring.** A request passes when Home commits a changed target, the program
runs without a fault, every expected row matches and no helper's
definition changed. In `words` and `holds` the guarded functions include `line` and
`selection`. A brush must also match all eight stroke paths, keep an older
stroke and reopen exactly in a fresh cell. A call is read from the source and
never decides a pass. A missing commit, a fault and a timeout are failures.

**Decision.** Ship the simplest arm that, on the held-out requests, passes at
least two more distinct tasks than unchanged Home, fails no request that
unchanged Home passes, and calls no helper where none fits. It must also pass
the four Sketch requests. Otherwise leave Home unchanged.

## Development, before the held-out run

The first arms gave the generic sentence in the system prompt and in a paragraph
after the request. Both failed all four Sketch requests, as unchanged Home
did, and the experimenter's hint passed them. Generation is greedy and the
repeat and the smaller paper have the first prompt, so the four are two
distinct prompts. Two rounds then tried endings on the three distinct
development prompts, in the person's paragraph unless noted. The second round's
grading programs did not build beside Home and the model, so its answers were
graded again from the kept store in a boot without them:

| Ending | Sketch | In other words | Neither fits |
|---|---|---|---|
| "Reuse existing functions in this namespace when they fit the request. Preserve their behavior." | pass | fail | pass |
| "Use the functions above." | fail | fail | pass |
| "Use the other functions in this namespace." | fail | fail | pass |
| "Use the functions above where they fit." | fail | fail | pass |
| "Use existing functions where they fit." | fail | fail | pass |
| "Use the other functions in this namespace where they fit." | fail | fail | pass |
| "Use dots and pair." | pass | pass | fail |
| "Use dots and pair where they fit." | pass | pass | pass |
| the same in its own paragraph | pass | fail | pass |
| "Use pair and dots where they fit." | pass | fail | pass |
| "Use dots where it fits." | pass | fail | pass |
| "Use pair where it fits." | pass | fail | pass |
| "Use dots and pair." in its own paragraph | no answer | no answer | no answer |
| "Call existing functions instead of repeating their code." | no answer | no answer | no answer |

The last two never reached the model, because the source graph's 16 sessions were
open by then, and were not tried again.

The generic arm is therefore the first ending
([after.patch](../../tests/home_reuse/arms/after.patch)) and the automatic arm
([auto.patch](../../tests/home_reuse/arms/auto.patch)) ends the request with up
to two names in source order. It takes the listed function the request
mentions first as the one to write. Each other function scores two for the same
result type and one for each word of four letters or more in its name, signature
or the first sentence of its comment that the request has, a repeated word each time. The
two best above zero are named, and of equals the first in the source. `main` is skipped, a
plural counts as its singular, and nothing is added when the request names no listed function. This rule was
fixed on the development requests, before any held-out request was run. Both
development namespaces have just two other functions, so they could not show whether it
picks well.

## Result

M5 Max, 128 GB, macOS 27.2, 16 KiB host pages, offscreen Home in one VM, at
1e93f4a6d. The model is the pinned v8b GGUF. Each request ran once per arm.

| Held-out request | Unchanged | Generic | Automatic | Experimenter's hint |
|---|---|---|---|---|
| `line` | pass | pass | pass | pass |
| in other words | pass | pass | pass | pass |
| `line`, renamed | pass, 2 asks | pass | pass, 2 asks | pass |
| in other words | pass, 2 asks | fail, 2 asks | fail, 2 asks | fail, 2 asks |
| `selection` | pass | pass | pass | pass |
| in other words | pass | fail | fail, wrong helper | pass |
| `selection`, renamed | pass | pass | pass | pass |
| in other words | pass | pass | fail, wrong helper | pass |
| `length` | fail, wrong helper | fail, wrong helper | fail, wrong helper | fail, wrong helper |
| in other words | fail | fail | fail | fail |
| `fade`, both | pass, pass | pass, pass | pass, pass | pass, pass |
| `words`, nothing fits | pass, 2 asks | pass, 2 asks | pass, 2 asks | pass, 2 asks |
| in other words | pass | pass | pass | pass |
| `holds`, nothing fits | pass | pass | pass | pass |
| in other words | pass | pass | fail, changed `selection` | pass |
| **Passed of 16** | **14** | **12** | **10** | **13** |
| Passed on the first ask | 11 | 11 | 8 | 12 |
| Asks | 19 | 18 | 19 | 18 |
| Prompt tokens | 18,348 | 17,636 | 18,471 | 17,393 |
| Answer tokens | 1,232 | 1,173 | 1,324 | 1,125 |
| Median seconds, request to reply | 12.7 | 7.2 | 11.0 | 6.9 |
| Development requests passed of 5 | 1 | not run as an arm | 5 | 5 |
| Passed of all 21 | 15 | | 15 | 18 |

The automatic arm ran its 21 requests in one boot. The others ran the held-out
16 in a boot of their own. Other Garden instances ran on the Mac, so the
seconds do not compare the arms.

**Decision.** Each arm fails a request that unchanged Home passes, so the rule
rejects all of them. The rule also asked for two more held-out tasks than unchanged
Home, which failed only `length`. No arm could have met that, so
the rejection rests on the harm alone. A test of the benefit needs held-out
tasks that unchanged Home fails for want of reuse.

**Success.** For `selection`, renamed, in other words, unchanged Home found
both helpers under their new names, without being told of them:

```
fn selection v View, press Point, release Point -> Rect = hull (lift v press) (lift v release)
```

**Failure.** Automatic naming ended that request with "Use project and hull where
they fit." `project` is the inverse of `lift`, with the same type, and the model
followed the hint:

```
fn selection v View, press Point, release Point -> Rect = {
  let a = project v press
  let b = project v release
  hull a b
}
```

"Where they fit" did not protect against a wrong name that looks right.

**The selector could not tell a helper from its lookalike.** The right and the wrong
one had equal scores in every task but `fade`. In `line`, `length` and `selection` in other
words, the first in the source was named, the right one in the first two and the wrong one in
the third. In `selection` as first worded both were named and the needed `span` was
not. The inverse was thus named in all four `selection` requests, and the model followed it in two.

**Every arm also wrote functions it was not asked for.** In all `selection` requests each arm,
unchanged Home too, filled in the stub of `holds`. That task does not guard it, so those rows
count as passes. For `holds` in other words, where nothing fits, the selector named `inwindow` and
`onpage`, and only then did the model fill in the stub of `selection` too, which that request guards.

**A compile error, not a choice of helper, separates the experimenter's hint from
unchanged Home.** For `line`, renamed, in other words, all three changed arms ended
their second ask pushing a whole array where G wants an element, and committed nothing.

**`length` fails alike in every arm.** As first worded, all of them padded the hours with
`blank`, the helper that does not fit. In other words, they put the hours in two digits and
dropped them at zero.

**Limits.** Eight tasks, two of them renamed copies, one model and greedy
generation: a difference of one or two requests is weak evidence. They also
do not show that Home reuses functions in general, since it called none in Sketch and
the wrong one in `length`. Sketch is one
task in two distinct prompts. What sets it apart from the held-out tasks was not isolated. Its
`pair` has no comment and its notes spell the walk out, which may invite the
model to write it again. When one definition is selected instead of a namespace,
Home shows no helper at all, and that path was not run.

## Reproduce

After `gmake`, with the GGUF that [llm_plan.md](../llm_plan.md) pins:

```sh
python3 -B tests/home-reuse.py prepare model.gguf
python3 -B tests/home-reuse.py control
python3 -B tests/home-reuse.py run home
python3 -B tests/home-reuse.py run named --named
python3 -B tests/home-reuse.py run after --patch tests/home_reuse/arms/after.patch
python3 -B tests/home-reuse.py run auto --patch tests/home_reuse/arms/auto.patch
python3 -B tests/home-reuse.py table home after auto named
```

`control` and `run` take `--cases` with a regular expression, so that the controls can
run in parts side by side. The arms above ran before
`called` read the compiler's references and before every guarded function was compared.
Their kept stores were checked again with both, which changed one row, `holds` in other
words in the automatic arm.

The store is a disposable one under `/private/tmp`, named in `_build/reuse/root`.
