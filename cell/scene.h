/* cell/scene.h: the protocol between a cell and the compositor cell
 * (docs/m4.md 3, 5.2). The runtime's domain, not sv's: sv carries these
 * messages and rings and never reads them. Node records travel through a
 * ring in a Memory object the client shares with the compositor, the
 * cell-to-sv ring one level up; everything that carries a capability or
 * needs an answer is a message on the Channel between them. Every record
 * and message is self-contained: no pointer into anyone's RAM.
 *
 * The ring: a 64-byte header, then SCENE_RING_SIZE - 64 bytes of records.
 * head and tail are free-running byte counts; the client writes records
 * at head % capacity, executes "dmb ish", then advances head; the
 * compositor reads head, executes "dmb ishld", reads the records up to
 * it at a PRESENT, and keeps the tail, the bytes it has read, which it
 * tells the client in the FRAME that answers the present: the compositor
 * holds the ring READ-only, since an object has one writer
 * (docs/mailbox.md 5; Decision 7 of docs/mailbox.md 13), and the client
 * never writes past the last tail it was told. A record that would cross the end is preceded by a
 * padding record that fills the end, so a record is always contiguous. */
#ifndef CELL_SCENE_H
#define CELL_SCENE_H

#include <stdint.h>

#include "cell/sys.h"

/* ---- The limits, each with its reason ----------------------------------- */

/* The compositor's clients at once, its own number and not sv's count of
 * cells: a client is a tile, a column of the display beside the others
 * (src/std/scene/host.g), and seven of a display 1280 wide are 182 pixels
 * each, which a narrower one is of no use as; and each is a table of
 * SCENE_NODE_MAX nodes in the compositor's RAM, 2 MiB, and three of its
 * capabilities, its Channel's two ends and a ring, which the compositor
 * counts against its table beside the resources. A client past the
 * limit is refused with a line. */
#define SCENE_CLIENTS_MAX  7
#define SCENE_NODE_MAX     4096              /* per client: a screen of text is a few hundred */
#define SCENE_TEXT_MAX     256               /* a line, not a paragraph */
#define SCENE_DEPTH_MAX    32                /* the renderer's stack */
#define SCENE_RING_SIZE    SYS_U64(0x100000) /* 1 MiB: 5,040 box puts after the header */
#define SCENE_RESOURCE_MAX 192 /* the compositor's capabilities to resources at once, */
                               /* one for each client that sent a resource, of its    */
                               /* table of 255 (src/std/scene/host.g, resourcecaps)  */
/* A resource's bytes at most, 64 MiB, a 4096 x 4096 image, and what the
 * resources one client sent may hold in all: less than a third of what its
 * own Memory objects can on a machine of 2 GiB, where a slot's share of
 * memory is least (cell/sys.h, SYS_MEMORY_SIZE_MAX), so a client that
 * sends each object once and few of the largest never meets it. The compositor on the GPU keeps a
 * texture of each resource a client sent, and one object sent under 192 names, a byte changed
 * between, would else be 192 textures of its size (docs/m7.md 7). */
#define SCENE_RESOURCE_SIZE_MAX SYS_U64(0x4000000)
#define SCENE_RING_MAGIC        0x334E4952 /* "RIN3": nodes of 192 bytes, in float units */
/* The largest position or size a node may carry, each way: past it a
 * binary32 no longer tells one unit from the next, and within it no sum
 * of a walk SCENE_DEPTH_MAX deep leaves what a binary64 holds exactly. */
#define SCENE_UNIT_MAX 16777216.0f
/* A client's surfaces at once, the ended ones too: a menu and the menus
 * opened from it, three deep. */
#define SCENE_SURFACES_MAX 4
/* How far inside the display's edges the compositor keeps a surface, in
 * units: a menu at an edge is still seen to end. */
#define SCENE_SURFACE_EDGE 4.0f
/* A client's text fields at once, and the most bytes one holds: the
 * compositor keeps every field's text, 3.5 MiB for seven clients' at
 * these, and a prompt with a pasted log fits one. */
#define SCENE_FIELDS_MAX     8
#define SCENE_FIELD_TEXT_MAX 65536
/* The bytes of field text the FIELD puts and records of one present may
 * have the compositor work over before one more of them is refused
 * ("Fields"): what laying out and showing all of a client's fields at
 * their longest shapes, 2 * SCENE_FIELDS_MAX * SCENE_FIELD_TEXT_MAX, so
 * that no put of them is refused for the others. An edit shapes the
 * text it is in and a put that gives a field another width all of its
 * text, a byte in 0.3 to 1.8 microseconds by what the text is
 * (docs/measurements/ui-fields.md), and a ring holds 21,800 edits or
 * 5,000 puts: unbounded, one present could keep the display from
 * everyone for an hour. */
#define SCENE_FIELD_WORK 1048576

/* ---- The home ---------------------------------------------------------------
 * The flag of init's CLIENT message to the compositor (cell/sys.h,
 * SYS_BOOT_CLIENT) that names the home, home= (apps/init.c, start_home):
 * nothing a client sends makes it the home. While the home is there it
 * has the whole display and no other client has a tile. */
#define SCENE_CLIENT_HOME 1

/* ---- Nodes ---------------------------------------------------------------- */

#define SCENE_NODE_GROUP 1 /* moves, scrolls and optionally clips its children */
/* BOX: a rectangle of w x h with four corner radii. Its fill is its paint
 * and its border a band of border units inside its edge, in
 * border_color, over the fill. A radius is cut to half the shorter side.
 * A box of a COLOR paint with a blur is that shape seen through a Gaussian
 * whose standard deviation is blur units, a shadow: each pixel takes the
 * Gaussian's integral over the shape, so the fill spreads past its edge
 * and thins inside it. Such a box has no border. */
#define SCENE_NODE_BOX  2
#define SCENE_NODE_TEXT 3 /* the text after the record, with a font resource */
/* CELL: the tree of the client of cell, its origin at the node's, clipped
 * to w x h, to the node's radii and to the home's groups around it; w x h
 * is the client's tile: its
 * INFO says w x h, again whenever they change. A radius is cut to half
 * the shorter side, as a box's, and in a corner the radii cut off the
 * pointer reaches what the home draws behind the node. The home's alone
 * (SCENE_CLIENT_HOME), and no child of its own: one node a cell, not the
 * home's own; a client no node names is not drawn and takes no input, its
 * tree kept: its PRESENT is taken and draws nothing, and its FRAME comes
 * with the next frame drawn for another reason. A cell that is no client,
 * or one that ended, draws nothing. */
#define SCENE_NODE_CELL      4
#define SCENE_NODE_OUTLINE   5 /* a prepared quadratic outline at w x h in color */
#define SCENE_NODE_GLYPH_RUN 6 /* sfnt SHA-256 in resource, em and weight, then placements */
/* SURFACE: a part of the scene the compositor places over everything it
 * draws, the other clients' tiles too: a menu. What is under it is drawn
 * after every tile, from the surface's place, which is its parent's origin
 * and scroll and its own x, y, as any node's: the group it hangs from is
 * its parent. Only the display clips it: no group around it, not its
 * client's tile, nor a CELL node's size and corners. w x h, neither zero,
 * is the rectangle the compositor keeps on the display: a surface that
 * would pass an edge is moved to be SCENE_SURFACE_EDGE inside it, the
 * left and the top edge first when it is longer than the display. What is
 * under it is not clipped to the rectangle, so a shadow may lie around
 * it. The rectangle takes the pointer as a node that says INPUT does,
 * behind the nodes under it that say so. A surface under a surface is
 * drawn after it: a menu's menu. flags is zero. A client has
 * SCENE_SURFACES_MAX at most.
 *
 * Surfaces. One chain of them is open on a display: a new surface ends
 * every surface, any client's, that it is not under. An ended surface is
 * drawn no more, nor what is under it, and takes nothing; its client is
 * told (SCENE_MSG_ENDED), once, and deletes it. A surface put under an
 * ended one is ended as it is put, and ends nothing. Put again it is
 * ended still; deleted and put, it is a new one. An ENDED may cross a
 * delete and a put of its id: it then names the new surface, which is
 * not ended. An input that ended a surface has its ENDED sent before
 * anything of the input after it, so a client hears an end and a press
 * in the order a person made them. But for an ENDED its client's queue
 * had no room for: that one is kept, and tried again each time the
 * compositor next has something to do, after the first thing it does
 * then, which may be an input's own message to that client.
 * While the frame on screen shows a surface that is open still, the
 * pointer and the keys are the chain's: a press outside every surface
 * ends them all and goes to no client, nor does its release; the
 * pointer's moves and the wheel reach only what is on a surface, and the
 * wheel scrolls a group of the surface it is over and no other; a key
 * pressed goes to no client, nor do its repeats and its release, and
 * Escape ends them all. A button held since before a surface showed
 * keeps the pointer until it is up, and a key held since then goes on to
 * its client (docs/m5.md 4). */
#define SCENE_NODE_SURFACE 7
/* Fields. A FIELD is text that the compositor holds, draws and edits: a
 * key pressed while the field has the keys is applied and drawn in the
 * compositor's turn, with no turn of the field's client. The node is
 * the rectangle w x h, all of it the field's to press. Its text starts
 * pad_x in and pad_y down and is drawn in color, in rows `line` units
 * high, at the em and the weight a GLYPH_RUN says them by, clipped to
 * the rectangle; border_color is what is behind a selection.
 * resource is zero, or the name of the COLOR_FONT resource whose
 * glyphs the field draws for the text that font has, among its other
 * glyphs: the one colour font the compositor has shaping tables for
 * (src/std/text/noto.g), which it reads from the client's own bytes of
 * it, since they hashed to that name. A name the client did not send,
 * or any other resource's, is refused with SCENE_REASON_RESOURCE.
 * field is SCENE_FIELD_* and limit the most bytes of text, 0 for
 * SCENE_FIELD_TEXT_MAX. flags is zero. A client has SCENE_FIELDS_MAX at
 * most: one more is refused with SCENE_REASON_FULL. A put is refused
 * with SCENE_REASON_NUMBER when the rectangle has no room for text
 * inside its padding, w under 2 * pad_x + 1 or h under 2 * pad_y + 1,
 * when line is not 1 to 1024, and when limit is past
 * SCENE_FIELD_TEXT_MAX; with SCENE_REASON_SOURCE for an em or a weight
 * a GLYPH_RUN could not say; and with SCENE_REASON_KIND for a field
 * bit that is none, and for SECRET with MULTI: rows that wrap by the
 * glyphs would show how wide a secret's words are. And with
 * SCENE_REASON_FULL once its present had SCENE_FIELD_WORK bytes of
 * field text worked over (the records, below).
 *
 * The text is UTF-8 with no control character of either block but the
 * tab and, in a MULTI field, the line feed, and with neither the line
 * nor the paragraph separator (U+2028, U+2029). It is the node's while
 * the node is a field: a put of the node keeps it and lays it out by
 * the node's new numbers, and a delete, or a put of the node as another
 * kind, erases it. A text longer than a limit put after it stays, and
 * takes only edits that put nothing in until it is within the limit.
 * A MULTI field wraps at its width and its rows scroll
 * under the wheel, before a group around it does; any other is one row
 * that scrolls to its caret. MULTI is the field's for as long as its
 * node is one: a put that changes it is refused (KIND). A field has
 * 4,096 rows at most: of a text that wraps to more, the last row holds
 * the rest. A SECRET field shows a dot for each grapheme, keeps no step
 * to undo, is one word to the moves and presses that go by words, and
 * says nothing of its text to the inspector.
 *
 * The keys. A press on a field gives its client the keys, as a press on
 * a SCENE_NODE_INPUT node does, and chooses the field; a press on
 * any other node leaves the client's chosen field as it was, and the
 * client says when none is to have them (SCENE_FIELD_BLUR). While the
 * client has the keys, a key pressed is its chosen field's: the
 * characters of a US keyboard, the moves by grapheme, word, row and
 * text with and without Shift, the deletions, select all, undo and redo
 * (the list is in src/std/scene/field.g, at `key`). The client hears
 * nothing of such a key, nor of its repeats and its release, whatever
 * has the keys by then: a repeat is applied while the field the key
 * was pressed in has the keys, and dropped once it has not. It hears
 * nothing of the pointer on a field: a press puts the caret, a second
 * in a row takes the word and a third all of it, and a drag selects.
 * Enter is a submit in a field of one row, and a line feed in a MULTI
 * field unless it says ENTER, where Enter is a submit and Shift-Enter
 * the line feed; Command-Enter is a submit in any. A submit, a copy
 * and a cut are their key's press, and no repeat of it. Tab moves the
 * keys to the client's next field that the frame has some of in view
 * and that a press could reach, in the order of the tree, and
 * Shift-Tab to the one before, around from the last to the first. A
 * press could reach a field when one at the middle of what the frame
 * shows of it would be the field's: not one that a node with
 * SCENE_NODE_INPUT, another client's tile or a surface is over there,
 * so Tab does not leave a dialog for what the dialog covers. What a
 * field has no use for goes on to the client as a KEY message whose
 * node is the field, with its repeats and its release: Tab when no
 * other field is in view and in reach, Escape,
 * a chord it does not know, and the chord of a paste, with its ticket,
 * for the client to redeem and INSERT. What the client does about such
 * a key takes a turn of its: a key pressed before its records arrive
 * is the chosen field's still.
 *
 * What the client hears. SCENE_MSG_FIELD when a field of its gets or
 * loses the keys, when its text becomes empty or stops being, and when
 * the height of its rows changes: never for a character that changes
 * none of those. SCENE_MSG_TEXT at a submit, with all of the field's
 * text, and at a copy or a cut, with its selection: the clipboard is
 * the client's to write. A text comes in parts of SCENE_TEXT_PART_MAX
 * bytes at most, the first unasked and each one after it when the
 * client asks (SCENE_FIELD_READ); its serial counts the client's own
 * texts. A client is told one text at a time:
 * a submit that comes before the last part of another went waits, and
 * takes what its field holds then; a copy or a cut is dropped. A TAKE
 * field is emptied as its submit takes the text, so that what is typed
 * after it is the next text's. Both messages are sent after the input
 * that caused them, once a turn of the compositor, and one a full queue
 * has no room for is kept and sent later.
 *
 * What the client does is a SCENE_RECORD_FIELD, a struct scene_field_op
 * and its bytes. A field's revision counts its edits, and the messages
 * say it: an EDIT names the revision its client read, and the
 * compositor moves it past the edits made since, so that a client that
 * rewrites what it read does not undo what the person typed meanwhile:
 * what was put inside the EDIT's range since stays, the range's bytes
 * around it go, and the EDIT's bytes go in where the range starts.
 * The edits made since are all of them, the client's own earlier EDITs
 * too: an EDIT makes one revision or several, and no message says
 * which, so a client that edits twice against one revision has the
 * second moved past the first, and one that means the text its first
 * EDIT made reads it again (SUBMIT).
 * A record is refused for what its client could have known: a node
 * that is no field of its or a part that no text has (ID), a revision
 * the field never had, an EDIT's end before its start or a word its
 * verb does not read that is not zero (NUMBER), an EDIT's bytes that
 * are not text the field holds or a size past the record (TEXT), a
 * verb that is none (KIND), and a record but a READ, as a FIELD's
 * put, after those of its present that had the compositor work over
 * more than SCENE_FIELD_WORK bytes of text (FULL). That is the text
 * the compositor shaped for the present's FIELD puts and records, a
 * field's whole text where it is one row or its width or look is
 * another and the paragraphs an edit is in where it is MULTI; the
 * text it stepped over a grapheme at a time, a secret's for its dots
 * and, after each change an edit makes, the grapheme before each end
 * of the selection that is beside a byte that is not ASCII, to bring
 * that end to a grapheme's edge; and for each record a 256th of its
 * field's text and of its own bytes, which it moves. Where the
 * selection is, a client does not know: in text of letters that is a
 * few bytes of difference a change, and it is more only where the
 * client's text has a grapheme that is long, or a run of regional
 * indicators, which pair from the run's start. A text with
 * nothing to shape, empty lines, is laid out with nothing counted,
 * and the ring's 5,000 puts of one are a tenth of a second. The one
 * that passes the bound is done whole, and the most one does is an
 * EDIT moved around eight runs put in since, ten changes that each
 * lay out 2 * SCENE_FIELD_TEXT_MAX and step over as much for each end
 * of the selection: a present has SCENE_FIELD_WORK and that worked
 * over at the most. What it could
 * not know is dropped with a line on the log: an EDIT against a
 * revision older than the last 32 edits, one whose range was put into
 * in more than 8 places since, one whose range ends past the text or
 * inside a code point of it, or one the field has no room for, and an
 * INSERT, whose bytes are a clipboard's, that is not text the field
 * holds. An INSERT longer than the field has room for goes in as far
 * as it fits, to a code point, and one into a field at its limit does
 * nothing. An INSERT is a step the person undoes in the field that
 * has the keys, and no step in any other.
 *
 * The compositor erases a field's text and the steps that undo it when
 * the field goes, a text it told when its last part went or its client
 * did, and the bytes of a record once used. */
#define SCENE_NODE_FIELD   8
#define SCENE_FIELD_MULTI  0x1 /* wraps at its width and takes line feeds */
#define SCENE_FIELD_ENTER  0x2 /* MULTI: Enter is a submit, Shift-Enter a line feed */
#define SCENE_FIELD_SECRET 0x4 /* a dot a grapheme, no undo, no text to the inspector */
#define SCENE_FIELD_TAKE   0x8 /* a submit empties it */
struct scene_placement {
    uint32_t id;
    int32_t  x, y; /* baseline origin in 26.6 units from the node's top left */
};
_Static_assert(sizeof(struct scene_placement) == 12, "a positioned glyph");
/* A glyph run may say what is shown there: the last said_size bytes of its
 * payload, after one placement or more, are text in UTF-8. The scene
 * neither draws nor reads them. The inspector's tree gives them
 * (docs/m6.md 6), so that what is on screen can be read as text where the
 * program shaped it. The text is the program's to choose: its own glyphs',
 * or its row's, said by the row's first runs with those after saying
 * nothing, as the UI kit does, so that a row one run can say reads as one
 * line. No one checks the bytes: whoever shows them quotes them. A program
 * says of a secret what it shows of it. */

/* A box's paint: what fills it. */
#define SCENE_PAINT_COLOR 0 /* color */
/* The part of an image resource that source names, drawn over the box:
 * each pixel of the display takes the mean of the image's it covers. */
#define SCENE_PAINT_IMAGE 1

#define SCENE_NODE_INPUT \
    0x1 /* the node and its subtree take pointer and key events (docs/m5.md 4) */
/* group: the wheel scrolls it along an axis its content is longer than
 * its clip on; content_w, content_h are the content's size (docs/m5.md 4).
 *
 * Scrollbars. The scene draws such a group's bars itself, and they are no
 * nodes of the client's: along the far edge of each axis that scrolls, a
 * thumb as much of the edge as the clip is of the content, as far along it
 * as the scroll is along what it may go. A group less than two of the bands
 * below wide or high has no bars: a band is half of its group at most each
 * way. They show from when the wheel scrolls the group until the pointer
 * leaves it, a group inside it being part of it, or the wheel scrolls
 * another group that has bars, one inside it too, whose bars show in their
 * place, and then go; the pointer on one as it goes shows them again. While
 * a bar is there, a band along that edge takes the pointer in place of what
 * is under it: the wheel on it scrolls what it would with no band, the bars
 * that show staying, and one that scrolls nothing is no node's. A press of
 * the left button on the thumb holds it and one beside it brings the thumb's
 * middle there, and until that button's release the pointer drags it, the
 * group scrolled as by the wheel (SCENE_MSG_SCROLLED). The client hears
 * nothing of the pointer on a bar, nor of a button pressed on one or of any
 * other while that one is held. A group that says SCROLL no more has no
 * bars. */
#define SCENE_NODE_SCROLL 0x2
/* CELL: the client's picture in grey at half its brightness, its alpha
 * kept: over black, which a home's ground is, the picture at half its
 * opacity. Each pixel is so darkened where it is drawn, so what a
 * client draws over its own nodes covers them as it did. */
#define SCENE_NODE_DIM 0x4
/* The node, and what is under it, goes when it has come to rest: when
 * every motion of its has ended, at once when none is under way. A later
 * put of the id without the flag keeps it. */
#define SCENE_NODE_EXIT 0x8
/* The node and its subtree, as they take input, hear of the buttons and
 * the wheel only: no ENTER, LEAVE or MOVE comes to their client. For a
 * node whose states the scene shows (SCENE_RECORD_NODE_STATE), so that
 * the pointer's coming and going costs its program no turn. A node is
 * told of the pointer's moves and its going as it was of its coming: by
 * what it said in the frame the pointer came onto it in, whatever it
 * says by then. */
#define SCENE_NODE_QUIET 0x10
/* group: what is under it shows its states together (below, "States"). */
#define SCENE_NODE_STATES 0x20

/* Motion. A put of a node that is already there moves each thing of it
 * the put changes, by the put's curve: its position, its size, its
 * scroll, its radii, and its two colors, which move premultiplied.
 * Whatever the put leaves as it was goes on as it was going. Time is the
 * display's ticks: a tick's number decides what a frame shows, so a
 * frame that came late skips what it missed and stretches nothing. A put
 * to what is moving starts from where it is, and a spring from how fast
 * it is going too. What has come to rest is at the put's value, to the
 * bit, and a scene at rest draws no frame. A new node, and CURVE_NONE,
 * are there at once. A motion carries no number past twice
 * SCENE_UNIT_MAX: it is held there. A group clips while neither of its
 * sizes is zero, so one that a motion takes to nothing clips nothing
 * from the tick its size is there, and shows what is in it whole. A
 * group that closes and is to go (SCENE_NODE_EXIT) goes at that tick
 * when its size is the last of its motions to rest.
 *
 * The cubic curves are CSS's, by their two control points. A spring is
 * given by its duration, the period it would swing with were nothing
 * to slow it, and its bounce: at 0 it comes to rest without passing its
 * target, above 0 it passes and returns, below 0 it is slower still. It
 * takes longer than its duration to rest. */
#define SCENE_CURVE_NONE        0 /* at once */
#define SCENE_CURVE_LINEAR      1 /* over duration_ms, evenly */
#define SCENE_CURVE_EASE        2 /* over duration_ms, by the cubic 0.25, 0.1, 0.25, 1 */
#define SCENE_CURVE_EASE_IN     3 /* 0.42, 0, 1, 1 */
#define SCENE_CURVE_EASE_OUT    4 /* 0, 0, 0.58, 1 */
#define SCENE_CURVE_EASE_IN_OUT 5 /* 0.42, 0, 0.58, 1 */
#define SCENE_CURVE_SPRING      6 /* a spring of duration_ms and bounce */
/* A spring's bounce is within this of zero, so that it comes to rest. */
#define SCENE_BOUNCE_MAX 0.9f

/* Positions and sizes are binary32 numbers of scene units, y down. Every
 * one must be finite and within SCENE_UNIT_MAX, and a size, a radius or
 * a width not below zero. A
 * unit is as many pixels as the display's scale says, so a node may sit
 * between pixels: the compositor draws how much of each pixel it covers.
 *
 * Wire colors are straight, linear-light extended Display P3. Four binary16
 * words in RGBA memory order give 0xAAAABBBBGGGGRRRR on little endian.
 * RGB must be finite. 1.0 is SDR white, values above it use EDR headroom,
 * and negative values extend the gamut. Alpha clamps to [0, 1], with NaN
 * treated as transparent. The same rules apply to RGBA16Float images.
 *
 * A field that a node's kind does not name below is zero, as a number: a
 * binary32's negative zero is zero. */
struct scene_node {              /* 192 bytes, then text_size bytes: UTF-8, or glyph placements */
                                 /* and the said_size bytes they say */
    uint32_t id;                 /* 1..SCENE_NODE_MAX, the client's choice; 0 is the root */
    uint32_t parent;             /* 0 the root, or a node of this client */
    uint32_t kind;               /* SCENE_NODE_* */
    uint32_t order;              /* among siblings, lowest first; ties by id */
    float    x, y;               /* from the parent's origin and scroll */
    float    w, h;               /* group: the clip when both are nonzero; box, outline: size; */
                                 /* glyph run: bounds; cell: the tile; surface: what is kept */
                                 /* on the display */
    float    radii[4];           /* box, cell: the corners' radii, from the top left clockwise */
    uint64_t color;              /* box: a COLOR paint's fill; text, outline, glyph run: the ink */
    uint64_t border_color;       /* box: its border's */
    float    border;             /* box: the border's width; 0 for none */
    uint32_t paint;              /* box: SCENE_PAINT_* */
    float    source[4];          /* IMAGE paint: the part of the image drawn, x, y, w, h */
                                 /* in its pixels */
    float    scroll_x, scroll_y; /* group: added to every child's position */
    float    content_w, content_h; /* SCROLL: the content's size */
    float    em;                   /* glyph run: the em's size in units, 1..256 */
    uint32_t weight;       /* glyph run: Inter's F2DOT14 weight + 16384; 0 for a color font */
    uint32_t flags;        /* SCENE_NODE_*, or 0 */
    uint32_t curve;        /* SCENE_CURVE_* */
    uint32_t duration_ms;  /* with a curve: how long the motion takes; else zero */
    uint32_t text_size;    /* TEXT or GLYPH_RUN payload bytes, 0..SCENE_TEXT_MAX */
    uint32_t cell;         /* CELL: the cell whose client it shows */
    uint8_t  resource[32]; /* IMAGE paint, text font, outline, glyph run, or a FIELD's colour font:
                            * the hash; else zero */
    float    bounce;       /* CURVE_SPRING: -SCENE_BOUNCE_MAX to SCENE_BOUNCE_MAX; else zero */
    uint32_t said_size;    /* glyph run: the payload's last bytes, the UTF-8 it shows; else zero */
    float    blur;         /* box, COLOR paint, no border: its Gaussian's standard deviation; */
                           /* 0 for a box with an edge */
    uint32_t field;        /* FIELD: SCENE_FIELD_*; else zero */
    uint32_t limit; /* FIELD: the most bytes of text, 0 for SCENE_FIELD_TEXT_MAX; else zero */
    float    line;  /* FIELD: a row's height in units, 1..1024; else zero */
    uint16_t pad_x, pad_y; /* FIELD: how far in from the box its text is; else zero */
};

/* ---- The tree for the inspector (docs/m6.md 6) ----------------------------
 * The compositor writes its whole scene into the first SCENE_PICTURE bytes
 * of the tree object init gave it, after every composite: the header,
 * count records, and the frame number once more right after the last
 * record. A reader takes the header, the records and that trailer; the
 * same frame at both ends is a whole snapshot, else it reads again.
 * Positions are on the display, as the frame drew them: a node's origin
 * after its tile, its ancestors and their scrolls, and its motion. */
#define SCENE_TREE_NODES_MAX 8192 /* records that fit SCENE_PICTURE with the header and trailer */
/* A record's tile for a client the home does not show: it comes after the
 * clients shown, each node not visible, its origin from 0, 0. */
#define SCENE_TREE_NO_TILE 0xFFFFFFFF

struct scene_tree_header { /* 128 bytes */
    uint64_t frame;        /* the frame these records drew; 0 while they are being written */
    uint32_t count;        /* records after the header */
    uint32_t truncated;    /* 1: the scene had more nodes than SCENE_TREE_NODES_MAX */
    uint32_t w, h;         /* the display, in units */
    uint32_t tiles;
    uint32_t clients; /* live */
    float    pointer_x, pointer_y;
    uint32_t cursor_shown;
    uint32_t buttons;                /* a bit per SYS_BUTTON_* held */
    uint32_t modifiers;              /* SCENE_MOD_* */
    uint32_t under_cell, under_node; /* the node under the pointer; node 0 for none */
    uint32_t focus_cell, focus_node; /* where keys go: the client's chosen FIELD, else the node a
                                        press gave them to */
    uint32_t grab_cell, grab_node;   /* held by a button */
    uint32_t write_us;               /* what this write took, the records and the trailer */
    uint8_t  pad[48];
};

struct scene_tree_node {   /* 504 bytes */
    uint32_t cell;         /* the client's cell */
    uint32_t tile;         /* its tile, or SCENE_TREE_NO_TILE */
    float    x, y;         /* the node's origin on the display */
    float    vis_x, vis_y; /* what the clip leaves visible of it; 0 by 0 for nothing */
    float    vis_w, vis_h;
    uint32_t depth;              /* 0 for a child of the client's root */
    float    scroll_x, scroll_y; /* GROUP: its scroll as the frame drew it, the wheel's and the
                                  * motion's. FIELD: its text's scroll */
    uint32_t bar; /* 0: a client's node. 1, 2: the scene's own, a part of the scrollbar
                   * of the group node.id along y, x: a BOX as the scene drew it */
    /* As the client put it; payload: text_size bytes in text. A FIELD's
     * text_size and said_size are the compositor's: text is the length
     * of the field's text, its selection's anchor and its caret, three
     * uint32_t in bytes, then the first said_size bytes of the text,
     * whole characters, and none of a SECRET field's. */
    struct scene_node node;
    uint8_t           text[SCENE_TEXT_MAX];
    uint64_t          incarnation; /* dynamic CLIENT from init, zero for a boot client */
};

/* ---- The picture (docs/m7.md 7) ------------------------------------------
 * On a window's WebGPU surface the compositor presents nothing on the
 * Display, so the inspector's shot finds the desktop here, in the tree
 * object after the tree: when the scene comes to rest after a frame, the
 * compositor draws it once more, a pixel a unit of the display, and
 * reads it back into the rows, h of them, pitch bytes apart, w * 8 of
 * each the pixels: premultiplied RGBA16Float, linear extended Display P3. Its
 * frame is the frame it is a picture of, the tree's numbering, and is 0
 * while the rows are written. A nonzero w with frame 0 means a picture is
 * pending. The compositor publishes that state before presenting offscreen.
 * A reader takes
 * the header, the rows it wants and the frame once more: the same frame
 * both times is a whole picture. Without a window the compositor writes
 * it after every frame when there is a tree; at unit scale it reads the
 * same texture used to present that frame. An oversized picture has w = 0. */
#define SCENE_PICTURE      SYS_U64(0x400000) /* the header: after the tree's 4 MiB */
#define SCENE_PICTURE_ROWS (SCENE_PICTURE + SYS_PAGE_SIZE)
#define SCENE_PICTURE_MAX  (SYS_TREE_SIZE - SCENE_PICTURE_ROWS) /* the rows' bytes at most */

struct scene_picture { /* 32 bytes */
    uint64_t frame;    /* the frame it is a picture of; 0 while the rows are written */
    uint32_t w, h;     /* the display: w is 0 while there is no picture */
    uint32_t pitch;    /* bytes from a row to the next: w * 8 up to a multiple of 256 */
    uint32_t reserved;
    uint64_t pad;
};

/* ---- The ring and its records -------------------------------------------- */

struct scene_ring {
    uint32_t magic; /* SCENE_RING_MAGIC */
    uint32_t size;  /* SCENE_RING_SIZE */
    uint64_t head;  /* the client: bytes written, free-running */
    uint8_t  pad[48];
};

#define SCENE_RECORD_NODE_PUT    1 /* a struct scene_node and its text */
#define SCENE_RECORD_NODE_DELETE 2 /* a uint32_t id: the node and its subtree go */
#define SCENE_RECORD_PAD         3 /* nothing: fills the ring to its end */
#define SCENE_RECORD_NODE_STATE  4 /* a struct scene_state: how a node looks in a state */
#define SCENE_RECORD_FIELD       5 /* a struct scene_field_op and its bytes: "Fields" */

/* States. A node that takes input is hovered while the pointer is on it,
 * and pressed while a button that went down on it is held; while one is
 * held, the node it went down on is the one hovered, wherever the
 * pointer is, and no other is. A FIELD is focused while it has the
 * keys: while it is its client's chosen one and the keys are that
 * client's ("Fields"). The node, and what is under it, may each
 * say how they look then: a state's record names the fields it has in
 * place of the node's own, and the scene shows those while the state
 * lasts, pressed before focused and focused before hovered. When the
 * pointer, a button or the keys change
 * a node's state it goes from one look to the other by the node's own
 * curve (Motion), an image's source at once, and the client is told
 * nothing of it. A group that says SCENE_NODE_STATES is
 * hovered while the pointer is on a node in it, however deep,
 * pressed while a button holds one and focused while a field in it has
 * the keys, and everything under it, down to
 * the next such group, shows the group's states: a button's label
 * beside its box, a field's box around its text. A node under no such
 * group shows its own. A node is
 * in a state by where it is in the tree now: one put or moved under
 * such a group is in its states from then, and one moved out no longer.
 * Its own put takes it to the look it has there by the put's curve, as
 * to its place; a look that changes with no put of the node, since one
 * over it moved, changes at once. When the node the pointer is on, or
 * the held one, is deleted or put as another kind, its parent stands
 * for it until the pointer is found again, so what showed a group's
 * states with it keeps them meanwhile.
 *
 * A color is for a node that has one of its own, and a source for a box
 * an image fills, a rectangle of that image as a node's source is; a
 * source the node's image no longer holds, after a put gave it another,
 * is not shown. What the record's fields do not name is zero. A record
 * with no fields takes that state's look back, and a node's delete, or
 * a put of it as another kind, takes them all. */
#define SCENE_STATE_HOVER 1
#define SCENE_STATE_PRESS 2
#define SCENE_STATE_FOCUS 3
/* What a state has in place of the node's own. */
#define SCENE_STATE_COLOR  0x1 /* color */
#define SCENE_STATE_SOURCE 0x2 /* an IMAGE paint's source */

struct scene_state {    /* 40 bytes */
    uint32_t id;        /* the node, which is there */
    uint32_t state;     /* SCENE_STATE_HOVER, SCENE_STATE_PRESS or SCENE_STATE_FOCUS */
    uint32_t fields;    /* SCENE_STATE_COLOR, SCENE_STATE_SOURCE: which follow; 0 for none */
    uint32_t reserved;  /* zero */
    uint64_t color;     /* as a node's */
    float    source[4]; /* as a node's */
};

/* What a client does to a field of its ("Fields"). */
#define SCENE_FIELD_EDIT 1   /* bytes start..end of the text as it was at revision become */
                             /* the bytes; with end 0, the bytes go before the text */
#define SCENE_FIELD_INSERT 2 /* the bytes in place of the selection, as far as the field */
                             /* has room, as the person's own edit, which undoes: a paste */
#define SCENE_FIELD_FOCUS 3  /* the field is its client's chosen one, with all of its */
                             /* text selected when start is SCENE_FIELD_ALL */
#define SCENE_FIELD_BLUR   4 /* it is chosen no more, if it was */
#define SCENE_FIELD_SUBMIT 5 /* as its submit's key */
#define SCENE_FIELD_READ   6 /* the part from start of the text whose serial is revision */
#define SCENE_FIELD_ALL    1

struct scene_field_op { /* 24 bytes, then size bytes; a word its verb does not read is zero */
    uint32_t id;        /* the node, a field of the client's; READ: any */
    uint32_t verb;      /* SCENE_FIELD_EDIT to SCENE_FIELD_READ */
    uint32_t revision;  /* EDIT: the revision start and end are of. READ: the text's serial */
    uint32_t start;     /* EDIT: the first byte. FOCUS: 0 or SCENE_FIELD_ALL. READ: the */
                        /* part's offset, where the part before it ended */
    uint32_t end;       /* EDIT: one past the last byte */
    uint32_t size;      /* EDIT, INSERT: the bytes that follow */
};

struct scene_record { /* 16 bytes, then the body, the whole padded to 16 */
    uint32_t size;    /* header, body and padding */
    uint32_t type;    /* SCENE_RECORD_* */
    uint64_t seq;     /* the client's count of records; REFUSED names it */
};

/* ---- Resources ------------------------------------------------------------- */

#define SCENE_RESOURCE_COLOR_FONT 4 /* sfnt bytes for runtime COLRv1 glyph runs, size and hash */
#define SCENE_RESOURCE_IMAGE      1 /* rows top down in the declared format */
#define SCENE_RESOURCE_OUTLINE    3 /* linear RGBA8 words: std.outline.prepare */
#define SCENE_RESOURCE_FONT       2 /* an image of count cells of cell_w x cell_h, in a row */
/* A side of an image or an atlas, at most; the size caps the area. 8192
 * is the largest side of a texture a WebGPU device has by default, and
 * the compositor makes a texture of each resource (docs/m7.md 7). */
#define SCENE_IMAGE_SIDE_MAX 8192

#define SCENE_FORMAT_RGBA8   1 /* straight Display P3, sRGB transfer curve */
#define SCENE_FORMAT_RGBA16F 2 /* straight linear extended Display P3, finite RGB */

struct scene_resource {      /* in the RESOURCE message; the bytes are in the object */
    uint32_t kind;           /* SCENE_RESOURCE_* */
    uint32_t w, h;           /* the image's size, or the atlas's */
    uint32_t cell_w, cell_h; /* font: one glyph's box; else zero */
    uint32_t first, count;   /* font: the code points, first..first + count - 1; else zero */
    uint32_t format;         /* SCENE_FORMAT_*; font atlases use RGBA8 coverage in alpha */
    uint64_t size;           /* the bytes, from the object's start */
    uint8_t  hash[32];       /* SHA-256 of the bytes: the name nodes use */
};

/* ---- Messages ---------------------------------------------------------------- */

/* Every message starts with its kind, a uint32_t; the rest is the kind's. */
#define SCENE_MSG_RING     1 /* client to compositor, with the ring's capability (READ) */
#define SCENE_MSG_RESOURCE 2 /* with the object's capability (READ): a struct scene_resource */
#define SCENE_MSG_PRESENT  3 /* the doorbell: the records up to head are a frame */
#define SCENE_MSG_INFO     4 /* either way: the request, and the reply with the rest filled; */
                             /* and unasked, when the display's size changed (below)        */
#define SCENE_MSG_FRAME 5    /* compositor to client: a frame holding its present, or the */
                             /* frame it asked for, is on screen                        */
#define SCENE_MSG_REFUSED 6  /* compositor to client: a record or a resource was not taken */
#define SCENE_MSG_POINTER \
    7 /* compositor to client: the pointer over a node of its (docs/m5.md 4) */
#define SCENE_MSG_KEY      8  /* compositor to client: a key, to the focus */
#define SCENE_MSG_SCROLLED 9  /* compositor to client: the wheel moved a scroll group of its */
#define SCENE_MSG_KEYS     10 /* home to compositor: the keys to a client by its cell, or back */
/* Client to compositor: a FRAME for the next frame, whatever it holds,
 * once. A frame that holds only the scene's own motion tells no client;
 * one that draws each frame asks, and asks again when it hears: it then
 * hears of the frames drawn after its asking came, which while a motion
 * runs may be every other one. */
#define SCENE_MSG_NEXT 11
#define SCENE_MSG_ENDED \
    12 /* compositor to client: a surface of its was ended (SCENE_NODE_SURFACE) */
#define SCENE_MSG_FIELD 13 /* compositor to client: a field of its is another ("Fields") */
#define SCENE_MSG_TEXT  14 /* compositor to client: a part of a field's text ("Fields") */

/* What a client sends the compositor, each kind in one layout, so that a
 * compositor in the language receives them as one record (docs/lang.md 3,
 * "Messages are flat"): RING with the ring's object, READ, in the slot;
 * RESOURCE with the resource, and the object that holds its bytes, READ,
 * in the slot; PRESENT, NEXT and the INFO request with the kind alone; KEYS,
 * the home's alone (SCENE_CLIENT_HOME), with the cell whose client the
 * keys go to from then on, as a press there would give them, or
 * SCENE_KEYS_HOME for the home: one whose client is not there yet has
 * them when it comes, unless a press gave them elsewhere first, and one
 * the home does not show hears none until it is shown. The rest is
 * zero. */
#define SCENE_KEYS_HOME 0xFFFFFFFF
struct scene_msg_client {
    uint32_t              kind;
    uint32_t              cell;     /* KEYS */
    struct scene_resource resource; /* RESOURCE */
    struct sys_cap_slot   object;   /* RING, RESOURCE: the object, tagged */
};

/* The INFO reply, the compositor's first message to a client; and, sent
 * unasked to a client that has had its reply, the client's tile as it
 * is from then on whenever its size or the period changed: a client
 * came or went, the display's scale changed, a window was resized
 * (docs/m7.md 7). A client that lays itself out by its tile's size does
 * so anew, as tests/inputbench does its background. It comes among the
 * client's other messages, before a frame it waits for as well as
 * after, so a client that does nothing with it goes on to the next; the
 * library below does that for a client that has not said it follows its
 * tile's size (cell_scene_follow_size). */
struct scene_msg_info {
    uint32_t kind;
    uint32_t w, h;      /* the client's root: its tile */
    uint32_t cell;      /* the client's own cell, as a CELL node and KEYS name one: */
                        /* what a home's CELL node must not name                    */
    uint64_t period_ns; /* the frame period */
};

struct scene_msg_frame {
    uint32_t kind;
    uint32_t reserved;
    uint64_t frame;    /* the frame's number */
    uint64_t shown_ns; /* when it reached the screen, CLOCK_MONOTONIC */
    uint64_t period_ns;
    uint64_t composite_ns; /* what the compositor spent drawing it: the budget's number */
    uint64_t tail;         /* the ring's bytes the compositor has read, free-running */
};

/* The pointer, from the compositor to the client whose node is under it:
 * the node, and the pointer from the node's origin. A button down makes
 * the node the focus and holds the target until the button is up. */
#define SCENE_POINTER_ENTER 1
#define SCENE_POINTER_LEAVE 2
#define SCENE_POINTER_MOVE  3
#define SCENE_POINTER_DOWN  4
#define SCENE_POINTER_UP    5
#define SCENE_POINTER_WHEEL 6 /* over a node that asked for input; units in value */

struct scene_msg_pointer { /* 40 bytes */
    uint32_t kind;         /* SCENE_MSG_POINTER */
    uint32_t what;         /* SCENE_POINTER_* */
    uint32_t node;         /* the target */
    uint32_t button;       /* DOWN, UP: SYS_BUTTON_*; WHEEL: 0 vertical, 1 horizontal */
    float    x, y;         /* the pointer, from the node's origin, in units */
    float    value;        /* WHEEL: how far, in units, positive away (docs/m5.md 4) */
    uint32_t buttons;      /* the buttons held, a bit per SYS_BUTTON_* */
    uint64_t time_ns;      /* sv's time of the record */
};

#define SCENE_MOD_SHIFT 1 /* held, as the compositor counts them from the keys */
#define SCENE_MOD_CTRL  2
#define SCENE_MOD_ALT   4
#define SCENE_MOD_META  8

struct scene_msg_key {     /* 32 bytes */
    uint32_t kind;         /* SCENE_MSG_KEY */
    uint32_t node;         /* the focus */
    uint32_t code;         /* the kernel's KEY_* */
    uint32_t value;        /* 1 down, 0 up, 2 repeat */
    uint32_t modifiers;    /* SCENE_MOD_* */
    uint32_t paste_ticket; /* native clipboard ticket, delivered to the focus with its key */
    uint64_t time_ns;
};

struct scene_msg_scrolled {      /* 16 bytes */
    uint32_t kind;               /* SCENE_MSG_SCROLLED */
    uint32_t node;               /* the scroll group */
    float    scroll_x, scroll_y; /* where the compositor put it, clamped to the content */
};

struct scene_msg_ended { /* 8 bytes */
    uint32_t kind;       /* SCENE_MSG_ENDED */
    uint32_t node;       /* the surface */
};

#define SCENE_FIELD_KEYS 1 /* the field has the keys */

struct scene_msg_field { /* 24 bytes */
    uint32_t kind;       /* SCENE_MSG_FIELD */
    uint32_t node;       /* the field */
    uint32_t revision;   /* its text's */
    uint32_t len;        /* its text's bytes */
    float    height;     /* its rows', in units */
    uint32_t flags;      /* SCENE_FIELD_KEYS, or 0 */
};

#define SCENE_TEXT_SUBMIT 1 /* all of the field's text, at its submit */
#define SCENE_TEXT_COPY   2 /* its selection */
#define SCENE_TEXT_CUT    3 /* its selection, which it has no more */
/* The most bytes of text one message carries: with the record it is
 * within SYS_MSG_MAX. */
#define SCENE_TEXT_PART_MAX 3840

struct scene_msg_text { /* 32 bytes, then size bytes */
    uint32_t kind;      /* SCENE_MSG_TEXT */
    uint32_t node;      /* the field */
    uint32_t what;      /* SCENE_TEXT_* */
    uint32_t serial;    /* the text's, which a READ for its next part names */
    uint32_t revision;  /* the field's when the text was taken */
    uint32_t total;     /* the text's bytes */
    uint32_t offset;    /* this part's place in it */
    uint32_t size;      /* this part's bytes: the text is whole at offset + size == total */
};

#define SCENE_REFUSED_RECORD   1 /* seq names the record; reason the field */
#define SCENE_REFUSED_RESOURCE 2 /* seq is 0; the bytes did not hash to the name */
#define SCENE_REFUSED_RING     3 /* the ring's header is not what the client made; a RING */
                                 /* without its object, with one that is no ring of        */
                                 /* SCENE_RING_SIZE, or a second; a PRESENT before the ring */
#define SCENE_REFUSED_KEYS 4     /* a KEYS from a client that is no home */

struct scene_msg_refused {
    uint32_t kind;
    uint32_t what;   /* SCENE_REFUSED_* */
    uint64_t seq;    /* the record's, for a record */
    uint32_t reason; /* SCENE_REASON_* */
    uint32_t reserved;
};

#define SCENE_REASON_ID 1       /* id 0, or past SCENE_NODE_MAX; a FIELD record's node that is */
                                /* no field of the client's, or a part no text has       */
#define SCENE_REASON_PARENT 2   /* not a node of the client, a cycle, too deep, a CELL node, */
                                /* or a CELL node over children                          */
#define SCENE_REASON_KIND 3     /* an unknown kind, flag, paint, curve or verb; a field set   */
                                /* that the node's kind does not name; a FIELD that is   */
                                /* SECRET and MULTI, or whose MULTI is another           */
#define SCENE_REASON_RESOURCE 4 /* a hash this client did not send, or of the wrong kind */
#define SCENE_REASON_TEXT     5 /* text past SCENE_TEXT_MAX, or a size that does not fit the */
                                /* record; an EDIT's bytes that are not text its field holds */
#define SCENE_REASON_HASH 6     /* the resource's bytes do not hash to its name */
#define SCENE_REASON_FULL 7     /* no room for one more resource, or for its bytes (SIZE_MAX); a */
                                /* surface more than SCENE_SURFACES_MAX; a field more    */
                                /* than SCENE_FIELDS_MAX; a FIELD's put or record past   */
                                /* its present's SCENE_FIELD_WORK                        */
#define SCENE_REASON_SOURCE 8   /* an IMAGE paint's source is empty or outside the image; a glyph */
                                /* run's or a field's em or weight, or a glyph of a run, */
                                /* is not the font's                                     */
#define SCENE_REASON_CELL 9     /* a CELL node from a client that is no home, of the home's own */
                                /* cell, or of a cell another node of the home's shows   */
#define SCENE_REASON_COLOR  10  /* non-finite RGB in a node or image */
#define SCENE_REASON_NUMBER 11  /* a position or size that is not finite or is past       */
                                /* SCENE_UNIT_MAX; a size, radius or width below zero; a  */
                                /* FIELD with no room inside its padding, or a line or a  */
                                /* limit past theirs; a FIELD record's revision the field */
                                /* never had, or a word its verb does not read            */

/* ---- The client library (cell/scene.c) ------------------------------------- */

/* What the compositor sends back, as cell_scene_event hands it over. */
union scene_reply {
    uint32_t kind; /* SCENE_MSG_FRAME, _REFUSED, _POINTER, _KEY, _SCROLLED, _ENDED, or, */
                   /* to a client that follows its tile's size, an unasked _INFO */
    struct scene_msg_info     info;
    struct scene_msg_frame    frame;
    struct scene_msg_refused  refused;
    struct scene_msg_pointer  pointer;
    struct scene_msg_key      key;
    struct scene_msg_scrolled scrolled;
    struct scene_msg_ended    ended;
};

/* cell_scene_open, once, with the boot info: the ring made and sent, the
 * root's size and the period asked and put in info; 0, or SYS_E_INVALID
 * when the cell has no Channel to a compositor. cell_node_put: the record,
 * with text_size payload bytes following it in RAM for TEXT or GLYPH_RUN, into
 * the ring; its sequence number, or SYS_E_FULL when the ring is full,
 * which a present and a wait for its frame cure, or SYS_E_INVALID for a
 * FIELD, whose messages this runtime does not read. cell_node_delete: the
 * same for a delete. cell_present: the doorbell. cell_next: a FRAME for
 * the next frame, whatever it holds (SCENE_MSG_NEXT). cell_resource_put: the
 * bytes in a Memory object of their own, hashed into r->hash, sent with
 * r; 0, or an error. cell_scene_event: the next message from the
 * compositor, a frame or a refusal, copied into reply; its kind. Both
 * waits release an event that is not the compositor's message, such as
 * a COMMITTED of the cell's own commits: a cell that wants those reads
 * them before it talks to the compositor. cell_scene_follow_size: from
 * here on cell_scene_event hands over an INFO the compositor sent
 * unasked, the tile's new size; without it such a message is taken and
 * passed over, so that a client that waits for a frame gets a frame. */
int64_t  cell_scene_open(const struct sys_boot_info* boot, struct scene_msg_info* info);
int64_t  cell_node_put(const struct scene_node* n);
int64_t  cell_node_delete(uint32_t id);
int64_t  cell_present(void);
int64_t  cell_next(void);
int64_t  cell_resource_put(struct scene_resource* r, const void* bytes);
uint32_t cell_scene_event(union scene_reply* reply);
void     cell_scene_follow_size(void);
/* The runtime's font (cell/font.c), sent as a resource the first time: the
 * hash text nodes name, 32 bytes. After cell_scene_open. */
const uint8_t* cell_font(void);
/* The character of a key for a US layout (cell/keymap.c): letters, digits,
 * the punctuation of the main block and the space, shifted when SHIFT is
 * among the modifiers; 0 for any other key or modifier. */
char cell_key_char(uint32_t code, uint32_t modifiers);

_Static_assert(sizeof(struct scene_node) == 192, "a node record is 192 bytes");
_Static_assert(offsetof(struct scene_node, blur) == 172, "a node's blur is at 172");
_Static_assert(offsetof(struct scene_node, field) == 176, "a node's field flags are at 176");
_Static_assert(offsetof(struct scene_node, pad_y) == 190, "a node's last field is at 190");
_Static_assert(sizeof(struct scene_field_op) == 24, "a field's record is 24 bytes");
_Static_assert(sizeof(struct scene_ring) == 64, "the ring header is 64 bytes");
_Static_assert(sizeof(struct scene_record) == 16, "a record header is 16 bytes");
_Static_assert(sizeof(struct scene_state) == 40, "a state is 40 bytes");
_Static_assert(sizeof(struct scene_resource) == 72, "a resource is 72 bytes");
_Static_assert(
    sizeof(struct scene_msg_client) == 96 && offsetof(struct scene_msg_client, object) == 80,
    "a client's message is a kind, a resource and the slot after them");
_Static_assert(sizeof(struct scene_msg_frame) == 48, "a frame message is 48 bytes");
_Static_assert(sizeof(struct scene_msg_pointer) == 40, "a pointer message is 40 bytes");
_Static_assert(sizeof(struct scene_msg_key) == 32, "a key message is 32 bytes");
_Static_assert(sizeof(struct scene_msg_scrolled) == 16, "a scrolled message is 16 bytes");
_Static_assert(sizeof(struct scene_msg_ended) == 8, "an ended message is 8 bytes");
_Static_assert(sizeof(struct scene_msg_field) == 24, "a field message is 24 bytes");
_Static_assert(sizeof(struct scene_msg_text) == 32, "a text message's record is 32 bytes");
_Static_assert(
    sizeof(struct scene_msg_text) + SCENE_TEXT_PART_MAX <= SYS_MSG_MAX,
    "a text's part fits a message");
_Static_assert(sizeof(struct scene_tree_header) == 128, "the tree's header is 128 bytes");
_Static_assert(sizeof(struct scene_tree_node) == 504, "a tree record is 504 bytes");
_Static_assert(
    sizeof(struct scene_tree_header)
            + (uint64_t)SCENE_TREE_NODES_MAX * sizeof(struct scene_tree_node) + 8
        <= SCENE_PICTURE,
    "the tree's records fit before the picture");
_Static_assert(sizeof(struct scene_picture) == 32, "the picture's header is 32 bytes");
_Static_assert(
    SCENE_PICTURE_MAX >= (uint64_t)2560 * 8 * 1600, "a picture of 2560 by 1600, as much as a shot");

#endif /* CELL_SCENE_H */
