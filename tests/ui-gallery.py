#!/usr/bin/env python3
"""Hash sys.ui_gallery's frames at every display scale and its pages at rest, in two boots.

From the repository root after gmake full:
    python3 tests/ui-gallery.py [--out DIR] [--whole-layout GALLERY_BIN]

Each boot is a disposable offscreen instance with the standalone
compositor and the gallery as its client. First the Motion page: a click
on its name opens it, a click on Move sends its boxes across by their
curves, and a second brings them back. The frame the Display rests at is
hashed each time, and the third must be the first: a motion ends at its
record's bits. Then the library's pages, each hashed at rest: Sizes;
Presence, where the drawer comes in and goes out again, after which the
frame must be the one before it came, and a chip leaves; List, as it
first comes, scrolled a hundred rows down, and back, which must be the
frame it first came as, the pointer on its first row in view each time,
since a frame has the cursor in it; between them the wheel shows the
list's scrollbar, the scene's own, the pointer on its thumb widens it
over a rail, a drag of the thumb by 200 units has the thumb where the
pointer is and the list scrolled, and with the list wheeled back to its
top and the pointer gone from it the bar has gone too, a pull past
the top holds the list stretched until release and returns it, and a wheel
sideways on the row under the list shows that row's bar along its
lower edge; and Memo, after two clicks on Rebuild window, where each
block must still say it ran once, and after Change version, where that
block says it ran twice; and States,
where the pointer goes onto the button, onto the row and back, each
showing its hover color as the scene's tree has it while the page's
count of descriptions stands and its cell does not once leave for Bedrock
(as it does for the press and the click after), nor when the pointer
goes on to a page's name, a press with no look of its own, the row is
pressed, which turns it black
and its label white, and the button is clicked; and Menus, whose eight
shadows the tree has as boxes with a blur: a click opens a menu, a
surface under its button's left end, Escape ends it, a second click
shows the frame the first did, a click on its last row opens a menu
of that row beside it, a click there chooses and closes both, a click
on another page's name with a menu open ends the menu and the page
stays, a menu wider than the room to its button's right ends four
units inside the display's edge, and a click on the other button ends
it and opens nothing; and Scopes, whose three faded boxes the tree has
as groups with an opacity of a half and whose four clips as groups with
their radii: a click on Fade fades the card to a fifth by its curve,
and a click on Show brings it back, after which the frame must be the
one before it faded; and Fields, whose texts the tree has as glyph runs
and whose two counts of bytes as numbers: a click on the line gives it
the keys, which it keeps when the pointer goes on to the page's name,
and five letters typed are its text, a click on Capitals has
the program write them in capitals, Command with A and with C put them
on the page's own clipboard, which it shows, End and a click on Paste
put them in again after the caret, three letters typed into the secret
field count as three bytes and are no text of the tree, and a click on
"Give it the keys" gives them to the field of many lines, where two
letters and Enter send a note and leave the field empty. Filling it with
64 KiB shows the same rows from its first populated frame to rest. Then Canvas,
whose chart the tree has as one canvas and none of its marks or labels:
the page says the chart was drawn once, a click on New data draws it
again, and a click on Move moves the canvas 120 units by a curve and
one on Move back returns it, the page saying both times that the chart
was drawn twice and the frame after being the one before it moved; and
Effects, where what waits shimmers: the display shows a frame at every
tick, each other than the one before it, while the gallery's cell waits
and takes no turn and its page's count of descriptions stands. A
wavelength passes in 90 ticks, so the frames are 90 and no more, and
the same 90 in the second boot: a tick's frame is the same on two runs.
The tree says the shimmer of the page's disc, its three bars and its
rows of text and of nothing else. A click on Answer ends the shimmer,
the tree says it of nothing, and the display rests. The Images page
shows an image the gallery drew with its own GPU device, on a stream
the compositor vouched for, in three boxes, and after Next the
next one in its place: the tree has the three boxes of an image at
their sizes, and the display the pixels of the image the page says.
The Backdrop page's eight boxes the tree has as boxes of a backdrop,
each with its blur: a row of the display's pixels under the pane
blurred the least has the white and the black of the stripes it is
over, under each pane blurred by more its lightest and darkest pixels
are nearer, and under the one blurred the most they are one grey
nearly, where a row of the stripes above it is their four colors; a
click on Fade fades the bar of glass to three tenths by its curve, as a
group with that opacity, and a click on Show brings it back, after
which the frame must be the one before it faded. The bar shows the red
dot of the list's first row, which is under it; a turn of the wheel
over the list brings the second row there, and the bar, where it was,
shows that row's blue dot. The Live page's canvas shows a texture the
gallery draws with its own GPU device, which reaches the compositor on
the GPU with nothing read back: the display has the picture the page
says, after Next the next one, and after Smaller that one from a
texture of half the pixels each way, its squares twice as wide.
Then the first page again, and the display's scale is
stepped down from 1 to a half, then up a half at a time to four, with
the compositor's own keys, Command with - and =: eight scales, each
once. The last frame the display showed at each is the one that counts:
its SHA-256 as Bedrock prints it. The frames of the two boots must hash the
same, one for one, and no two scales the same. With --out the first
boot's frames are copied there as PNGs, a pixel of the display a pixel.

A while with no frame is not rest: a host that holds the instance up
that long looks the same in the middle of a motion, or before the
gallery has answered a click. So the instance is asked (rest): the
pointer is sent to where it is. At rest the compositor keeps showing
the last frame and the gallery waits for a message without taking a turn.
"""
import argparse
import hashlib
import re
import shutil
import subprocess
import sys
import time
import uuid
from pathlib import Path

from desktop.recovery import program_output
from edr import png

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "_build"
GARDEN = BUILD / "garden"
META, MINUS, EQUAL, ESCAPE = 125, 12, 13, 1
NAMED = 0x110000
A, C, END, ENTER = 30, 46, 107, 28
# The key of each letter the Fields page is typed.
LETTERS = {"a": 30, "b": 48, "c": 46, "e": 18, "h": 35, "i": 23, "l": 38, "o": 24}
# From the scale a boot starts at, 1: down to a half, then up to four.
# The frame at each scale so reached counts, the boot's first at 1 not.
STEPS = [MINUS] + [EQUAL] * 7
SCALES = ["0.5", "1.0", "1.5", "2.0", "2.5", "3.0", "3.5", "4.0"]
FRAME = re.compile(r"bedrock: frame (\d+): (\d+)x(\d+) sha256 ([0-9a-f]+)")
SCALE = re.compile(r"compositor: the scale is ([0-9.]+): the display is (\d+)x(\d+)")
GALLERY = re.compile(r"^cell \d+: [^,\n]*ui_gallery[^,\n]*, (\w+), (\d+) exits", re.M)
# The inspector's tree begins with the frame the display shows, by the number Bedrock prints it with, and the header says
# which buttons were held when it was composited.
ONSCREEN = re.compile(r"frame (\d+): ")
HELD = re.compile(r"frame \d+: [^\n]*; buttons [1-9]")
# The least the Display shows no frame for before it is asked whether it rests, and after its answer, in seconds.
QUIET = 0.25
# Where each instance's pointer was last sent: the event that sent it there.
POINTER = {}


def garden(*args, check=True):
    if args[0] == "input":
        POINTER.update({args[2]: event for event in args[3:] if event.startswith("move ")})
    done = subprocess.run([GARDEN, *args], cwd=ROOT, stdin=subprocess.DEVNULL, capture_output=True, text=True)
    if check and done.returncode != 0:
        sys.exit(f"ui-gallery: garden {' '.join(args)}: {done.stdout}{done.stderr}")
    return done


def console(name):
    path = BUILD / f"{name}.console"
    return path.read_bytes().decode("utf-8", "replace").replace("\r", "") if path.exists() else ""


def settle(name, want, seconds=20.0):
    """Wait until the console has `want` and no new frame for half a second."""
    deadline = time.monotonic() + seconds
    last, since = -1, time.monotonic()
    while time.monotonic() < deadline:
        text = console(name)
        frames = len(FRAME.findall(text))
        if frames != last:
            last, since = frames, time.monotonic()
        elif want in text and frames > 0 and time.monotonic() - since > 0.5:
            return text
        time.sleep(0.05)
    sys.exit(f"ui-gallery: the display did not come to rest with {want!r} on the console:\n{console(name)[-2000:]}")


def quiet(name, before, deadline, refused=""):
    """Wait until the Display has shown a frame past `before` and then none for QUIET: the console then.

    Nor for twice as long as a frame was waited for here, if that is longer: a display that is slow to draw is as
    slow to rest, and the frame it has begun is not to be taken for none. At the deadline the test ends, and says
    `refused`: why the display was not taken to rest at the question before the one this wait is for.
    """
    last, since, slowest = -1, time.monotonic(), 0.0
    while time.monotonic() < deadline:
        text = console(name)
        frames = len(FRAME.findall(text))
        now = time.monotonic()
        if frames != last:
            if last >= 0:
                slowest = max(slowest, now - since)
            last, since = frames, now
        elif frames > before and now - since > max(QUIET, 2 * slowest):
            return text
        time.sleep(0.05)
    sys.exit(f"ui-gallery: the display did not draw and come to rest{refused}:\n{console(name)[-2000:]}")


def gallery(name):
    """The gallery's cell as Bedrock has it: its state, and how often it has left for Bedrock, at least once a turn it takes."""
    found = GALLERY.search(garden("cells", "-n", name).stdout)
    return found.groups() if found else None


def rest(name, before, seconds=20.0):
    """Wait until the Display has shown a frame past `before` and rests: the console then, its last frame the one it rests at.

    No frame for a while is where to ask, not the answer: an instance its host holds up that long shows none
    either, in the middle of a motion or before the gallery has answered a click. The pointer is sent to where it
    is, with no change to the cursor and no press of its pages watching the pointer. The display rests when it
    still shows the last frame, the compositor has drawn no more frames and the gallery's cell waits for a
    message and has taken no turn since before the question. A motion under way draws another frame. A click not
    answered has the cell runnable, or brings it a turn. A frame Bedrock is still writing out is not on the display, and
    the gallery has not heard of it. Then the display is waited for and asked again, until the deadline, where the
    test says which of these it was at the question before.
    """
    deadline = time.monotonic() + seconds
    text = quiet(name, before, deadline)
    refused = ""
    while True:
        shown = FRAME.findall(text)
        was = gallery(name)
        garden("input", "-n", name, POINTER[name])
        text = quiet(name, before, deadline, refused)
        again = FRAME.findall(text)
        if len(again) != len(shown):
            refused = f": at the question before, the frames it drew were {len(again) - len(shown)}, the last {again[-1][3]} after {shown[-1][3]}"
            continue
        onscreen = ONSCREEN.match(garden("tree", "-n", name).stdout)[1]
        if onscreen != again[-1][0]:
            refused = f": at the question before, it drew frame {again[-1][0]} and showed frame {onscreen}"
            continue
        now = gallery(name)
        if was is not None and was[0] == "waiting" and now == was:
            return text
        refused = f": at the question before, the gallery's cell (its state, its exits) was {was} before it and {now} after, not waiting with no turn taken"


def point(name, label, click):
    """Move the pointer to the text `label`, where the inspector's tree says it is, and click it or not."""
    tree = garden("tree", "-n", name).stdout
    at = re.search(r"glyph-run at (-?[\d.]+),(-?[\d.]+) [^\n]*\"" + re.escape(label) + "\"$", tree, re.M)
    if at is None:
        sys.exit(f"ui-gallery: FAILED: no text {label!r} in the tree:\n{tree[-1500:]}")
    garden("input", "-n", name, f"move {round(float(at[1])) + 4} {round(float(at[2])) + 6}", *(["down left", "up left"] if click else []))


def wheel(name, label, dy, nth=0):
    """Move the pointer onto the first text `label` that is whole in view, or the nth after it, and turn the wheel by dy pixels, or not for 0."""
    tree = garden("tree", "-n", name).stdout
    at = re.findall(r"glyph-run at \S+ \S+ visible (\d+),(\d+) \d+x1[0-9] [^\n]*\"" + re.escape(label) + "\"$", tree, re.M)
    if len(at) <= nth:
        sys.exit(f"ui-gallery: FAILED: no text {label!r} in view in the tree, or not {nth + 1} of it:\n{tree[-1500:]}")
    garden("input", "-n", name, f"move {int(at[nth][0]) + 4} {int(at[nth][1]) + 6}", *([f"wheel 0 {dy}"] if dy else []))


# The three block run counts and the rebuild button click count on the Memo page.
COUNTS = {"memo reused": ["1", "1", "1", "2"], "memo changed": ["2", "1", "1", "2"]}


BAR = re.compile(r"scrollbar at (-?[\d.]+),(-?[\d.]+) (\d+)x(\d+)")
BARX = re.compile(r"scrollbar-x at ")
SCROLL = re.compile(r" scroll 0,(-?[\d.]+) \[scroll\]")


def bars(name):
    """The scrollbar's rows in the tree, each its place and size: the band that takes the pointer, the rail when the bar is wide, and last the thumb."""
    return [tuple(float(v) for v in m.groups()) for m in BAR.finditer(garden("tree", "-n", name).stdout)]


def scrolled(name):
    """How far the page's list is scrolled, in units: 0 at its top."""
    found = SCROLL.search(garden("tree", "-n", name).stdout)
    return -float(found[1]) if found else 0.0


def lit(name):
    """The tree's nodes that say they are of the shimmer, in its order: each one's kind and, for a run that says a text, the text."""
    return re.findall(r"^\s*cell/\d+/node/\d+ (\S+) at [^\n]* color [0-9a-f]{16} effect shimmer\b[^\n\"]*(?:\"([^\n]*)\")?", garden("tree", "-n", name).stdout, re.M)


# What the Effects page describes in its shimmer's block: a line and a paragraph, whose rows the tree says one after another.
WAITS = ("The agent: reading what you wrote A text that waits shimmers as one, however long. Each of its rows shows the same wave, "
         "a band at the same place in every row, and the rows are not told apart.")


def counts(name):
    """The texts of the tree that are whole numbers, in its order."""
    tree = garden("tree", "-n", name).stdout
    return re.findall(r"glyph-run at [^\n]*\"(\d+)\"$", tree, re.M)


# The library's pages after Motion: what is done, and the name the frame it rests at is hashed under, None for none.
PAGES = [
    ("click", "Device pixels", "device pixels"), ("click", "Back to curves", None),
    ("click", "Sizes", "sizes"), ("click", "Line breaks", "line breaks"),
    ("click", "Presence", None), ("point", "Open", "drawer in"), ("click", "Open", "drawer out"), ("click", "Close", "drawer back"),
    ("click", "Remove the first", "chips"),
    ("click", "List", None), ("wheel", 0, "list"), ("wheel", -2400, "list far"), ("thumb", None, "list bar"), ("drag", 200, "list dragged"),
    ("wheel", 2400000, None), ("point", "List", None), ("wheel", 0, "list back"), ("sideways", -300, "list sideways"), ("point", "List", None),
    ("click", "Memo", None), ("click", "Rebuild window", None), ("click", "Rebuild window", "memo reused"), ("click", "Change version", "memo changed"),
    ("click", "States", None), ("point", "Press", "states button"), ("point", "A row", "states row"), ("point", "Press", "states back"), ("point", "Boxes", "states tab"),
    ("down", "A row", "states pressed"), ("up", "A row", None), ("click", "Press", "states clicked"),
    ("click", "Menus", "menus"), ("click", "Open a menu", "menu"), ("key", ESCAPE, "menu escaped"), ("click", "Open a menu", "menu again"),
    ("click", "More", "menu more"), ("click", "Fifth", "menu chosen"), ("click", "Open a menu", None), ("click", "Boxes", "menu left"),
    ("click", "At the edge", "menu edge"), ("click", "Open a menu", "menu other"),
    ("click", "Scopes", None), ("point", "Fade", "scopes"), ("click", "Fade", "scopes faded"), ("click", "Show", "scopes shown"),
    ("click", "Fields", "fields"), ("into", "Type here", None),
    ("input", ("mark 2 2 0 c2b4",), "marked acute"),
    ("input", ("mark 0 1 0 65",), "marked e"),
    ("input", ("mark 2 2 0 c3a9",), "marked accent"),
    ("input", ("decide 2 2 0 c3a9",), "decided accent"), ("chord", (META, 44), "decided undo"),
    ("input", ("mark 1 1 0 65",), None), ("key", ESCAPE, "marked escape"),
    ("input", ("decide 0 0 0 f09f91a9e2808df09f9a80",), "decided emoji"),
    ("input", ("decide 0 0 1 65",), "replaced emoji"), ("chord", (META, 44), "restored emoji"),
    ("chord", (META, 44), None),
    # The layout makes physical Control a Caps Lock; the guest still inserts the accent.
    ("input", (f"key 29 down {NAMED + 58}", "key 16 down 233 c3a9", "key 16 up 233", f"key 29 up {NAMED + 58}"), "fields accent"),
    # Both Caps Lock and physical A act as left Meta. Releasing just one leaves Cmd-Z.
    ("input", (f"key 58 down {NAMED + META}", f"key 30 down {NAMED + META}", f"key 58 up {NAMED + META}",
               "key 21 down 122", "key 21 up 122", f"key 30 up {NAMED + META}"), "fields undo"),
    ("input", ("key 42 down", "key 54 down", "key 42 up", f"key {META} down", "key 21 down 122", "key 21 up 122",
               f"key {META} up", "key 54 up"), "fields redo"),
    ("input", (f"key {META} down", "key 21 down 122", "key 21 up 122", f"key {META} up"), None),
    ("type", "hello", "fields typed"), ("click", "Capitals", "fields capitals"),
    ("chord", (META, A), None), ("chord", (META, C), "fields copied"), ("key", END, None), ("click", "Paste", "fields pasted"),
    ("into", "At most 32 bytes", None),
    ("input", ("mark 2 2 0 c3a9", "decide 2 2 0 c3a9", "key 30 down", "key 30 up",
               "key 48 down", "key 48 up", "key 46 down", "key 46 up"), "fields secret"),
    ("click", "Give it the keys", None), ("type", "hi", None), ("key", ENTER, "fields sent"), ("click", "Fill 64 KiB", "large field"),
    ("click", "Canvas", "canvas"), ("click", "New data", None), ("point", "Move", "canvas new"), ("click", "Move", "canvas moved"),
    ("click", "Move back", "canvas back"),
    ("shimmer", "Effects", "effects shimmer"), ("click", "Answer", "effects answered"),
    ("click", "Images", "images"), ("click", "Next", "images next"),
    ("click", "Backdrop", None), ("point", "Fade", "backdrop"), ("click", "Fade", "backdrop faded"), ("click", "Show", "backdrop shown"),
    ("roll", -24, "backdrop scrolled"),
    ("click", "Blending", "blend base"), ("click", "Light & contrast", "blend light"),
    ("click", "Difference & color", "blend color"), ("click", "Opacity 100%", "blend half"),
    ("click", "Swap layers", "blend swapped"),
    ("click", "Live", "live"), ("click", "Next", "live next"), ("click", "Smaller", "live small"),
    ("click", "Text", "text"),
]

# At each frame of the Fields page: which of the texts it is given the tree has, in its order, and its two counts of bytes.
FIELDS = {
    "fields": ([], ["0", "0"]),
    "fields accent": (["é"], ["2", "0"]),
    "fields redo": (["é"], ["2", "0"]),
    "fields undo": ([], ["0", "0"]),
    "fields typed": (["hello"], ["5", "0"]),
    "fields capitals": (["HELLO"], ["5", "0"]),
    "fields copied": (["HELLO", "HELLO"], ["5", "0"]),
    "fields pasted": (["HELLOHELLO", "HELLO"], ["10", "0"]),
    "fields secret": (["HELLOHELLO", "HELLO"], ["10", "3"]),
    "fields sent": (["HELLOHELLO", "HELLO", "hi"], ["10", "3"]),
    "large field": (["HELLOHELLO", "HELLO", "hi"], ["10", "3"]),
}
COMPOSED = {
    "marked acute": (["´"], ["0", "0"]),
    "marked e": (["e"], ["0", "0"]),
    "marked accent": (["é"], ["0", "0"]),
    "decided accent": (["é"], ["2", "0"]),
    "decided undo": ([], ["0", "0"]),
    "marked escape": ([], ["0", "0"]),
    "decided emoji": ([], ["11", "0"]),
    "replaced emoji": (["e"], ["1", "0"]),
    "restored emoji": ([], ["11", "0"]),
}
GIVEN = re.compile(r"glyph-run at [^\n]*\"(hello|HELLO|HELLOHELLO|abc|hi|é|e|´)\"$", re.M)
HINT = '"Write a note. Enter sends it."'


def fields(name, said):
    """Check the labels, byte counts and first row of the note at each Fields frame."""
    tree = garden("tree", "-n", name).stdout
    texts, numbers = GIVEN.findall(tree), counts(name)
    row = '"The garden path turns at the gate and runs"' if said == "large field" else HINT
    expected = FIELDS.get(said) or COMPOSED[said]
    if [texts, numbers] != list(expected) or row not in tree:
        sys.exit(f"ui-gallery: FAILED: at {said} expected {expected} and {row}, got {texts} and {numbers}:\n{tree[-2500:]}")

# At each frame of the Scopes page: the opacities of the tree's groups that have one, in its order.
OPACITIES = {"scopes": ["0.5", "0.5", "0.5"], "scopes faded": ["0.5", "0.5", "0.5", "0.2"], "scopes shown": ["0.5", "0.5", "0.5"]}
# The radii of the clips: the gallery card, then the page's clip, scroll and nested boxes.
CLIPS = ["6", "16", "16", "32", "12"]
GROUP = re.compile(r"^\s*cell/\d+/node/\d+ group at [^\n]*$", re.M)


def large_field_frames(name, frames, hover, pressed):
    # The capacity label and the rows are part of the same kit present.
    # The label lets us recognize that present even if its rows are stale.
    tree = garden("tree", "-n", name).stdout
    label = re.search(r' glyph-run at [^\n]*? visible (\d+),(\d+) (\d+)x(\d+) [^\n]*"64 KiB limit reached"$', tree, re.M)
    if label is None:
        sys.exit("ui-gallery: FAILED: filled field did not show its capacity label")
    x, y, width, height = map(int, label.groups())

    def label_pixels(number):
        pixel = png(BUILD / "frames" / f"{number}.png")
        return [pixel(i, j) for j in range(y, y + height) for i in range(x, x + width)]

    final, _, _, settled = frames[-1]
    marker = label_pixels(final)
    seen = False
    for number, _, _, digest in frames:
        if label_pixels(number) == marker:
            seen = True
        if (seen and digest != settled) or (not seen and digest not in (hover, pressed)):
            sys.exit(f"ui-gallery: FAILED: field frame {number} hashed {digest}, expected {settled} from the first present showing capacity")


def scopes(name, said):
    """What the tree must say at the frame `said` of the Scopes page."""
    tree = garden("tree", "-n", name).stdout
    groups = GROUP.findall(tree)
    opacities = [m[1] for g in groups for m in [re.search(r" opacity ([\d.]+)", g)] if m]
    clips = [m[1] for g in groups for m in [re.search(r" radius ([\d.]+)", g)] if m]
    if opacities != OPACITIES[said] or clips != CLIPS:
        sys.exit(f"ui-gallery: FAILED: at {said} the tree's groups have the opacities {opacities} and the radii {clips}, not {OPACITIES[said]} and {CLIPS}:\n{tree[-2500:]}")

# At each frame of the Canvas page: how many times the page says its chart was drawn, and how far right of its first place the canvas is.
DRAWN = {"canvas": ("1", 0), "canvas new": ("2", 0), "canvas moved": ("2", 120), "canvas back": ("2", 0)}
CANVAS = re.compile(r"^\s*cell/\d+/node/\d+ canvas at (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+) ", re.M)
# The frames the display shows at least from a click that moves the Canvas page's canvas to its rest: the move is by a
# curve of 300 ms (src/sys/ui_gallery.g), 18 ticks of the display's 60 a second, and showed 16 and 17 frames where a
# put with no curve showed 4, the click's and the question's. Twice those 4: a host that is held up shows fewer of a
# move's frames, since a motion's length is a time, and a question the display refuses adds one to a put's.
MOVING = 8
# Texts the chart draws: its display list's, so none of the tree's.
MARKS = re.compile(r"glyph-run at [^\n]*\"(50|100|A value|The mean of four)\"$", re.M)


# The Images page: which image each of its frames shows, and a box of the tree that shows an image.
IMAGED = {"images": "1", "images next": "2"}
IMAGE = re.compile(r" box at (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+) visible [^\n]*? image\b")


def images(name, said):
    """What the tree and the display must say at the frame `said` of the Images page."""
    tree = garden("tree", "-n", name).stdout
    found = [tuple(float(v) for v in m.groups()) for m in IMAGE.finditer(tree)]
    made = IMAGED[said]
    if [f[2:] for f in found] != [(256, 160), (128, 80), (320, 80)] or counts(name) != [made]:
        sys.exit(f"ui-gallery: FAILED: at {said} the tree's boxes of an image are {found} and its numbers {counts(name)}, not one image at 256x160, 128x80 and 320x80 and {[made]}")
    # The gallery asked the compositor for a GPU stream of its own and drew the image with it (std.ui.image.gpu): the
    # page says which, and with no stream, or pixels that did not come back, it says the program filled them.
    if '"drawn by the gallery\'s GPU device"' not in tree:
        sys.exit(f"ui-gallery: FAILED: at {said} the page does not say that the gallery's GPU device drew the image:\n{tree}")
    # The image's squares of 16 pixels are darker in turn, the other ones in the next image (src/sys/ui_gallery.g,
    # repaint). The first box shows it a pixel a unit: two pixels across the edge between its last two squares, 150 down,
    # are a dark one and a light one in the first image, and a light one and a dark one in the second.
    lines = garden("pixels", "-n", name, str(round(found[0][0]) + 239), str(round(found[0][1]) + 150), "2", "1").stdout.splitlines()
    colors = dict(part.split("=") for part in lines[-1].split())
    light = [sum(int(colors[c][i:i + 2], 16) for i in (0, 2, 4)) for c in lines[3][6:]]
    if len(light) != 2 or (light[0] < light[1] - 60) != (made == "1") or (light[1] < light[0] - 60) != (made == "2"):
        sys.exit(f"ui-gallery: FAILED: at {said} the pixels across the last two squares of the image are {lines[3][6:]!r} of {lines[-1]!r}: not image {made}'s")


# The Live page: which picture each of its frames shows, and how many of the display's pixels a square of it is wide.
LIVED = {"live": ("1", 16), "live next": ("2", 16), "live small": ("2", 32)}


def lives(name, said):
    """What the tree and the display must say at the frame `said` of the Live page."""
    tree = garden("tree", "-n", name).stdout
    found = [tuple(float(v) for v in m.groups()) for m in CANVAS.finditer(tree)]
    made, square = LIVED[said]
    if [f[2:] for f in found] != [(256, 160)] or counts(name) != [made]:
        sys.exit(f"ui-gallery: FAILED: at {said} the tree's canvases are {found} and its numbers {counts(name)}, not one canvas of 256x160 and {[made]}:\n{tree[-2500:]}")
    # The canvas shows a texture the gallery draws with its own GPU device and the host passes to the compositor's
    # (std.wgpu.shared): the Images page's picture, whose squares of 16 of its pixels are darker in turn, the other ones
    # in the next picture (src/sys/ui_gallery.g, fill). The texture is 256 by 160 or, after Smaller, 128 by 80, over the
    # same 256 by 160 of the display, where a square is then 32 wide. 150 down, the display's pixels 222 and 226 from
    # the canvas's left are either side of an edge between squares at both sizes; 239 and 240 are either side of one at
    # the first size and inside one square at the second. A square's dark is three quarters of its light.
    pixels = row(name, round(found[0][0]) + 222, round(found[0][1]) + 150, 19)
    light = [sum(pixels[i]) for i in (0, 4, 17, 18)]
    odd = made == "1"
    if square == 16:
        fits = (light[2] < light[3] - 40) == odd and (light[3] < light[2] - 40) != odd and abs(light[0] - light[1]) > 40
    else:
        fits = light[0] < light[1] - 40 and abs(light[2] - light[3]) < 12
    if not fits:
        sys.exit(f"ui-gallery: FAILED: at {said} the canvas's pixels 222, 226, 239 and 240 from its left, 150 down, have the light {light} of {pixels}: not picture {made} in squares {square} wide")


# The Backdrop page: the blur of each of the tree's boxes of a backdrop, in its order, and at each of its frames the
# opacities of the tree's groups that have one: the bar of glass, faded.
BLURS = ["2", "8", "24", "64", "8", "8", "8", "6"]
MISTED = {"backdrop": [], "backdrop faded": ["0.3"], "backdrop shown": [], "backdrop scrolled": []}
GLASS = re.compile(r" box at (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+) visible [^\n]*? backdrop ([\d.]+)")
LIST = re.compile(r" group at (-?[\d.]+),(-?[\d.]+) [^\n]*\[scroll\]")


def row(name, x, y, w):
    """w pixels of the display from x, y: each one's red, green and blue bytes. At most 62, which is as many colors as garden pixels says."""
    lines = garden("pixels", "-n", name, str(x), str(y), str(w), "1").stdout.splitlines()
    colors = dict(part.split("=") for part in lines[-1].split())
    found = [tuple(int(colors[c][i:i + 2], 16) for i in (0, 2, 4)) for c in lines[3][6:]]
    if len(found) != w:
        sys.exit(f"ui-gallery: FAILED: {w} pixels at {x},{y} were read as {lines}")
    return found


def spread(name, x, y, w):
    """The lightest and the darkest of w pixels of the display from x, y, a pixel's light the sum of its three bytes, and how far apart they are."""
    light = [sum(pixel) for pixel in row(name, x, y, w)]
    return min(light), max(light), max(light) - min(light)


def glass(name, said):
    """What the tree and the display must say at the frame `said` of the Backdrop page."""
    tree = garden("tree", "-n", name).stdout
    found = GLASS.findall(tree)
    opacities = [m[1] for g in GROUP.findall(tree) for m in [re.search(r" opacity ([\d.]+)", g)] if m]
    if [f[4] for f in found] != BLURS or opacities != MISTED[said]:
        sys.exit(f"ui-gallery: FAILED: at {said} the tree's boxes of a backdrop have the blurs {[f[4] for f in found]} and its groups the opacities {opacities}, not {BLURS} and {MISTED[said]}:\n{tree[-2500:]}")
    # The first four panes are each over stripes 16 wide, red, white, blue and black (src/sys/ui_gallery.g, stripes),
    # which begin 16 above the pane and 16 left of it. 49 pixels of a pane's middle row from 40 in go from the middle of
    # a black stripe to the middle of a blue one, over a red and a white. Blurred by 2 units they have the stripes' own
    # white and black, 765 apart; by 8, 24 and 64 they are nearer and nearer, 506, 24 and 13 as built; and by 64 they
    # are a light grey, 579 to 592, which no stripe is and nothing drawn in place of the picture would be. The 64
    # pixels above that pane are the stripes: a white and a black.
    under = [spread(name, round(float(f[0])) + 40, round(float(f[1])) + 32, 49) for f in found[:4]]
    apart = [u[2] for u in under]
    above = spread(name, round(float(found[3][0])) + 32, round(float(found[3][1])) - 10, 64)[2]
    if apart[0] < 700 or not 200 <= apart[1] <= 600 or not 12 <= apart[2] <= 80 or apart[3] > 20 or apart[3] >= apart[2] or under[3][0] < 560 or under[3][1] > 720 or above < 700:
        sys.exit(f"ui-gallery: FAILED: at {said} the darkest and the lightest pixels under the four panes, and how far apart, are {under}, and those of the stripes above the last {above} apart: not 765 apart, then 200 to 600, 12 to 80 and at most 20 between 560 and 720, under stripes 765 apart")
    # The bar of glass is over the top of a list, where the list is, and stays there. The list's first row has a red
    # dot 12 across, its middle 14 in and 12 down, and its second row a blue one. The bar says its text over the dot's
    # middle; the pixel 13 in and 6 down is over the dot's edge and above the text, and through the glass, which blurs
    # by 6, it is redder than blue by 38 of 255 over the first row and bluer than red by 41 over the second. A wheel's
    # turn by a row's 24 units has the second row under the bar.
    bx, by = round(float(found[7][0])), round(float(found[7][1]))
    lists = [(round(float(x)), round(float(y))) for x, y in LIST.findall(tree)]
    turned = 24.0 if said == "backdrop scrolled" else 0.0
    if lists != [(bx, by)] or scrolled(name) != turned:
        sys.exit(f"ui-gallery: FAILED: at {said} the bar of glass is at {bx},{by} and the lists that scroll at {lists}, scrolled {scrolled(name)}, not one where the bar is and scrolled {turned}")
    if said != "backdrop faded":
        red, green, blue = row(name, bx + 13, by + 6, 1)[0]
        if (blue - red if turned else red - blue) < 12:
            sys.exit(f"ui-gallery: FAILED: at {said} the bar of glass shows red {red} and blue {blue} of 255 over the dot of the row under it, which is {'blue' if turned else 'red'}")


def canvas(name, said, first):
    """What the tree must say at the frame `said` of the Canvas page, whose canvas was first at x `first`; returns the canvas's x."""
    tree = garden("tree", "-n", name).stdout
    found = [tuple(float(v) for v in m.groups()) for m in CANVAS.finditer(tree)]
    drawn, right = DRAWN[said]
    if len(found) != 1 or found[0][2:] != (560, 220) or counts(name) != [drawn] or MARKS.search(tree) or (first is not None and found[0][0] != first + right):
        sys.exit(f"ui-gallery: FAILED: at {said} the tree's canvases are {found}, the first at x {first}, and its numbers {counts(name)}, not one of 560x220 {right} to the right and {[drawn]}, or it has a text the chart draws:\n{tree[-2500:]}")
    # The chart's key begins with a square 8 wide, 34 right of the canvas and 204 down (src/sys/ui_gallery.g, chart): a row
    # of pixels through it is the page's color and then the square's, which only the canvas's list draws.
    row = garden("pixels", "-n", name, str(round(found[0][0]) + 28), str(round(found[0][1]) + 208), "14", "1").stdout.splitlines()[3][6:]
    if len(set(row[:5])) != 1 or len(set(row[7:13])) != 1 or row[0] == row[7]:
        sys.exit(f"ui-gallery: FAILED: at {said} the canvas does not show the square of its chart's key: the pixels through it are {row!r}")
    return found[0][0]

# How many surfaces the tree has at each frame of the Menus page.
SURFACES = {"menus": 0, "menu": 1, "menu escaped": 0, "menu again": 1, "menu more": 2, "menu chosen": 0, "menu left": 0, "menu edge": 1, "menu other": 0}
SURFACE = re.compile(r"surface at (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+) ")

# The colors of the States page (src/sys/ui_gallery.g): the button's own, hovered and pressed, and the row's.
INK, DARK, BLUE, BUBBLE, RULE, WHITE = "3c00000000000000", "3c00340034003400", "3c003b3334cd2800", "3c00362f362f362f", "3c0039c939c939c9", "3c003c003c003c00"
# At each frame of the States page: the button's box, the row's box and the row's label, as the scene shows them.
LOOKS = {
    "states button": (DARK, BUBBLE, INK), "states row": (INK, RULE, INK), "states back": (DARK, BUBBLE, INK),
    "states pressed": (INK, INK, WHITE), "states clicked": (DARK, BUBBLE, INK),
}


# The ticks in which a wavelength of the kit's shimmer passes: a second and a half (src/std/ui.g, SHIMMER_PERIOD) of the
# offscreen display's 60 a second. A frame of the shimmer is a function of its tick in those.
PHASES = 90


def shimmers(name, out):
    """The Effects page while its shimmer runs: one name for the frames the display shows, the same for the same frames.

    The display must show a frame at every tick it can and each other than the one before it, PHASES of them and no
    other, however long it is watched: it is watched until it has shown them all and twice as many frames. Through
    that the gallery's cell must wait and take no turn, and its page say the count of descriptions it said before.
    The click that opened the page gave the cell turns, so the watch begins again, until the deadline, while the cell
    is not as it was when the watch began.
    """
    deadline = time.monotonic() + 40.0
    said = "the page had not come"
    while time.monotonic() < deadline:
        was, described = gallery(name), counts(name)
        start = len(FRAME.findall(console(name)))
        if was is None or was[0] != "waiting" or not described:
            time.sleep(0.1)
            continue
        until = time.monotonic() + 15.0
        frames = []
        while time.monotonic() < until and (len(frames) < 2 * PHASES or len({d for _, _, _, d in frames}) < PHASES):
            time.sleep(0.2)
            frames = FRAME.findall(console(name))[start:]
        now = gallery(name)
        if now != was or counts(name) != described:
            said = f"the gallery's cell (its state, its exits) was {was} and then {now}, and its page's numbers {described} and then {counts(name)}"
            continue
        digests = [d for _, _, _, d in frames]
        if len(digests) < 2 * PHASES:
            sys.exit(f"ui-gallery: FAILED: with a shimmer on the page the display showed {len(digests)} frames in 15 seconds: it does not tick while the shimmer shows")
        if any(a == b for a, b in zip(digests, digests[1:])):
            sys.exit("ui-gallery: FAILED: two frames in a row of the shimmer are the same: a tick did not move the wave")
        if len(set(digests)) != PHASES:
            sys.exit(f"ui-gallery: FAILED: {len(digests)} frames of the shimmer were {len(set(digests))} different ones, not the {PHASES} of a wavelength's ticks")
        waits = lit(name)
        kinds = [kind for kind, _ in waits]
        rows = " ".join(" ".join(text for kind, text in waits if kind == "glyph-run").split())
        if kinds.count("box") != 4 or len(kinds) != kinds.count("box") + kinds.count("glyph-run") or rows != WAITS:
            sys.exit(f"ui-gallery: FAILED: the tree says the shimmer of {waits}, not of the page's disc, its three bars and the rows of its line and its paragraph alone")
        if out is not None:
            shutil.copy(BUILD / "frames" / f"{frames[-1][0]}.png", out / "gallery-effects-shimmer.png")
        return hashlib.sha256("".join(sorted(set(digests))).encode()).hexdigest()[:len(digests[0])]
    sys.exit(f"ui-gallery: FAILED: the Effects page's shimmer did not run with its program asleep: {said}")


def looks(name):
    """The colors of the box under "Press", of the box under "A row" and of that label, from the tree."""
    tree = garden("tree", "-n", name).stdout
    found = []
    for label in ("Press", "A row"):
        text = re.search(r"glyph-run at \S+ \S+ visible (\d+),(\d+) \S+ color (\w+) \"" + re.escape(label) + "\"$", tree, re.M)
        if text is None:
            sys.exit(f"ui-gallery: FAILED: no text {label!r} in the tree:\n{tree[-1500:]}")
        x, y = int(text[1]), int(text[2])
        boxes = [m for m in re.finditer(r"box at \S+ \S+ visible (\d+),(\d+) (\d+)x(\d+) color (\w+)[^\n]*\[input\]", tree)
                 if int(m[1]) <= x < int(m[1]) + int(m[3]) and int(m[2]) <= y < int(m[2]) + int(m[4]) and int(m[4]) < 100]
        if not boxes:
            sys.exit(f"ui-gallery: FAILED: no box that takes input under {label!r}:\n{tree[-1500:]}")
        found.append(boxes[-1][5])
        if label == "A row":
            found.append(text[3])
    return tuple(found)


def button(tree, label):
    """The box that takes the pointer under the text `label`: its place and size."""
    text = re.search(r"glyph-run at \S+ \S+ visible (\d+),(\d+) [^\n]*\"" + re.escape(label) + "\"$", tree, re.M)
    if text is None:
        sys.exit(f"ui-gallery: FAILED: no text {label!r} in the tree:\n{tree[-1500:]}")
    x, y = int(text[1]), int(text[2])
    boxes = [tuple(float(v) for v in m.groups()) for m in re.finditer(r"box at (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+) [^\n]*\[input\]", tree)]
    boxes = [b for b in boxes if b[0] <= x < b[0] + b[2] and b[1] <= y < b[1] + b[3] and b[3] < 100]
    if not boxes:
        sys.exit(f"ui-gallery: FAILED: no box that takes input under {label!r}:\n{tree[-1500:]}")
    return boxes[-1]


def compact_sidebar(name, text, scale):
    """At the highest zoom, select Live and check that resize reveals it again."""
    garden("input", "-n", name, f"move {round(20 * scale)} {round(40 * scale)}", "wheel 0 -2400")
    text = rest(name, len(FRAME.findall(text)))
    x, y, w, h = button(garden("tree", "-n", name).stdout, "Live")
    garden("input", "-n", name, f"move {round((x + w / 2) * scale)} {round((y + h / 2) * scale)}", "down left", "up left")
    text = rest(name, len(FRAME.findall(text)))
    button(garden("tree", "-n", name).stdout, "Next")
    garden("input", "-n", name, "wheel 0 2400")
    text = rest(name, len(FRAME.findall(text)))
    tree = garden("tree", "-n", name).stdout
    if re.search(r'glyph-run at \S+ \S+ visible [^\n]*"Live"$', tree, re.M):
        sys.exit("ui-gallery: FAILED: Live remained visible after scrolling the compact sidebar to its top")
    garden("input", "-n", name, f"key {META} down", f"key {MINUS} down", f"key {MINUS} up", f"key {META} up")
    rest(name, len(FRAME.findall(text)))
    button(garden("tree", "-n", name).stdout, "Live")


def menus(name, said, width):
    """What the tree must say at the frame `said` of the Menus page, on a display `width` units wide."""
    tree = garden("tree", "-n", name).stdout
    found = [tuple(float(v) for v in m.groups()) for m in SURFACE.finditer(tree)]
    if len(found) != SURFACES[said]:
        sys.exit(f"ui-gallery: FAILED: at {said} the tree has {len(found)} surfaces, not {SURFACES[said]}:\n{tree[-1500:]}")
    if said == "menus" and len(re.findall(r"^\s*cell/\d+/node/\d+ box at [^\n]* blur ", tree, re.M)) != 8:
        sys.exit(f"ui-gallery: FAILED: the Menus page does not have its eight shadows, boxes with a blur:\n{tree[-1500:]}")
    if said == "menu":
        x, y, w, h = button(tree, "Open a menu")
        if found[0][:3] != (x, y + h, 200):
            sys.exit(f"ui-gallery: FAILED: the menu is at {found[0]}, not 200 wide under its button's left end at {x}, {y + h}")
    if said == "menu more":
        x, y, w, h = button(tree, "More")
        if found[1][:3] != (found[0][0] + found[0][2], y - 4, 160):
            sys.exit(f"ui-gallery: FAILED: the row's menu is at {found[1]}, not 160 wide beside its menu {found[0]}, its first row level with the row at {y}")
    if said == "menu edge" and (found[0][2] != 320 or found[0][0] + found[0][2] != width - 4):
        sys.exit(f"ui-gallery: FAILED: the menu wider than the room to its right is at {found[0]}, not ending four units inside a display {width} wide")
    chosen = {"menu escaped": "none", "menu chosen": "Fifth", "menu left": "Fifth", "menu other": "Fifth"}.get(said)
    if chosen is not None and len(re.findall(r'glyph-run at [^\n]*"' + chosen + '"$', tree, re.M)) != 1:
        sys.exit(f"ui-gallery: FAILED: at {said} the page does not say {chosen!r} was chosen, once:\n{tree[-1500:]}")
    if said == "menu left" and '"Open a menu"' not in tree:
        sys.exit(f"ui-gallery: FAILED: a press on another page's name with a menu open left the Menus page:\n{tree[-1500:]}")


def exits(name):
    """How often the gallery's cell has left for Bedrock, which it does at least once a turn it takes."""
    cells = garden("cells", "-n", name).stdout
    found = GALLERY.search(cells)
    if found is None:
        sys.exit(f"ui-gallery: FAILED: the gallery's cell is not among the cells:\n{cells}")
    return int(found[2])


def pixel_frames(name, text, out):
    """The same scroll group at rest and half a unit from rest, at each scale."""
    for label in ("Motion", "Device pixels"):
        point(name, label, True)
        text = rest(name, len(FRAME.findall(text)))
    garden("input", "-n", name, "move 0 0")
    text = rest(name, len(FRAME.findall(text)))
    frames = []
    for step, (scale, offset) in enumerate(((1, 0), (1.5, 0), (2, 0), (2, 0.5), (1.5, 0.5), (1, 0.5))):
        if step == 3:
            # The pointer and wheel speak display pixels. At 2x a single
            # pixel is half a unit. Keep that scroll through both resizes.
            tree = garden("tree", "-n", name).stdout
            row = re.search(r'glyph-run at (-?[\d.]+),(-?[\d.]+) [^\n]*"Scroll this row"$', tree, re.M)
            if row is None:
                sys.exit("ui-gallery: the scroll fixture's row is missing")
            x, y = (round((float(c) + 4) * scale) for c in row.groups())
            garden("input", "-n", name, f"move {x} {y}", "wheel 0 -1", "move 0 0")
        elif step != 0:
            key = EQUAL if step < 3 else MINUS
            garden("input", "-n", name, f"key {META} down", f"key {key} down", f"key {key} up", f"key {META} up")
        if step != 0:
            text = rest(name, len(FRAME.findall(text)))
        shown_scale = float(SCALE.findall(text)[-1][0]) if step else 1
        actual_scroll = scrolled(name)
        if shown_scale != scale or actual_scroll != offset:
            sys.exit(f"ui-gallery: expected scale {scale} and scroll {offset}, got {shown_scale} and {actual_scroll}")
        number, _, _, digest = FRAME.findall(text)[-1]
        label = f"pixels-{scale:g}x-{'rest' if offset == 0 else 'half'}"
        frames.append((label, digest))
        if out is not None:
            shutil.copy(BUILD / "frames" / f"{number}.png", out / f"{label}.png")
    return frames


def selection_frames(name, text, out):
    """Copy one wrapped paragraph through the compositor, keeping its field focused."""
    for label in ("Sizes", "Line breaks"):
        point(name, label, True)
        text = rest(name, len(FRAME.findall(text)))

    tree = garden("tree", "-n", name).stdout
    group = re.search(r"^( *)cell/\d+/node/\d+ group at (-?[\d.]+),(-?[\d.]+) ([\d.]+)x([\d.]+) [^\n]*\[selectable\]$", tree, re.M)
    if group is None:
        sys.exit("ui-gallery: the first paragraph has no selectable group")
    x, y, width, height = (round(float(v)) for v in group.groups()[1:])
    first = f"move {x + 1} {y + 5}"
    last = f"move {x + width - 1} {y + height - 5}"
    if height < 30:
        sys.exit("ui-gallery: the narrow paragraph did not wrap")
    point(name, "Type after selecting", True)
    garden("input", "-n", name, last)
    text = rest(name, len(FRAME.findall(text)))
    garden("input", "-n", name, f"key {A} down", f"key {A} up", f"key {META} down",
           f"key {A} down", f"key {A} up", f"key {META} up")
    text = rest(name, len(FRAME.findall(text)))
    field = re.search(r"box at ([\d.]+),([\d.]+) ([\d.]+)x[\d.]+ [^\n]*\[field-selection\]$", garden("tree", "-n", name).stdout, re.M)
    if field is None:
        sys.exit("ui-gallery: Select All did not produce a field selection box")
    fx, fy, fw = (round(float(v)) for v in field.groups())
    frames = []

    def capture(label):
        number, _, _, digest = FRAME.findall(text)[-1]
        path = BUILD / "frames" / f"{number}.png"
        if out is not None:
            shutil.copy(path, out / f"selection-{label}.png")
        frames.append((label, digest))
        pixel = png(path)
        field_highlight = pixel(fx + 1, fy + 1) != pixel(fx + fw + 4, fy + 1)
        if label != "field" and field_highlight != (label == "before"):
            sys.exit(f"ui-gallery: unexpected field highlight at {label}")
        return [pixel(px, py) for py in range(y, y + height) for px in range(x, x + width)]

    before = capture("before")
    turns = exits(name)
    garden("input", "-n", name, first, "down left", last, "up left",
           f"key 29 down {NAMED + META}", f"key {C} down", f"key {C} up", f"key 29 up {NAMED + META}")
    text = rest(name, len(FRAME.findall(text)))
    selected = capture("selected")
    if selected == before or exits(name) != turns:
        sys.exit("ui-gallery: the selection did not draw or its gallery took a turn")
    garden("load", "-n", name, "_build/tests/selection_clip.g.bin", "clipboard")
    settle(name, "selection_clip: copied both rows with their original bytes")
    garden("input", "-n", name, "key 16 down 233 c3a9", "key 16 up 233")
    text = rest(name, len(FRAME.findall(text)))
    if capture("field") != before or '"é"' not in garden("tree", "-n", name).stdout:
        sys.exit("ui-gallery: typing into the field did not restore the paragraph")

    # Both gestures begin and end inside the first word. Only the last
    # down stays held during the move. Park the cursor at the same pixel
    # as the single-drag reference before comparing the paragraph.
    for count, label in ((2, "word"), (3, "paragraph")):
        point(name, "é", True)
        events = ["down left", "up left"] * (count - 1)
        garden("input", "-n", name, first, *events, "down left", f"move {x + 7} {y + 5}", "up left", last)
        text = rest(name, len(FRAME.findall(text)))
        current = capture(label)
        if label == "paragraph" and current != selected:
            sys.exit("ui-gallery: triple-click drag did not keep the whole wrapped paragraph")
        if label == "word":
            changed = [i % width for i, (a, b) in enumerate(zip(before, current)) if a != b]
            if not changed or max(changed) < 20 or max(changed) > 55:
                sys.exit("ui-gallery: double-click drag did not keep the first word")
    return frames


def font_frames(name, text, out):
    """Read the actual placements and capture the marked and committed Japanese line."""
    frames = []

    def capture(label, required):
        tree = garden("tree", "-n", name, "glyphs").stdout
        if not all(re.search(r"\b" + str(glyph) + "@", tree) for glyph in required):
            sys.exit(f"ui-gallery: {label}: missing font glyphs {required}\n{tree[-3200:]}")
        number, _, _, digest = FRAME.findall(text)[-1]
        frames.append((label, digest))
        if out is not None:
            shutil.copy(BUILD / "frames" / f"{number}.png", out / f"font-{label}.png")
        return tree

    for label in ("Sizes", "Line breaks"):
        point(name, label, True)
        text = rest(name, len(FRAME.findall(text)))
    tree = capture("mixed", (162, 20220, 20758, 37860))
    # The first packet says the row. Read all four packets as presented.
    glyph_rows = [line for line in tree.splitlines() if " glyph-run at " in line]
    first = next(i for i, line in enumerate(glyph_rows) if line.endswith('"Garden 🍃 日本語"'))
    placed = []
    for line in glyph_rows[first:first + 4]:
        origin = re.search(r"glyph-run at (-?[\d.]+),(-?[\d.]+)", line)
        x, y = (round(float(n) * 64) for n in origin.groups())
        for gid, dx, dy in re.findall(r"(\d+)@(-?\d+),(-?\d+)", line):
            placed.append(f"gallery glyph {gid} {x + int(dx)} {y + int(dy)}")
    point(name, "Text", True)
    text = rest(name, len(FRAME.findall(text)))
    tree = capture("showcase", (162,))
    for sample in ("24 italic", "庭に花が咲く。", "정원에", "꽃이", "핍니다", "Middle measure", "Inside the greenhouse, conden-",
                   "Inside the greenhouse, condensation", "Packing the shed"):
        if sample not in tree:
            sys.exit(f"ui-gallery: Text is missing {sample!r}")
    if re.search(r"\b0@-?\d+,", tree):
        sys.exit("ui-gallery: a Text sample contains a missing glyph with the stock fonts installed")

    def panes(tree):
        x, _, width, _ = button(tree, "Text")
        groups = [tuple(map(int, m)) for m in re.findall(
            r" group at (\d+),(\d+) (\d+)x(\d+) [^\n]*\[scroll\]$", tree, re.M)]
        return [group for group in groups if group[0] >= x + width]

    # At the standard 1280×800 display, the three panes fill the width
    # and meet the bottom of the page, each showing at least 20 rows.
    def desktop(tree, count):
        page, *columns = panes(tree)
        px, py, pw, ph = page
        if (len(columns) != count or columns[0][0] != px or columns[-1][0] + columns[-1][2] != px + pw
                or any(y + h != py + ph for _, y, _, h in columns)):
            sys.exit(f"ui-gallery: reading columns do not fill the page: {page}, {columns}")
        origins = [(float(x), float(y)) for x, y in re.findall(
            r"glyph-run at (-?[\d.]+),(-?[\d.]+) [^ ]+ visible ", tree)]
        for x, y, w, h in columns:
            rows = {gy for gx, gy in origins if x <= gx < x + w and y <= gy < y + h}
            if len(rows) < 20:
                sys.exit(f"ui-gallery: only {len(rows)} visible rows in a {w}×{h} pane")
        return columns

    original = desktop(tree, 3)
    previous = [0.0] * 4
    for index, column, label in ((1, "Narrow measure", "narrow"), (2, "Wide measure", "wide")):
        wheel(name, column, -1200)
        text = rest(name, len(FRAME.findall(text)))
        tree = capture(label, ())
        offsets = [float(m[1]) if (m := SCROLL.search(line)) else 0.0
                   for line in tree.splitlines() if line.endswith(" [scroll]")]
        if (len(offsets) != 4 or -offsets[index] < original[index - 1][3] or
                any(offset != previous[i] for i, offset in enumerate(offsets) if i != index)):
            sys.exit(f"ui-gallery: scrolling {column} moved the wrong groups: {offsets}")
        previous = offsets
    point(name, "Reflow", True)
    text = rest(name, len(FRAME.findall(text)))
    if desktop(capture("reflow", ()), 3) == original:
        sys.exit("ui-gallery: Reflow did not change the reading measures")
    point(name, "Reflow", True)
    text = rest(name, len(FRAME.findall(text)))
    if desktop(garden("tree", "-n", name).stdout, 3) != original:
        sys.exit("ui-gallery: Reflow did not restore the original measures")
    garden("input", "-n", name, f"key {META} down", f"key {MINUS} down", f"key {MINUS} up", f"key {META} up")
    text = rest(name, len(FRAME.findall(text)))
    desktop(capture("four-columns", ()), 4)
    garden("input", "-n", name, f"key {META} down", f"key {EQUAL} down", f"key {EQUAL} up", f"key {META} up")
    text = rest(name, len(FRAME.findall(text)))
    point(name, "Fields", True)
    text = rest(name, len(FRAME.findall(text)))
    point(name, "Type here", True)
    point(name, "Fields", False)
    text = rest(name, len(FRAME.findall(text)))
    for command, label in (("mark", "marked"), ("decide", "committed")):
        garden("input", "-n", name, f"{command} 9 9 0 e697a5e69cace8aa9e")
        text = rest(name, len(FRAME.findall(text)))
        capture(label, (20220, 20758, 37860))
    if frames[-2][1] == frames[-1][1]:
        sys.exit("ui-gallery: committing Japanese did not remove its underline")
    log = BUILD / f"{name}.console"
    start = log.stat().st_size
    garden("load", "-n", name, "-w", "20", "_build/tests/emoji.g.bin")
    transcript = program_output(log, start, "/garden/_build/tests/emoji.g.bin")
    if "fallback 2 37860" not in transcript:
        sys.exit("ui-gallery: the font reference program did not complete its mixed line")
    if out is not None:
        (out / "font-shape.log").write_text(transcript + "\n" + "\n".join(placed) + "\n")
    point(name, "Text", True)
    text = rest(name, len(FRAME.findall(text)))
    for step in range(6):
        garden("input", "-n", name, f"key {META} down", f"key {EQUAL} down", f"key {EQUAL} up", f"key {META} up")
        text = rest(name, len(FRAME.findall(text)))
        if step == 1:  # 2×, a short window with two side-by-side panes
            _, narrow, wide = panes(garden("tree", "-n", name).stdout)
            if narrow[1] != wide[1] or min(narrow[3], wide[3]) < 128:
                sys.exit("ui-gallery: reading panes collapsed under the header")
    tree = capture("compact", ())
    if SCALE.findall(text)[-1][0] != "4.0":
        sys.exit("ui-gallery: compact Text check did not reach 4× zoom")
    # At 320 units wide the upright and italic specimens share a left
    # edge, as do the two stacked columns, which retain distinct measures.
    def geometry(kind):
        return [tuple(map(int, match)) for match in re.findall(
            rf" {kind} at (\d+),(\d+) (\d+)x(\d+)", tree)]
    upright, = geometry("canvas")
    italic, = geometry("outline")
    page, narrow, wide = panes(tree)
    def title_x(label):
        return int(re.search(r' glyph-run at (\d+),[^\n]*"' + label + '"$', tree, re.M)[1])
    if (title_x("Narrow measure") <= title_x("Wide measure") or
            italic[0] != upright[0] or italic[1] < upright[1] + upright[3] or
            max(italic[2], upright[2]) > page[2] or narrow[0] != wide[0] or
            narrow[1] + narrow[3] > wide[1]):
        sys.exit("ui-gallery: compact Text specimens or columns do not fit")
    return frames


def boot(out, program, pixels=False, selection=False, font_fs=None):
    name = "uig" + uuid.uuid4().hex[:6]
    options = ["offscreen=1", "incognito=1", "frames=4000", "compositor=0", "gateway=1", "gpu=2"]
    binaries = ["_build/apps/compositor.g.bin", "_build/apps/gateway.g.bin", "_build/apps/gpu.g.bin"]
    if selection:
        options.extend(["service=0", "buildport=0", "clipboard=3"])
        binaries.append("_build/apps/clipboard.g.bin")
    if font_fs:
        options.extend(["service=0", "buildport=0", f"fs={len(binaries)}"])
        binaries.append(font_fs)
    garden("boot", "-n", name, *options, *binaries)
    shown = []
    try:
        garden("load", "-n", name, program, "client")
        text = settle(name, "gallery: on screen")
        if font_fs:
            return font_frames(name, text, out)
        if selection:
            return selection_frames(name, text, out)
        if pixels:
            return pixel_frames(name, text, out)
        # The pointer is on Move for all three frames, so that they differ by the motion alone.
        steps = [("click" if label else "point", label or "Move", said) for said, label in ((None, "Motion"), ("motion", None), ("moved", "Move"), ("back", "Move"))]
        for what, label, said in steps + PAGES + [("click", "Boxes", None)]:
            if said == "large field":
                # Record both button states before release. Every frame showing
                # the populated field must agree with the one at rest.
                point(name, label, False)
                text = rest(name, len(FRAME.findall(text)))
                hover = FRAME.findall(text)[-1][3]
                garden("input", "-n", name, "down left")
                text = rest(name, len(FRAME.findall(text)))
                pressed = FRAME.findall(text)[-1][3]
                garden("input", "-n", name, "up left")
            elif what == "wheel":
                wheel(name, "A row of the list", label)
            elif what == "roll":
                # The third row: the first is under the bar of glass, which takes the pointer where it is.
                wheel(name, "A row under the bar", label, 2)
            elif what == "sideways":
                point(name, "Sideways", False)
                garden("input", "-n", name, f"wheel {label} 0")
            elif what == "thumb":
                x, y, w, h = bars(name)[-1]
                garden("input", "-n", name, f"move {round(x + w / 2)} {round(y + h / 2)}")
            elif what == "drag":
                rail, (x, y, w, h) = bars(name)[-2:]
                was = scrolled(name)
                garden("input", "-n", name, f"move {round(x + w / 2)} {round(y + h / 2)}", "down left")
                # Not asked whether it rests: a move of the pointer that holds the thumb is a drag, to where the pointer
                # is too, and brings the list to where the thumb is, a whole pixel of its rail. The display is waited
                # for until the frame it shows has the button held: one composited after the press.
                deadline = time.monotonic() + 20.0
                text = quiet(name, len(FRAME.findall(text)), deadline)
                while HELD.match(garden("tree", "-n", name).stdout) is None:
                    if time.monotonic() > deadline:
                        sys.exit(f"ui-gallery: FAILED: no frame on the display has the button held after a press on the thumb:\n{console(name)[-2000:]}")
                    time.sleep(0.05)
                    text = console(name)
                if scrolled(name) != was:
                    sys.exit(f"ui-gallery: FAILED: a press on the thumb scrolled the list from {was} to {scrolled(name)}")
                garden("input", "-n", name, f"move {round(x + w / 2)} {round(y + h / 2) + label}")
                text = rest(name, len(FRAME.findall(text)))
                held = bars(name)
                garden("input", "-n", name, "up left")
                # The thumb was `along` its rail, to half a pixel, with the list scrolled `was`, and is `label` further exactly:
                # the list is scrolled as much further as that is of `along`, to the half pixels and the scroll's own rounding.
                along = y - (rail[1] + 1)
                low, high = was * (along + label) / (along + 0.5) - 0.5, was * (along + label) / (along - 0.5) + 0.5
                if len(held) != 3 or held[-1][1] != y + label or not low <= scrolled(name) <= high:
                    sys.exit(f"ui-gallery: FAILED: the thumb dragged {label} units is at {held[-1] if held else None} from {y}, {along} along its rail, and the list scrolled {scrolled(name)} from {was}, not {low:.1f} to {high:.1f}")
            elif what == "input":
                garden("input", "-n", name, *label)
            elif what == "key":
                garden("input", "-n", name, f"key {label} down", f"key {label} up")
            elif what == "type":
                for letter in label:
                    garden("input", "-n", name, f"key {LETTERS[letter]} down", f"key {LETTERS[letter]} up")
            elif what == "chord":
                garden("input", "-n", name, *[f"key {code} down" for code in label], *[f"key {code} up" for code in reversed(label)])
            elif what == "into":
                # A field hears every move of the pointer over it, since a drag in it selects, so its program takes a
                # turn for the move the display is asked with (rest). The pointer goes on to the page's name, which
                # hears none; the field keeps the keys.
                point(name, label, True)
                point(name, "Fields", False)
            elif what in ("down", "up"):
                if what == "down":
                    point(name, label, False)
                garden("input", "-n", name, f"{what} left")
            else:
                point(name, label, what in ("click", "shimmer"))
            if what == "shimmer":
                # Not asked whether it rests: it must not. The frame the next step rests at is counted from here.
                shown.append((said, shimmers(name, out)))
                text = console(name)
                continue
            before = len(FRAME.findall(text))
            text = rest(name, before)
            if said == "large field":
                large_field_frames(name, FRAME.findall(text)[before:], hover, pressed)
            if what == "click" and (said == "canvas moved" or label == "Move back") and len(FRAME.findall(text)) - before < MOVING:
                sys.exit(f"ui-gallery: FAILED: a click on {label} of the Canvas page showed {len(FRAME.findall(text)) - before} frames to its rest, not the {MOVING} or more of a move by its curve")
            if said == "effects answered" and lit(name):
                sys.exit(f"ui-gallery: FAILED: the tree says a shimmer of {lit(name)} on a page whose agent answered")
            if said == "list far" and (len(bars(name)) != 2 or bars(name)[-1][2] != 8):
                sys.exit(f"ui-gallery: FAILED: after the wheel the list's bar is {bars(name)}, not a band and a thumb 8 wide")
            if said == "list bar" and (len(bars(name)) != 3 or bars(name)[-1][2] != 14):
                sys.exit(f"ui-gallery: FAILED: under the pointer the list's bar is {bars(name)}, not a band, a rail and a thumb 14 wide")
            if said == "list sideways" and (len(BARX.findall(garden("tree", "-n", name).stdout)) != 2):
                sys.exit(f"ui-gallery: FAILED: after the wheel sideways the row has no bar along its lower edge:\n{garden('tree', '-n', name).stdout[-1200:]}")
            if said == "list back":
                if bars(name) or scrolled(name) != 0:
                    sys.exit(f"ui-gallery: FAILED: with the pointer gone and back the list still has a bar, {bars(name)}, or is scrolled {scrolled(name)}")
            if said in COUNTS and counts(name) != COUNTS[said]:
                sys.exit(f"ui-gallery: FAILED: at {said} the block run counts and rebuild clicks are {counts(name)}, not {COUNTS[said]}")
            if said in LOOKS and looks(name) != LOOKS[said]:
                sys.exit(f"ui-gallery: FAILED: at {said} the button, the row and its label are {looks(name)}, not {LOOKS[said]}")
            if said == "states button":
                described = counts(name)[1]
                left = exits(name)
            if said in ("states row", "states back") and counts(name)[1] != described:
                sys.exit(f"ui-gallery: FAILED: at {said} the page was described {counts(name)[1]} times, not the {described} before the pointer moved")
            if said in ("states row", "states back", "states tab") and exits(name) != left:
                sys.exit(f"ui-gallery: FAILED: at {said} the gallery's cell had left for Bedrock {exits(name) - left} times since the pointer was on the button: a hover took it a turn")
            if said == "states clicked" and counts(name)[0] != "1":
                sys.exit(f"ui-gallery: FAILED: a click on the button counted {counts(name)[0]}")
            if said in SURFACES:
                menus(name, said, int(FRAME.findall(text)[-1][1]))
            if said in OPACITIES:
                scopes(name, said)
            if said in IMAGED:
                images(name, said)
            if said in MISTED:
                glass(name, said)
            if said in LIVED:
                lives(name, said)
            if said in FIELDS or said in COMPOSED:
                fields(name, said)
            if said in DRAWN:
                chartx = canvas(name, said, None if said == "canvas" else chartx) - DRAWN[said][1]
            if said == "states clicked" and exits(name) == left:
                sys.exit("ui-gallery: FAILED: the gallery's cell did not leave for Bedrock through a press and a click: the count says nothing of a hover")
            if said is not None:
                number, w, h, digest = FRAME.findall(text)[-1]
                shown.append((said, digest))
                if out is not None:
                    shutil.copy(BUILD / "frames" / f"{number}.png", out / f"gallery-{said.replace(' ', '-')}.png")
            if said == "list back":
                garden("input", "-n", name, "wheel 0 120 begin")
                text = rest(name, len(FRAME.findall(text)))
                if scrolled(name) != -6:
                    sys.exit(f"ui-gallery: a pull 120 past the top left the list at {scrolled(name)}, expected -6")
                garden("input", "-n", name, "wheel 0 0 end", "wheel 0 80 momentum")
                text = rest(name, len(FRAME.findall(text)))
                if scrolled(name) != 0:
                    sys.exit(f"ui-gallery: the list settled at {scrolled(name)}, expected 0")
        for key in STEPS:
            garden("input", "-n", name, f"key {META} down", f"key {key} down", f"key {key} up", f"key {META} up")
            before = len(SCALE.findall(text))
            deadline = time.monotonic() + 10
            while len(SCALE.findall(console(name))) == before and time.monotonic() < deadline:
                time.sleep(0.05)
            text = rest(name, len(FRAME.findall(text)))
            scale = SCALE.findall(text)[-1][0]
            number, w, h, digest = FRAME.findall(text)[-1]
            shown.append((scale, digest))
            if out is not None:
                shutil.copy(BUILD / "frames" / f"{number}.png", out / f"gallery-{scale}.png")
        if STEPS:
            compact_sidebar(name, text, float(scale))
    finally:
        garden("halt", "-n", name, check=False)
        for leftover in BUILD.glob(f"{name}.*"):
            if leftover.is_file():
                leftover.unlink()
    return shown


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, help="copy the first boot's frame at each scale here")
    parser.add_argument("--text-pixels", action="store_true", help="hash six frames of the Device pixels page at rest and half a unit of scroll")
    parser.add_argument("--text-selection", action="store_true", help="check wrapping, clipboard bytes, field dismissal and selection pixels in two boots")
    parser.add_argument("--font-ranges", metavar="FS", help="check the three stock faces using the supplied offline-origin filesystem")
    parser.add_argument("--whole-layout", help="use a gallery built with synchronous field layout for the second boot")
    args = parser.parse_args()
    if args.out is not None:
        args.out.mkdir(parents=True, exist_ok=True)
    program = "_build/programs/sys/ui_gallery.g.bin"
    if args.font_ranges:
        first = boot(args.out, program, font_fs=args.font_ranges)
        second = boot(None, program, font_fs=args.font_ranges)
        if first != second:
            sys.exit(f"ui-gallery: font frames differ between boots: {first} vs {second}")
        for label, digest in first:
            print(f"ui-gallery: font {label}: {digest}")
        return
    if args.text_selection:
        first = boot(args.out, program, selection=True)
        second = boot(None, program, selection=True)
        if first != second:
            sys.exit(f"ui-gallery: selection frames differ between boots: {first} vs {second}")
        for label, digest in first:
            print(f"ui-gallery: selection {label}: {digest}")
        return
    if args.text_pixels:
        first = boot(args.out, program, pixels=True)
        second = boot(None, program, pixels=True)
        if first != second:
            sys.exit(f"ui-gallery: pixel-alignment frames differ between boots: {first} vs {second}")
        for label, digest in first:
            print(f"ui-gallery: {label}: {digest}")
        return
    first = boot(args.out, program)
    second = boot(None, args.whole_layout or program)
    same = True
    for (scale, a), (_, b) in zip(first, second):
        mark = "the same" if a == b else f"DIFFERS: {b}"
        same = same and a == b
        print(f"ui-gallery: {scale if scale in SCALES else 'page'} {scale if scale not in SCALES else ''}".rstrip() + f": frame {a}, {mark} in the second boot")
    pages = [said for _, _, said in PAGES if said is not None]
    want = ["motion", "moved", "back"] + pages + SCALES
    if [s for s, _ in first] != want or [s for s, _ in second] != want:
        sys.exit(f"ui-gallery: FAILED: the frames taken were {[s for s, _ in first]} and {[s for s, _ in second]}, not {want}")
    frame = dict(first)
    if frame["motion"] != frame["back"] or frame["motion"] == frame["moved"]:
        sys.exit("ui-gallery: FAILED: the Motion page moved and moved back is not the page before it moved, or moved is the same")
    if frame["drawer in"] != frame["drawer back"] or frame["drawer in"] == frame["drawer out"]:
        sys.exit("ui-gallery: FAILED: the drawer that came and went left the page other than it was, or never showed")
    if frame["list"] != frame["list back"] or frame["list"] == frame["list far"]:
        sys.exit("ui-gallery: FAILED: the list scrolled away and back is not the list it was, or did not scroll")
    if frame["states button"] != frame["states back"] or frame["states button"] == frame["states row"]:
        sys.exit("ui-gallery: FAILED: the pointer back on the button is not the frame it was there, or the row's hover drew nothing")
    if frame["menu"] != frame["menu again"] or frame["menu"] == frame["menu escaped"] or frame["menu again"] == frame["menu more"]:
        sys.exit("ui-gallery: FAILED: a menu opened again is not the frame it first was, or a menu drew nothing")
    if frame["scopes"] != frame["scopes shown"] or frame["scopes"] == frame["scopes faded"]:
        sys.exit("ui-gallery: FAILED: the card faded and shown again is not the page before it faded, or its fade drew nothing")
    if frame["backdrop"] != frame["backdrop shown"] or frame["backdrop"] in (frame["backdrop faded"], frame["backdrop scrolled"]):
        sys.exit("ui-gallery: FAILED: the bar of glass faded and shown again is not the page before it faded, or its fade or the wheel under it drew nothing")
    if frame["marked accent"] == frame["decided accent"] or frame["decided accent"] != frame["fields accent"]:
        sys.exit("ui-gallery: the marked accent must lose its underline when decided and match the typed accent")
    if frame["decided undo"] != frame["fields undo"] or frame["marked escape"] != frame["fields undo"]:
        sys.exit("ui-gallery: undo or Escape did not restore the focused empty field")
    if frame["decided emoji"] != frame["restored emoji"]:
        sys.exit("ui-gallery: undo did not restore the complete emoji after replacement")
    if frame["fields redo"] != frame["fields accent"]:
        sys.exit("ui-gallery: FAILED: logical Cmd-Shift-Z after one Shift was released did not restore the accented text")
    if len({frame[said] for said in FIELDS if said != "fields redo"}) != len(FIELDS) - 1:
        sys.exit("ui-gallery: FAILED: two of the Fields page's frames are the same: something typed, written, copied, pasted or sent drew nothing")
    if frame["canvas new"] != frame["canvas back"] or frame["canvas new"] in (frame["canvas"], frame["canvas moved"]):
        sys.exit("ui-gallery: FAILED: the canvas moved and moved back is not the page before it moved, or new data or the move drew nothing")
    if frame["effects answered"] == frame["canvas back"]:
        sys.exit("ui-gallery: FAILED: the Effects page with its agent's answer is the Canvas page's frame")
    if frame["memo reused"] == frame["memo changed"]:
        sys.exit("ui-gallery: FAILED: a memoized block's new version changed nothing")
    if len({d for _, d in first[len(want) - len(SCALES):]}) != len(SCALES):
        sys.exit("ui-gallery: FAILED: two scales drew the same frame")
    if not same:
        sys.exit("ui-gallery: FAILED: a frame's hash differs between two boots")
    print(f"ui-gallery: the Motion page at rest three times, {len(pages) - 1} frames of the library's pages, the {PHASES} frames of a shimmer and {len(SCALES)} scales, every frame the same in two boots")


if __name__ == "__main__":
    main()
