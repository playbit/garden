# 2026-12-25, reuse of existing functions by Home's G model, passed requests

**Leave Home unchanged.** On 16 held-out requests unchanged Home passed 14,
a generic instruction 12, automatic naming 11 and the experimenter's own hint 13.
Home's model already used the fitting functions unprompted.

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
definition changed. A brush must also match all eight stroke paths, keep an older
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
development prompts, in the person's paragraph unless noted:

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

The generic arm is therefore the first ending
([after.patch](../../tests/home_reuse/arms/after.patch)) and the automatic arm
([auto.patch](../../tests/home_reuse/arms/auto.patch)) ends the request with up
to two names in source order. It takes the listed function the request
mentions first as the one to write. It scores each other function two for the same result type
and one for each word of four letters or more that its name, signature or comment
shares with the request, and names the two best above zero. This rule was
fixed on the development requests, before any held-out request was run.

## Result

M5 Max, 128 GB, macOS 27.2, 16 KiB host pages, offscreen Home in one VM, at
1e93f4a6d. The model is the pinned v8b GGUF. Each request ran once per arm.

| Held-out request | Unchanged | Generic | Automatic | Experimenter's hint |
|---|---|---|---|---|
| `line` | pass | pass | pass | pass |
| in other words | pass | pass | pass | pass |
| `line`, renamed | pass, 2 asks | pass | pass, 2 asks | pass |
| in other words | pass, 2 asks | fail | fail | fail |
| `selection` | pass | pass | pass | pass |
| in other words | pass | fail | fail, wrong helper | pass |
| `selection`, renamed | pass | pass | pass | pass |
| in other words | pass | pass | fail, wrong helper | pass |
| `length`, both | fail, fail | fail, fail | fail, fail | fail, fail |
| `fade`, both | pass, pass | pass, pass | pass, pass | pass, pass |
| `words`, no fit, both | pass, pass | pass, pass | pass, pass | pass, pass |
| `holds`, no fit, both | pass, pass | pass, pass | pass, pass | pass, pass |
| **Passed of 16** | **14** | **12** | **11** | **13** |
| Passed on the first ask | 11 | 11 | 9 | 12 |
| Asks | 19 | 18 | 19 | 18 |
| Prompt tokens | 18,348 | 17,636 | 18,471 | 17,393 |
| Answer tokens | 1,232 | 1,173 | 1,324 | 1,125 |
| Median seconds, request to reply | 12.7 | 7.2 | 11.0 | 6.9 |
| Development requests passed of 5 | 1 | not run as an arm | 5 | 5 |

Other Garden instances ran on the Mac, and arms with the same token counts
differ by that much in time, so the seconds do not compare the arms. No arm
called a helper in `words` or `holds`.

**Decision.** No arm passes more held-out tasks than unchanged Home and each fails a
request it passes, so the rule rejects all of them. Automatic naming does pass all
four Sketch requests, where unchanged Home passes none.

**Success.** For `selection`, renamed, in other words, unchanged Home found
both helpers under their new names, without being told of them:

```
fn selection v View, press Point, release Point -> Rect = hull (lift v press) (lift v release)
```

**Failure.** Automatic naming ended that request with "Use project and hull where
they fit." `project` is the inverse of `lift`, with the same type, and its
comment shares as many words with the request. The model followed the hint:

```
fn selection v View, press Point, release Point -> Rect = {
  let a = project v press
  let b = project v release
  hull a b
}
```

"Where they fit" did not protect against a wrong name that looks right.

**`length` fails in every arm for reasons other than reuse.** All arms wrote the
same code and called `split` and `two`. It pads the hours with a space, or drops them at zero.

**Limits.** Eight tasks, two of them renamed copies, one model and greedy
generation: a difference of one or two requests is weak evidence. Sketch is one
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

The store is a disposable one under `/private/tmp`, named in `_build/reuse/root`.
