# 2026-12-08, text fields: what a typed character costs, and what fields cost a frame that shows none

The last part of step 5 of [the UI system](../ui_plan.md): a text field
is a node the compositor holds, draws and edits
([the protocol](../m4.md), "Fields"). Before is Garden `406a49f1`,
[the menus](ui-menus.md). After is `2fde36d5`. The same compiler built
both. A review's fixes followed, `8ff5728b` to `f88361b9`: the engine's
tables ("A typed character, and a draw", "The pointer in a long row")
and the sizes are of those, and the other series were not taken again.
A second review's followed those ("A program's edit, and what one
present may cost"), and a third's, `dc05783f` to `5b3f7d84`, which
that section's second table and "A text that took the square of its
length" are of.

## The machines

As [the baselines'](ui-baseline.md#the-machines): the M5 Max without a
window, the memory Display at 1280 × 800; and the web host in headless
Chromium 149 at two pixels to a CSS pixel.

The Mac's series were taken at night, each boot begun while the
one-minute load was under 6. Other sessions held it between 2.3 and
3.9. A frame's times were in the slower of the two modes
[the scrollbars' entry](ui-scrollbars.md) met, as
[the menus'](ui-menus.md) were. So the figures below tell before from
after and do not compare with entries taken in the faster one.

## A typed character, and a draw

`./run.sh incognito=1 _build/tests/fieldbench.g.bin`: the scene's
engine (`std.scene.field`) with no display, a field of many rows 224
units wide in Inter at 13.75 units. Its text is put in whole, then a
character is typed at its end and in its middle, and a draw's rows are
asked for: the eight that show, shaped. Microseconds, the median of
six boots, then the least and the most.

| The text | Rows | Put in whole | Typed at the end | Typed in the middle | A draw's 8 rows, 245 glyphs |
|---|---:|---:|---:|---:|---:|
| 4 KiB, paragraphs of 600 bytes | 131 | 1,744 (1,672–1,881) | 156 (153–171) | 195 (188–203) | 77 (73–80) |
| 16 KiB, paragraphs of 600 bytes | 526 | 5,215 (5,166–5,538) | 49 (48–52) | 198 (189–212) | 73 (71–78) |
| 64 KiB, paragraphs of 600 bytes | 2,099 | 21,026 (20,556–22,754) | 9 (9–9) | 205 (200–215) | 74 (72–78) |
| 4 KiB, one paragraph | 130 | 1,481 (1,406–1,569) | 1,285 (1,247–1,346) | 1,282 (1,269–1,306) | 74 (71–75) |
| 16 KiB, one paragraph | 517 | 5,946 (5,789–6,229) | 5,199 (5,052–5,340) | 5,189 (4,973–5,217) | 74 (71–79) |
| 64 KiB, one paragraph | 2,067 | 24,283 (23,237–25,457) | 20,573 (20,146–20,999) | 20,781 (20,401–20,970) | 76 (72–86) |

A typed character lays out its paragraph again and no other, so its
cost is the paragraph's length and not the text's: 0.2 ms in a
paragraph of 600 bytes whatever is around it, and 0.32 µs a byte of
the paragraph, 21 ms in one of 64 KiB, which is more than a frame.
The end of a text in short paragraphs is a short last paragraph: 9 µs
where it holds a few bytes. A draw shapes the rows that show and
nothing else, 73 to 77 µs for eight rows whatever the text's size;
nothing of a row is kept from one draw to the next. Putting a text in
whole is 0.32 to 0.43 µs a byte.

This is the number for where a field ends and a canvas begins
([the plan's](../ui_plan.md) open question 1). A composer, a note and
a page of prose are paragraphs of hundreds of bytes, where 64 KiB
costs a keystroke what 600 bytes do. A minified file or a log pasted
as one line of tens of kilobytes is past a frame a key. What would
move that: laying out from the row the edit is in and stopping where
the rows come out as they were, which makes a keystroke the cost of a
row or two.

## The pointer in a long row

The same program, then: a field of one line holds one row of 1, 4, 16
and 64 KiB, of words of five letters and of one word, and is given a
press in its middle, a move of the pointer with the button held, a
second press there, which selects a word, and Alt-Left. Before is
`4f04ec05`, the fields as the review met them, three boots; after is
`8ff5728b`, six; turn and turn about, the load between 2.6 and 3.6.
Microseconds, the median, then the least and the most.

| One row of words | A press | A move, button held | A second press | A word back |
|---|---:|---:|---:|---:|
| 1 KiB, before | 1,825 (1,794–1,913) | 1,835 (1,819–1,878) | 1,819 (1,807–1,857) | 791 (772–860) |
| 1 KiB, after | 960 (929–990) | 944 (914–960) | 968 (941–984) | 638 (621–659) |
| 4 KiB, before | 17,408 (16,849–17,436) | 17,390 (16,611–17,740) | 17,498 (16,840–18,162) | 2,957 (2,936–2,998) |
| 4 KiB, after | 3,813 (3,718–4,064) | 3,782 (3,673–3,899) | 3,842 (3,763–4,005) | 2,516 (2,484–2,618) |
| 16 KiB, before | 230,250 (225,576–234,182) | 231,510 (231,049–235,694) | 238,023 (230,030–241,200) | 11,039 (10,890–11,250) |
| 16 KiB, after | 15,175 (14,982–15,835) | 14,963 (14,744–15,593) | 15,225 (14,941–15,586) | 10,148 (10,035–10,356) |
| 64 KiB, before | 3,539,238 (3,526,063–3,806,423) | 3,577,609 (3,543,897–3,684,268) | 3,561,975 (3,559,655–3,730,584) | 45,427 (44,700–45,454) |
| 64 KiB, after | 58,750 (57,587–62,673) | 60,170 (57,666–60,841) | 60,516 (57,905–64,785) | 40,302 (38,807–41,516) |

| One row of one word | A press | A move, button held | A second press | A word back |
|---|---:|---:|---:|---:|
| 1 KiB, before | 1,743 (1,707–1,772) | 1,747 (1,715–1,768) | 9,349 (9,172–9,630) | 8,370 (8,367–8,722) |
| 1 KiB, after | 866 (845–885) | 863 (844–885) | 874 (857–900) | 575 (564–596) |
| 4 KiB, before | 16,734 (16,634–17,279) | 16,750 (16,660–17,351) | 140,067 (137,542–140,607) | 126,071 (126,046–127,279) |
| 4 KiB, after | 3,408 (3,321–3,551) | 3,415 (3,310–3,526) | 3,464 (3,381–3,601) | 2,289 (2,232–2,372) |
| 16 KiB, before | 228,634 (226,138–229,962) | 231,394 (228,980–246,877) | 2,211,712 (2,202,143–2,218,802) | 1,997,195 (1,994,577–2,009,968) |
| 16 KiB, after | 13,817 (13,447–14,104) | 13,914 (13,573–14,304) | 13,973 (13,754–14,347) | 9,362 (8,846–9,724) |
| 64 KiB, before | 3,520,859 (3,495,048–3,534,474) | 3,544,788 (3,498,359–3,553,547) | 35,393,146 (34,922,439–35,486,790) | 31,623,518 (31,553,128–31,890,504) |
| 64 KiB, after | 55,058 (52,276–56,335) | 54,103 (52,838–55,444) | 54,457 (53,283–56,116) | 36,320 (35,700–37,948) |

Before, the byte under the pointer was found by walking the row's
glyphs for each glyph, and a word's edge by walking from the
paragraph's start for each grapheme: a press went by the square of
its row's length, 3.5 s in a row of 64 KiB, and a second press in one
word of that length 35 s, with the compositor answering nothing
meanwhile. After, each is one walk, and what is left is the shaping:
a press shapes its row three times, for the byte under it and for the
two places its reveal asks of, 0.9 µs a byte of the row, and a word's
move twice, 0.6 µs a byte. A row of 16 KiB is a frame's time a press,
and one of 64 KiB four frames'. A row of a field of many rows is as
wide as its field, some 30 bytes here, and none of this is met there.

What would move it: keeping the row's shaped run from the press to
the reveal, which a row cache would do
([the plan](../ui_plan.md), 3.10, left out).

One kind of row was still the square of its length after that, and
the fourth review found it: a shaping cluster that holds many
graphemes, as a ligature across characters that do not show does. A
hyphen, soft hyphens and a greater-than sign are one arrow and one
cluster, and the byte under the pointer was found by counting the
cluster's stops again for each of its graphemes
(`std.text.hitbyte`). A press on such a line, the engine alone, one
boot each at `cae2e003` and at `1bd6c2a6`, a scratch program in the
pull request:

| The line | Before | After |
|---|---:|---:|
| 8,192 bytes | 705 ms | 1.3 ms |
| 16,384 | 2,687 ms | 2.6 ms |
| 32,768 | 10,657 ms | 5.4 ms |
| 65,534 | 43,141 ms | 11.2 ms |

A cluster's stops are counted once now. The byte found is the same
for 1,224,984 hits of 20,040 pseudo-random texts, against the edges
taken one at a time (a scratch program, in the pull request), and
`tests.text` holds a press at 16 KiB to six times one at 4.

The rows above are of words. The fifth review timed 34 things a
person does to a field at 64 KiB of fifteen texts and found none that
goes by more than its row's length, and one text that costs six times
what words do: the right parenthesis, 1.76 µs a byte to shape, where
a chained lookup tries its rules at every glyph. The same four on one
row of `)`, three boots, the load 4.1 to 4.3, where the row of 64 KiB
of words was 61 to 66 ms a press. Milliseconds, the least and the
most:

| One row of `)` | A press | A move, button held | A second press | A word back |
|---|---:|---:|---:|---:|
| 1 KiB | 5.6–5.8 | 5.6–5.8 | 5.6–5.8 | 3.7–3.9 |
| 4 KiB | 22.5–22.6 | 22.7–22.8 | 22.7–22.8 | 15.0–15.1 |
| 16 KiB | 91–93 | 90–92 | 90–92 | 61 |
| 64 KiB | 354–379 | 363–372 | 361–376 | 243–249 |

A press on a line of 64 KiB of brackets is a third of a second, and a
key in it a quarter (the reviewer's programs: 234 to 248 ms a move, a
deletion or a typed character, 470 to 499 ms for Home and End, which
move and reveal). It is the same shaping, three times a press.

`tests.fieldclient` keeps a line of 4,096 bytes in a field on the
display for 300 frames while a box beside it changes colour: the
compositor's composites averaged 6 ms, where a draw shapes the row
whole.

## A program's edit, and what one present may cost

A program's EDIT of one byte to another near the end of a field's
65,000 bytes, and its INSERT of a byte there, made on the engine alone
with no scene and no display: a line of one row, and a field of many
rows whose text is one paragraph. Before is `36b31ef4`; after is the
second review's fix, which shows an edit once where it was shown once
for each of its two pieces. Three boots each, turn and turn about, the
load between 3.2 and 3.4. Milliseconds, the mean of 20 in a boot, the
least and the most of the three boots.

| | Before | After |
|---|---:|---:|
| One line: an EDIT | 70.4–70.9 | 35.1–35.9 |
| One line: an INSERT | 34.9–35.5 | 34.6–35.5 |
| Many rows, one paragraph: an EDIT | 36.5–37.1 | 37.0–37.3 |

An edit shapes the text it is in: a line's whole row twice, to keep
its caret in view, and a paragraph once for each of an EDIT's two
pieces. A put of a field's node that gives it another width lays all
of its text out again: 34 ms for the line and 18 ms for either field
of many rows. An EDIT's record is 48 bytes and a put's 208, and a
client's ring holds 21,800 of the first or 5,000 of the second, so
before the fix one present could keep the compositor from every other
program and from the person for 25 minutes.

After it the compositor counts the bytes of text it shapes for a
present's FIELD puts and records, the bytes it steps over a grapheme
at a time, which is how it counts a secret's dots and how it brings
an end of the selection to a grapheme's edge after an edit, and for
each record a 256th of its field's text besides, for the bytes an
edit moves. Past 1,048,576 (`SCENE_FIELD_WORK`) the present's next
FIELD put or record is refused. That is what laying out
and showing all eight of a client's fields at their longest shapes, so
the cost of the worst present a ring can bring is that of the largest
one a program may mean.

`./run.sh incognito=1 _build/tests/fieldflood.g.bin`, the engine as
it is after the fifth review: one present's puts or records through
`host.applied`, with no display, until the first is refused. Three
boots, the load 4.1 to 4.3; the counts and the bytes are the same in
each, the milliseconds the least and the most of the three.

| One present of | Taken | Bytes worked over | ms |
|---|---:|---:|---:|
| EDITs of a byte in a line of 65,000 bytes of words | 9 | 1,172,007 | 337–344 |
| Puts of that line at another width each | 9 | 1,169,802 | 332–342 |
| The same EDITs where the line is `}]` again and again | 9 | 1,172,367 | 2,100–2,132 |
| The same where it is `->`, each a ligature | 9 | 1,172,367 | 624–643 |
| The same where it is a letter under 32,499 combining marks | 9 | 1,172,349 | 328–345 |
| The same where it is a secret | 9 | 1,172,007 | 9.6–10.4 |
| A secret line's text all selected (FOCUS) | 9 | 1,172,079 | 9.0–9.4 |
| EDITs of a byte in one paragraph of 65,000 bytes of words | 17 | 1,109,114 | 334–340 |
| The same where the paragraph is `}]` | 17 | 1,109,454 | 1,988–1,999 |
| EDITs at the start of 60,000 bytes in lines of 16 | 3,987 | 1,048,581 | 230–247 |
| EDITs of a text's last byte, its selection starting after 60,000 bytes of `é` a line before | 4,316 | 1,048,788 | 2.9–3.0 |
| The same where the line before is one letter under 59,998 bytes of marks | 5 | 1,201,155 | 27.6–29.5 |
| Puts at another width of 60,000 empty lines, a ring's 5,000 | 5,000 | 0 | 97–101 |
| INSERTs of a byte into a field at its limit, a ring's 21,800 | 21,800 | 0 | 1.0–1.1 |

A byte costs 0.29 to 0.31 µs to shape where the text is words and
1.8 µs where it is the two brackets, which a search of every text
that repeats one or two ASCII characters found the costliest (a
scratch program, in the pull request): a chained lookup has many
rules for a bracket. So the bound is a third of a second of words and
two seconds of the worst text. A secret's dots are counted as another
field's shaping and cost a thirtieth of it. The lines of 16 shape 29
bytes an edit and move 60,000: 58 µs each, which the 256th counts as
234 bytes of shaping. Without that term the ring's 21,800 would all
be taken, 1.2 s. An INSERT into a field at its limit does nothing,
as a key typed there does.

The two rows of a selection far from the edit are what the fourth and
the fifth review found. Each change an edit makes brings both ends of
the selection to a grapheme's edge, and an end beside a byte that is
not ASCII is brought there by a walk to it, wherever the change was.
The walk was from the paragraph's start and nothing counted it: at
`cae2e003` the present after `é` was 4,463 EDITs taken and 12.2 s to
the first refusal, 235 bytes counted for each and 120,000 stepped
over, and through a compositor a client's frame came 13.7 s after its
present (the reviewer's programs). The fourth review's fix counted the
steps as shaping is counted, a byte for a byte: 9 EDITs and 26 to 28
ms. That made what a present is refused at depend on where the
person's caret is, which no program knows: lines appended after a
paragraph of 20,000 bytes of Cyrillic were refused at the 28th with
the caret at that paragraph's end and at the 3,400th where the
paragraph was ASCII, and an EDIT in a line of 65,536 bytes of `é` at
the sixth with the caret in its middle and the ninth with it at the
end (the fifth reviewer's programs); the kit ends a program that is
refused. The walk is now from the nearest edge before the end that is
one whatever is before it (`std.text.prevstop`), a code point or two
back in text of letters, and the present after `é` is 4,316 EDITs of
little but the 256th's count, 3 ms. It is as far as a grapheme is
long, or a run of regional indicators, which pair from the run's
start: after one letter under 59,998 bytes of marks each change steps
back over the grapheme and forward again, the fifth EDIT passes the
bound, and a byte stepped over costs 24 ns. `tests.text` holds the
edge found from near a byte to the one a walk from the text's start
finds, for each byte of 18,250 texts.

A text with nothing to shape is laid out with nothing counted: empty
lines, of which a ring's 5,000 puts are a tenth of a second.

The put or record that passes the bound is done whole. The most one
does is an EDIT moved around eight runs put into its range since the
revision it names (`amend`): ten changes, each of which lays out a
paragraph, and all of the text again where it has a field's 4,096
rows, and brings both ends of the selection to a grapheme's edge. One
such EDIT, of nine bytes that 8,000 were put in after each of eight
times, by itself, in a field narrow enough that the paragraph has
the 4,096 rows:

| The runs | Bytes worked over | ms |
|---|---:|---:|
| `a` again and again | 1,280,324 | 331–341 |
| `}]` again and again | 1,280,324 | 1,752–1,813 |
| `é` again and again, the caret in the middle of them | 1,280,404 | 205–208 |

The entry had the brackets at 640,287 bytes and 0.9 s, in a field
wide enough that the paragraph had 4,001 rows and was laid out once
a change: the fourth review measured it at its worst. So one present
has the compositor shape 2,359,296 bytes and a record's 256th at the
most, the bound and twenty of a field's longest text, and step over
forty more of it where a grapheme is as long as the text, two for
each end of the selection at each of the ten changes, at a twelfth to
a seventy-fifth of what shaping one costs. The worst two measured
come to four seconds together: a line of brackets, and then such an
EDIT. The fifth review ran them as one present: 3.0 s in one field,
15 records and 2,217,626 bytes to the first refusal, and 3.6 s across
two, 11 records and 2,327,886 bytes (its programs, in the pull
request).

Not bounded by this:

- What a refused or dropped record costs. A record the scene refuses
  is a message to its client, and one it drops is a line on the log,
  as for a record of any kind. A ring of 21,839 FIELD records for a
  node that is no field, sent by a client beside the compositor (a
  scratch program, in the pull request), kept its frame 0.82 and
  0.83 s in two boots, 38 µs a refusal; the 200 dropped EDITs at the
  end of `tests.fieldflood` are 52 to 63 µs each, and a ring's 21,800
  INSERTs of a byte that is no text into a short field, each dropped
  with its line and none of it counted, were 1.28 s (the fifth
  reviewer's program). The records after a present's bound are
  refused one by one at that price.
- What fields cost a frame that shows them. A line is shaped whole at
  each draw, about 20 ms for one of 64 KiB of words and six times that
  for brackets, and a client may have eight in view.

Two seconds, and four with the record that passes, is long for a
display, and a client may present again at once. The bound scales
with the longest text and the count of fields, which the plan's first
open question is about. A line is shaped twice to keep its caret in
view (`reveal`): once would halve what a line's edit and put cost,
and the bound.

## A text that took the square of its length

The third review found that one letter under 32,767 combining marks,
a field's 65,535 bytes, took 16 s to put into a line, which shapes it
twice, and half of that at every draw of the field: each mark walked
back over the marks before it to the letter (`std.text.position`). A search for more of the kind found two: a
ligature moved every glyph after it (`std.text.substitute`), and a
cluster's marks were put in canonical order by insertion
(`std.text.latin`). Each is the time of its length now: a lookup walks
its glyphs once for all its marks, the glyphs that joined a ligature
are taken out once a lookup, and a run of more than 32 marks is left
in the order written, which is what HarfBuzz does with one.

`std.text.shape` of 65,535 bytes or the most whole units under that,
at `92d8c35f` and at `5b3f7d84`, a scratch program in the pull
request. Two boots each, turn and turn about, the load 3.2 to 3.4.
Milliseconds, the two boots:

| The text | Before | After |
|---|---:|---:|
| Words | 20.1, 21.2 | 19.9, 21.2 |
| A letter under acutes | 7,716, 7,765 | 17.6, 19.1 |
| A letter under acutes and dots below in turn | 1,902, 1,934 | 13.7, 14.0 |
| `->` again and again | 1,511, 1,563 | 36.6, 38.2 |
| `<-` again and again | 1,528, 1,532 | 41.6, 42.2 |
| `-` again and again, no ligature | 72.1, 73.1 | 72.7, 79.5 |

Each doubling of the length was four times the time before and is
twice now, for 38 texts of the kinds that could be otherwise: marks,
ligatures, joiners, variation selectors, regional indicators, a
virama's conjuncts. The glyphs are the same: 30,060 pseudo-random
texts of an alphabet of all of these, 813,478 glyphs, fold to one
number before and after, where five planted faults change it or
fail; and `tests/text_shape.py` holds Garden's glyphs to HarfBuzz
15.2.0's for its 38 cases and four more, among them 32 marks in
turn, ordered, and 33, left as written, where the order before
differed from HarfBuzz's. One case differs still, and the fourth
review found it: HarfBuzz counts in a run the marks a precomposed
letter before it is made of, so 32 marks after an `é` are left as
written there and ordered here. `tests.text` shapes the marks, the
arrows and the two marks in turn at a quarter of their length and
whole, each timed three times in turn with the other, and holds the
whole to six times the quarter, where a square is sixteen: 12, 32 and
12 ms whole, 3.6 to 4.1 times the quarter in five boots. The fourth
review's half against the whole, held to three, caught the mark
order's square by little, 3.05 to 3.53 (the fifth reviewer's runs):
that square alone was 65 to 76 ms of the two marks in turn, whose
1.9 s was the walk back. With the order as it was the quarter is a
tenth of the whole.

A field's other costs are as they were (`tests.fieldbench`, one
boot): a character typed in a paragraph of 600 bytes 0.2 ms, in one
of 64 KiB 20.3 to 20.6 ms, and a press in a row of 64 KiB 58 to 62 ms.

## What a program is told

`tests.fieldclient`, a client beside the compositor under scripted
keys: 20 characters typed into two fields were 6 messages to the
program, each where a field's text began or its rows grew.
`tests/ui-gallery.py` reads the gallery's cell's exits from `sv`
around two typed characters: none. Before, each key was a message, a
description of the window and a frame's records.

## `tests/scenebench` on the Mac

Four compositors beside `tests/scenebench`'s five scenes, six rounds,
turn and turn about: before and after, each as it is and with the
clock read before the memory Display's read back
([the baselines'](ui-baseline.md) "draw alone"). No scene of these has
a field. Microseconds: the median of the six boots' mean composite
times, then the least and the most.

| Scene | Draw alone, before | Draw alone, after | With the read back, before | After |
|---|---:|---:|---:|---:|
| An empty frame | 14 (12–16) | 16 (14–18) | 3,320 (2,841–3,413) | 3,296 (3,142–3,421) |
| 100 rects | 292 (266–317) | 286 (242–309) | 3,976 (3,414–4,439) | 4,320 (3,716–4,396) |
| 1,000 rects | 597 (492–626) | 560 (502–614) | 4,345 (4,110–4,469) | 4,277 (3,959–4,404) |
| A full-tile image | 226 (182–237) | 228 (217–240) | 4,007 (3,437–4,191) | 3,825 (3,245–4,140) |
| 50 lines of 48 glyphs | 579 (521–661) | 614 (574–640) | 4,662 (4,190–4,800) | 4,660 (4,314–4,827) |

Not told apart: each pair's ranges overlap. What the change adds to a
frame with no field: the walk asks of each node whether it is a field,
a turn of the compositor asks whether a field owes its program a
message and whether the keys' field changed, and a node with a look
is asked for three states where it was asked for two. A put of a node
read 116 and 139 ns before in the two series and 103 and 90 after.

## A description of 2,000 elements

`tests.uidemo`, as in [the library's entry](ui-library.md): six boots
each beside the same compositor, turn and turn about, medians, then
the least and the most of the whole.

| µs | Build | Layout | Reconcile | Whole |
|---|---:|---:|---:|---:|
| All new, before | 3,575 | 42 | 725 | 4,318 (4,229–4,569) |
| All new, after | 3,522 | 47 | 760 | 4,326 (4,290–4,379) |
| The same, mean of 10, before | 301 | 39 | 359 | 700 (693–710) |
| The same, mean of 10, after | 303 | 39 | 379 | 720 (703–741) |
| One changed, mean of 10, before | 409 | 55 | 526 | 989 (869–1,042) |
| One changed, mean of 10, after | 393 | 52 | 507 | 955 (816–1,039) |

A description that changes nothing is 20 µs more, 3%, all of it in
the reconcile. A `Box` and a description's node each have one more
word, the fill a field's box has while its field has the keys;
whether that is all of the 20 µs was not taken apart. The other two
are not told apart.

## Home's first frame

Home booted as the display's owner, the time from the launch to
`home: on screen`, six boots each, turn and turn about:

| ms | Median | Range |
|---|---:|---:|
| Before | 697 | 648–742 |
| After | 699 | 687–724 |

The same.

## `tests/hello`

22.5 µs a synchronous round trip and 26 ns a batched op, one boot
under the night's load, and 23.3 µs and 29 ns in another, where
[the README's rows](README.md) have 22 to 25 µs and 26 to 29 ns. The
change does not touch `sv` or the cell runtime.

## The C, and the memory

| Bytes | Before | After |
|---|---:|---:|
| Home's types, declarations and functions in C | 11,674,104 | 12,198,245 |
| Its functions, of the 13,631,488 the compiler allows (lang/emit.h) | 10,809,128 | 11,299,799 |
| Home's binary | 975,348 | 1,022,812 |
| The gallery's types, declarations and functions in C | 1,745,115 | 1,858,458 |
| The gallery's binary | 347,916 | 373,636 |
| The compositor's types, declarations and functions in C | 8,936,186 | 9,505,428 |
| The compositor's binary | 773,916 | 886,252 |
| The compositor's zeroed data | 75,850,000 | 84,777,760 |
| Home's zeroed data | 84,074,352 | 92,409,968 |

Home's functions are 490,671 bytes more, with 2.33 million left. The
engine, its drawing and its telling are new in the display's owner,
and the kit's own editing, which they replace, was smaller: it edited
one line. A function that is given a block or that sends is compiled
into each place that calls it, so the store's draw calls the colour
glyphs' painter in one place and the glyph runs' in one: a second
call of the first was 1.3 MB of Home's functions and of the second
0.4 MB.

The zeroed data is 8.9 MB more in each, memory a cell has when it
touches it: 3.67 MB the texts of seven clients' eight fields at
65,536 bytes, 1.84 MB their rows, 1.05 MB the placements of the
paragraph being laid out, 0.92 MB a third look for each of the
scenes' nodes, 0.46 MB a text being told to each client, and the
rest the undo steps, the kit's records for a field and a text read.
A scene with no field touches none of the first three.

## The tab

`tests.scenefield`, `tests.uifields`, `tests.scenestates`,
`tests.uilibrary` and `tests.latinline` print the Mac's lines in
headless Chromium 149, and `tests/rects` its refusals. The gallery's
Fields page there takes typed characters into its line and shows the
box's fill for the keys, and Home its composer's. The change adds no
command of the GPU: a field's glyphs, its caret and its selection are
the glyph runs' and the boxes' pipelines.

## Not measured

- **A keystroke end to end on the Mac**, from the input record to the
  frame on glass: the engine's part is above, and the frame's is a
  draw of the scene.
- **A quiet Mac in the faster mode** (above), and a window on the
  Mac, as for the entries before this one.
- A field's draw with colour glyphs in its rows, and a field wider
  than 224 units: rows of more glyphs shape longer.
- The tab's times: the checks there say that it works.
