# 2026-12-25, reuse of existing functions by Home's G model, passed requests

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
