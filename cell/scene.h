/* cell/scene.h: the protocol between a cell and the compositor cell
 * (docs/m4.md 3, 5.2). The runtime's domain, not Bedrock's: Bedrock carries these
 * messages and rings and never reads them. Node records travel through a
 * ring in a Memory object the client shares with the compositor, the
 * cell-to-Bedrock ring one level up; everything that carries a capability or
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

/* The compositor's clients at once, its own number and not Bedrock's count of
 * cells: a client is a tile, a column of the display beside the others
 * (src/std/scene/host.g), and seven of a display 1280 wide are 182 pixels
 * each, which a narrower one is of no use as; and each is a table of
 * SCENE_NODE_MAX nodes in the compositor's RAM, 2 MiB, and three of its
 * capabilities, its Channel's two ends and a ring, which the compositor
 * counts against its table beside the resources. A client past the
 * limit is refused with a line. */
#define SCENE_CLIENTS_MAX  7
#define SCENE_NODE_MAX     4096              /* per client: a screen of text is a few hundred */
#define SCENE_TEXT_MAX     256               /* placements, optional offsets and source */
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
/* A canvas's display list at most, a quarter of the ring: 1,365 boxes, a
 * chart's marks, in a record the ring takes at any head once the
 * compositor has read what was before it, with room beside it for the
 * frame's other records. And the lists of one client's canvases in all,
 * as much as its ring: what the compositor keeps of each client's draws
 * beside its nodes. */
#define SCENE_LIST_MAX   SYS_U64(0x40000)
#define SCENE_LISTS_SIZE SYS_U64(0x100000)
/* The widest Gaussian a BACKDROP paint may ask for, its standard
 * deviation in units: past it a pane shows no more than the mean color
 * of what is under it, and at the largest scale, 4, it is 256 pixels,
 * which the compositor blurs from a sixteenth of the pixels each way
 * with 113 taps a pass. */
#define SCENE_BACKDROP_BLUR_MAX 64.0f
/* A client's canvases that show a texture at once
 * (SCENE_RECORD_NODE_TEXTURE): the textures a stream draws for another
 * at once (cell/gpu.h, GPU_SHARES_MAX). And their pixels' bytes in all
 * at 8 a pixel, 64 MiB, as a client's resources': a picture of 3840 by
 * 2160, or four of 1920 by 1080. The compositor has a texture of its
 * own device for each, so seven clients' are 448 MiB there, and for a
 * frame after a record names a texture anew the one before as well. */
#define SCENE_TEXTURES_MAX     4
#define SCENE_TEXTURE_SIZE_MAX SYS_U64(0x4000000)

/* ---- The home ---------------------------------------------------------------
 * The flag of init's CLIENT message to the compositor (cell/sys.h,
 * SYS_BOOT_CLIENT) that names the home, home= (apps/init.c, start_home):
 * nothing a client sends makes it the home. While the home is there it
 * has the whole display and no other client has a tile. */
#define SCENE_CLIENT_HOME 1

/* ---- Nodes ---------------------------------------------------------------- */

#define SCENE_NODE_GROUP 1 /* moves, scrolls, clips and fades its children ("Scopes") */
/* BOX: a rectangle of w x h with four corner radii. Its fill is its paint
 * and its border a band of border units inside its edge, in
 * border_color, over the fill. A radius is cut to half the shorter side.
 * A box of a COLOR paint with a blur is that shape seen through a Gaussian
 * whose standard deviation is blur units, a shadow: each pixel takes the
 * Gaussian's integral over the shape, so the fill spreads past its edge
 * and thins inside it. Such a box has no border. */
#define SCENE_NODE_BOX 2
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
#define SCENE_NODE_CELL    4
#define SCENE_NODE_OUTLINE 5 /* a prepared quadratic outline at w x h in color */
/* GLYPH_RUN names the raw sfnt SHA-256 in resource. Inter, Noto Sans CJK JP
 * and Noto Color Emoji are stock faces. For Noto the compositor resolves its
 * own declared read-only blob on first draw. Other color faces need an
 * admitted COLOR_FONT resource in this scene. */
#define SCENE_NODE_GLYPH_RUN 6
/* SURFACE: a part of the scene the compositor places over everything it
 * draws, the other clients' tiles too: a menu. What is under it is drawn
 * after every tile, from the surface's place, which is its parent's origin
 * and scroll and its own x, y, as any node's: the group it hangs from is
 * its parent. Only the display clips it: no group around it, not its
 * client's tile, nor a CELL node's size and corners; and no group around it
 * fades it (below, "Scopes"). w x h, neither zero, is the rectangle the
 * compositor keeps on the display: a surface that would pass an edge is
 * moved to be SCENE_SURFACE_EDGE inside it, the left and the top edge first
 * when it is longer than the display. What is under it is not clipped to
 * the rectangle, so a shadow may lie around it. The rectangle takes the
 * pointer as a node that says INPUT does, behind the nodes under it that
 * say so. A surface under a surface is drawn after it: a menu's menu. flags
 * is zero. A client has SCENE_SURFACES_MAX at most.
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
/* CANVAS: a rectangle of w x h that shows what its program draws in it
 * freely: the draws of its display list, in the list's order, each from
 * the node's origin, clipped to w x h. The list is the node's, given by
 * a record of its own (SCENE_RECORD_NODE_LIST) and replaced whole by
 * the next: a canvas with none draws nothing, and a put of the node
 * that moves or sizes it keeps the list. A draw has no id, no state and
 * no motion and takes no input: the canvas takes the pointer by its
 * rectangle, as a box does, where it says INPUT. A canvas with more
 * than one draw is taken to draw over itself, so one inside a group
 * with an opacity is in that group's picture ("Scopes").
 *
 * Under its list's draws a canvas shows the picture of a texture its
 * program draws with a GPU device of its own, when a record gave it one
 * (SCENE_RECORD_NODE_TEXTURE): the whole picture over the whole
 * rectangle, as the program last presented it, and one draw more. */
#define SCENE_NODE_CANVAS 8
/* An indexed glyph run has its usual placements, one cluster byte per placement,
 * then said_size source bytes. A cluster byte is relative to the start of this
 * packet's source in the selectable group's drawing order. It may equal said_size
 * when the cluster's text continues in the next packet. A packet with no placements
 * carries the rest of a long cluster or the original separators between rows. */
struct scene_placement {
    uint32_t id;
    int32_t  x, y; /* baseline origin in 26.6 units from the node's top left */
};
_Static_assert(sizeof(struct scene_placement) == 12, "a positioned glyph");
/* A glyph run may say what is shown there: the last said_size bytes of its
 * payload, after one placement or more, are text in UTF-8. The scene
 * does not draw them. On an unindexed run the inspector's tree gives them
 * (docs/m6.md 6), so that what is on screen can be read as text where the
 * program shaped it. The text is the program's to choose: its own glyphs',
 * or its row's, said by the row's first runs with those after saying
 * nothing, as the UI kit does, so that a row one run can say reads as one
 * line. Unindexed source is quoted by its display. Indexed source is
 * checked UTF-8: offsets are nondecreasing scalar boundaries. A source-only
 * packet names its row_first for a cluster continuation, or zero for bytes
 * omitted between rows. The compositor selects only a group's own indexed
 * descendants; an input target, nested selectable group or cell is separate. A program
 * says of a secret what it shows of it. */

/* A group may blend its picture once with the destination beneath it.
 * NORMAL is ordinary source-over. PLUS_DARKER and PLUS_LIGHTER combine
 * premultiplied linear pixels. Other modes evaluate the W3C blend term
 * on straight, transfer-encoded Display P3. Opacity applies to the source
 * before compositing. A non-normal group needs a picture even for a
 * single draw. The picture limits below apply. Without a picture, or
 * with a backdrop blur inside, it draws normally and logs the fallback. */
#define SCENE_BLEND_NORMAL       0
#define SCENE_BLEND_DARKEN       1
#define SCENE_BLEND_MULTIPLY     2
#define SCENE_BLEND_PLUS_DARKER  3
#define SCENE_BLEND_COLOR_BURN   4
#define SCENE_BLEND_LIGHTEN      5
#define SCENE_BLEND_SCREEN       6
#define SCENE_BLEND_PLUS_LIGHTER 7
#define SCENE_BLEND_COLOR_DODGE  8
#define SCENE_BLEND_OVERLAY      9
#define SCENE_BLEND_SOFT_LIGHT   10
#define SCENE_BLEND_HARD_LIGHT   11
#define SCENE_BLEND_DIFFERENCE   12
#define SCENE_BLEND_EXCLUSION    13
#define SCENE_BLEND_HUE          14
#define SCENE_BLEND_SATURATION   15
#define SCENE_BLEND_COLOR        16
#define SCENE_BLEND_LUMINOSITY   17

/* A box's or a glyph run's paint: what fills it. */
#define SCENE_PAINT_COLOR 0 /* color */
/* A box's. The part of an image resource that source names, drawn over
 * the box: each pixel of the display takes the mean of the image's it
 * covers. */
#define SCENE_PAINT_IMAGE 1
/* What the effect that effect names makes of color, of the four numbers
 * of source, of seed and of the scene's time: a box's with no blur, or
 * that of an outline glyph run. The scene draws it anew at every tick
 * of its display while the node shows and the effect changes with time,
 * and tells the client nothing of that. An effect not of the catalog,
 * and numbers its entry does not take, are refused. */
#define SCENE_PAINT_EFFECT 2
/* A box's with no blur of its own: glass. What the frame has under the
 * box when it is drawn, everything drawn before it, whoever's it is,
 * seen through a Gaussian of source[0] units' standard deviation, 0 to
 * SCENE_BACKDROP_BLUR_MAX, with color over it and the box's border over
 * that, inside the box's shape and clips as any paint is. Past the
 * display's edge its last pixels stand for what is not there, and where
 * the frame has nothing under the box the picture is black, as a
 * display shows it: but for its fade the box is opaque. The
 * compositor makes the picture and no client is given a pixel of it:
 * what is under the box may be another program's. The numbers of source
 * after the first are zero, and with the first zero it is a box of its
 * color. The blur does not move with a put's curve: it is the put's at
 * once. Such a box under a group that has an opacity, or a rounded clip
 * inside two others, changes how that group is drawn ("Scopes"). In a
 * scene that is dimmed (SCENE_NODE_DIM) its color and border are dimmed
 * and its picture is not again: what of the picture is the scene's was
 * dimmed where it was drawn. */
#define SCENE_PAINT_BACKDROP 3

/* The catalog of effects (docs/scene.md 3.7).
 *
 * Bands of light that go from left to right over the display, a wave,
 * of which a shape shows what falls on it. The shape is filled with
 * color at source[2] of its alpha, 0 to 1, and at a band's middle at
 * source[3] of it, in a straight line between over a quarter of a
 * wavelength either side: half of the wave is band. The wave is
 * source[1] units long, 1 to 65,536, and one length of it passes a
 * point in source[0] seconds, 0.125 to 64, to the nearest whole number
 * of the display's ticks and one at least, so that its frames are that
 * many and no more. Where the bands are is the display's and the time's
 * and no shape's own: a band's middle is at x 0 when a period begins by
 * the scene's time, so that every shape of one period, length and seed
 * shows one wave, the rows of a text among them. A seed puts a shape's
 * wave seed / 2^32 of a length on. With source[2] and source[3] the
 * same nothing changes with time. */
#define SCENE_EFFECT_SHIMMER 1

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
/* group: its color's alpha is its opacity (below, "Scopes"). */
#define SCENE_NODE_OPACITY 0x40
#define SCENE_NODE_SELECTABLE \
    0x80 /* group: select text; glyph run: indexed; color box alone: field selection */

/* Scopes. A group shows what is under it inside its clip and at its
 * opacity.
 *
 * A group that clips, w and h both nonzero, clips to its radii too:
 * each is cut to half the shorter side, as a box's, and in a corner the
 * radii cut off the pointer reaches what is behind the group, as a
 * wheel does over a group that scrolls. The radii move with a put's
 * curve, as a box's do. A group that does not clip has none: its radii
 * are zero. A group's scroll bars end short of its round corners.
 *
 * A group that says SCENE_NODE_OPACITY has an opacity, the alpha of its
 * color, whose other three numbers are zero; a group that does not say
 * so has no color. What is under the group, less a SURFACE and what is
 * under that, is shown as one thing at that opacity: a node that covers
 * another under the group covers it as it does at full opacity, and
 * neither shows through the other, as each would were its own color's
 * alpha lowered. A GLYPH_RUN is one thing of these: where two glyphs of
 * one run overlap they show through each other, as they do when the
 * run's own ink has an alpha, unless the group is drawn onto a texture
 * (below), where they do not. The opacity moves with a put's curve, as
 * a color does. It changes nothing of the input: a group at opacity 0
 * takes the pointer as it does at 1.
 *
 * What it costs. The compositor draws what is under a group onto a
 * texture of its own, and that texture in its place, only where the
 * picture needs it: for a group whose opacity is under 1 and not 0, and
 * that is under no group whose opacity is 0, when two of the things
 * under it that draw overlap, or when they are more than 64, which are
 * taken to, what is under a group at 0 there being none of them, nor
 * a group in which nothing shows; and for a group whose rounded
 * clip is inside two others, as it does what a CELL node with radii
 * shows inside two. A visible group with a non-normal blend also
 * gets a picture. Any other group's opacity is multiplied into each
 * thing under it and its rounded clip into each thing's coverage, and
 * a frame with none of these groups has no such texture and
 * no pass for one.
 *
 * The limits are a frame's, for every scene it shows, taken in the
 * order the nodes are drawn: 16 rounded clips for groups, and 8 such
 * textures of 64 MiB together. A group past the clips is drawn with a
 * square clip, and one past the textures with its opacity on each thing
 * under it, or, where its rounded clip is inside two others, cut by
 * those two and by its own rectangle, not its corners, and what is
 * under it by those two and not by the corners of a group it is in
 * there. A group whose rounded clip is inside two others and in which
 * nothing shows takes no texture, and its corners cut the pointer all
 * the same. What a group under one past the textures draws onto a
 * texture of its own is cut on that texture as it was, and the
 * texture by those two alone: a group there whose own rounded clip is
 * inside two, and that is in no other such texture, is not cut by the
 * corners of the two it is inside. The compositor's log says each
 * once. A CELL node's rounded clip is not among the 16, and what its
 * scene draws is inside its corners whatever the frame is short of:
 * one inside two rounded clips that is past the textures, or under a
 * group that is, is cut by its own corners and the nearer of the two,
 * and so is the texture of a group in its scene, by each once, over
 * what cut that group's things as they were drawn onto it. The
 * glyphs of a COLOR_FONT are cut by a rounded clip's rectangle and not
 * by its corners.
 *
 * A box that reads. A box of a BACKDROP paint with a blur reads what the
 * frame has under it, so it is on no group's texture, where it would
 * read that texture and not the frame: a group under which such a box
 * shows has none. Its opacity is multiplied into each thing under it,
 * that box among them, so things under it that overlap show through
 * each other while it is under 1; and where its rounded clip is inside
 * two others it is cut by those two and its own rectangle, as a group
 * past the textures is, which the log says once. The compositor draws
 * a frame with such a box onto a texture of its own and that onto the
 * display, and makes each box's picture in three passes, four from a
 * deviation of 12 pixels: 8 boxes of a frame at most, of all the scenes
 * it shows and in the order they are drawn, a box past them being one
 * of its color, which the log says once: a scene drawn before another
 * can have all 8. A picture is a texel for 1 to 16 pixels a side, more
 * for a wider blur, on two textures of 32 MiB each at most, as wide as
 * the widest picture since a frame with no such box and as tall as the
 * tallest; one that would have them be more is made coarser, and is
 * then blurred no less than its texels are wide. A frame with no such
 * box has none of this and no pass for it. */

/* Motion. A put of a node that is already there moves each thing of it the
 * put changes, by the put's curve: its position, its size, its scroll, its
 * radii, and its two colors, which move premultiplied. Whatever the put
 * leaves as it was goes on as it was going. Time is the display's ticks: a
 * tick's number decides what a frame shows, so a frame that came late skips
 * what it missed and stretches nothing. A put to what is moving starts from
 * where it is, and a spring from how fast it is going too. What has come to
 * rest is at the put's value, to the bit, and a scene at rest draws no
 * frame. A new node, and CURVE_NONE, are there at once, and so is the
 * position of a node a put gives another parent: where it was under the one
 * is no place under the other. A motion carries no number past twice
 * SCENE_UNIT_MAX: it is held there. A group clips while neither of its
 * sizes is zero, so one that a motion takes to nothing clips nothing from
 * the tick its size is there, and shows what is in it whole. A group that
 * closes and is to go (SCENE_NODE_EXIT) goes at that tick when its size is
 * the last of its motions to rest.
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
 * a width not below zero. For drawing, each edge of a box goes to the
 * nearest device pixel on the display, after the parent's position and
 * scroll. GROUP, CELL and CANVAS draw clips use the same rounded edges.
 * Text's first baseline origin goes to the nearest pixel, its
 * other glyphs moved by exactly the same amount. For a glyph run the
 * first placement of row_first gives that origin. It names a glyph run
 * of the same parent in this scene, or the run uses its own placement.
 * Ties go toward increasing display coordinates. The tree and hit
 * testing keep the positions in units.
 *
 * Wire colors are straight, linear-light extended Display P3. Four binary16
 * words in RGBA memory order give 0xAAAABBBBGGGGRRRR on little endian.
 * RGB must be finite. 1.0 is SDR white, values above it use EDR headroom,
 * and negative values extend the gamut. Alpha clamps to [0, 1], with NaN
 * treated as transparent. The same rules apply to RGBA16Float images.
 *
 * A field that a node's kind does not name below is zero, as a number: a
 * binary32's negative zero is zero. */
struct scene_node {        /* 192 bytes, then text_size bytes: glyph run payload */
                           /* and the said_size bytes they say */
    uint32_t id;           /* 1..SCENE_NODE_MAX, the client's choice; 0 is the root */
    uint32_t parent;       /* 0 the root, or a node of this client */
    uint32_t kind;         /* SCENE_NODE_* */
    uint32_t order;        /* among siblings, lowest first; ties by id */
    float    x, y;         /* from the parent's origin and scroll */
    float    w, h;         /* group: the clip when both are nonzero; box, outline: size; */
                           /* glyph run: bounds; cell: the tile; surface: what is kept */
                           /* on the display */
    float    radii[4];     /* box, cell, group: the corners' radii, from the top left clockwise */
    uint64_t color;        /* box: a COLOR paint's fill; outline, glyph run: the ink; */
                           /* group: with SCENE_NODE_OPACITY, its opacity as the alpha */
    uint64_t border_color; /* box: its border's */
    float    border;       /* box: the border's width; 0 for none */
    uint32_t paint;        /* box, glyph run: SCENE_PAINT_* */
    float    source[4];    /* IMAGE paint: the part of the image drawn, x, y, w, h */
                           /* in its pixels; EFFECT paint: the effect's numbers; */
                           /* BACKDROP paint: the blur's deviation, then zeros */
    float    scroll_x, scroll_y;   /* group: added to every child's position */
    float    content_w, content_h; /* SCROLL: the content's size */
    float    em;                   /* glyph run: the em's size in units, 1..256 */
    uint32_t weight; /* glyph run: the outline face's F2DOT14 weight + 16384; 0 for a color font */
    uint32_t flags;  /* SCENE_NODE_*, or 0 */
    uint32_t curve;  /* SCENE_CURVE_* */
    uint32_t duration_ms;  /* with a curve: how long the motion takes; else zero */
    uint32_t text_size;    /* GLYPH_RUN payload bytes, 0..SCENE_TEXT_MAX */
    uint32_t cell;         /* CELL: the cell whose client it shows */
    uint8_t  resource[32]; /* IMAGE paint, outline or glyph run: the hash; else zero */
    float    bounce;       /* CURVE_SPRING: -SCENE_BOUNCE_MAX to SCENE_BOUNCE_MAX; else zero */
    uint32_t said_size;    /* glyph run: the payload's last bytes, the UTF-8 it shows; else zero */
    float    blur;         /* box, COLOR paint, no border: its Gaussian's standard deviation; */
                           /* 0 for a box with an edge */
    uint32_t effect;       /* EFFECT paint: SCENE_EFFECT_*; else zero */
    uint32_t seed;         /* EFFECT paint: what its effect makes of it; else zero */
    uint32_t row_first; /* glyph run: first node id, or first list draw offset + 1; 0 for itself */
    uint32_t blend;     /* group: SCENE_BLEND_*, else zero */
};

/* ---- The tree for the inspector (docs/m6.md 6) ----------------------------
 * The compositor writes its whole scene into the first SCENE_PICTURE bytes
 * of the tree object init gave it, after every composite but one that
 * only an effect's time made another frame, which the tree has nothing
 * of: the header, count records, and the frame number once more right
 * after the last record. A reader takes the header, the records and
 * that trailer; the same frame at both ends is a whole snapshot, else it
 * reads again.
 * While a write is under way the header's frame is 0 and the rest of the
 * header is the last whole tree's, written again just before the frame:
 * a header all zero, as init clears it, is a tree not written yet.
 * Positions are on the display, as the frame drew them: a node's origin
 * after its tile, its ancestors and their scrolls, and its motion. A
 * canvas is one record, its rectangle: its draws are not in the tree. */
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
    uint32_t focus_cell, focus_node; /* where keys go */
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
    uint32_t depth; /* 0 for a child of the client's root */
    float    scroll_x,
        scroll_y; /* GROUP: its scroll as the frame drew it, the wheel's and the motion's */
    uint32_t bar; /* 0: a client's node. 1, 2: the scene's own, a part of the scrollbar
                   * of the group node.id along y, x: a BOX as the scene drew it */
    struct scene_node node; /* as the client put it; payload: text_size bytes in text */
    uint8_t           text[SCENE_TEXT_MAX];
    uint64_t          incarnation; /* dynamic CLIENT from init, zero for a boot client */
};

/* ---- The picture (docs/m7.md 7) ------------------------------------------
 * On a window's WebGPU surface the compositor presents nothing on the
 * Display, so the inspector's shot finds the desktop here, in the tree
 * object after the tree: when the scene comes to rest after a frame, the
 * compositor draws it once more, a pixel a unit of the display, and
 * reads it back into the rows, h of them, pitch bytes apart, w * 8 of
 * each the pixels: premultiplied RGBA16Float, linear extended Display P3.
 * An effect that changes with time has a frame at every tick while it
 * shows: the scene rests then when nothing else changes, and its picture
 * is one of those frames, the effect as it was at it. Its
 * frame is the frame it is a picture of, the tree's numbering, and is 0
 * while the rows are written. A tree written among an effect's frames
 * for what changed no pixel, the present of a client the home does not
 * show, gives a picture taken since the last change of a pixel its
 * frame: the picture is of that frame too, but for the effect's time.
 * Until that picture is taken the tree is ahead, as after any change.
 * A nonzero w with frame 0 means a picture is pending. The compositor
 * publishes that state before presenting offscreen. A reader takes
 * the header, the rows it wants and the frame once more: the same frame
 * both times is a whole picture. Without a window the compositor writes
 * it after every frame when there is a tree; at unit scale it reads the
 * same texture used to present that frame. An oversized picture has w = 0. */
#define SCENE_PICTURE      SYS_U64(0x400000) /* the header: after the tree's 4 MiB */
#define SCENE_PICTURE_ROWS (SCENE_PICTURE + SYS_PAGE_SIZE)
#define SCENE_PICTURE_MAX  (SYS_TREE_SIZE - SCENE_PICTURE_ROWS) /* the rows' bytes at most */

struct scene_picture { /* 32 bytes */
    uint64_t frame;    /* the frame it is a picture of, or a later one of the same */
                       /* pixels but an effect's; 0 while the rows are written   */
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

#define SCENE_RECORD_NODE_PUT     1 /* a struct scene_node and its payload */
#define SCENE_RECORD_NODE_DELETE  2 /* a uint32_t id: the node and its subtree go */
#define SCENE_RECORD_PAD          3 /* nothing: fills the ring to its end */
#define SCENE_RECORD_NODE_STATE   4 /* a struct scene_state: how a node looks in a state */
#define SCENE_RECORD_NODE_LIST    5 /* a struct scene_list and its draws: what a canvas shows */
#define SCENE_RECORD_NODE_TEXTURE 6 /* a struct scene_texture: the texture a canvas shows */

/* States. A node that takes input is hovered while the pointer is on it,
 * and pressed while a button that went down on it is held; while one is
 * held, the node it went down on is the one hovered, wherever the
 * pointer is, and no other is. The node, and what is under it, may each
 * say how they look then: a state's record names the fields it has in
 * place of the node's own, and the scene shows those while the state
 * lasts, pressed before hovered. When the pointer or a button changes
 * a node's state it goes from one look to the other by the node's own
 * curve (Motion), an image's source at once, and the client is told
 * nothing of it. A group that says SCENE_NODE_STATES is
 * hovered while the pointer is on a node in it, however deep, and
 * pressed while a button holds one, and everything under it, down to
 * the next such group, shows the group's states: a button's label
 * beside its box. A node under no such group shows its own. A node is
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
 * a put of it as another kind, takes both. */
#define SCENE_STATE_HOVER 1
#define SCENE_STATE_PRESS 2
/* What a state has in place of the node's own. */
#define SCENE_STATE_COLOR  0x1 /* color */
#define SCENE_STATE_SOURCE 0x2 /* an IMAGE paint's source */

struct scene_state {    /* 40 bytes */
    uint32_t id;        /* the node, which is there */
    uint32_t state;     /* SCENE_STATE_HOVER or SCENE_STATE_PRESS */
    uint32_t fields;    /* SCENE_STATE_COLOR, SCENE_STATE_SOURCE: which follow; 0 for none */
    uint32_t reserved;  /* zero */
    uint64_t color;     /* as a node's */
    float    source[4]; /* as a node's */
};

/* Display lists. A list is draws alone, in order: what a node is without
 * an id, a parent, an order and a motion (docs/scene.md 3.2). Each is
 * a struct scene_node and the text_size bytes after it, the two padded
 * to 16, so a draw is at a multiple of 16 from the list's start. A draw
 * is a BOX or a GLYPH_RUN of a stock face, of a COLOR paint each (a
 * run that is a node may be of an EFFECT paint, a run's draw not), with
 * the fields a node of its kind has and those it may carry: its x, y
 * are from the canvas's origin, and its id, parent, order, flags, curve
 * and duration_ms are zero, as every field its kind does not name is.
 * A run is placements alone: its said_size is zero, a draw being in no
 * record of the tree. Its row_first names its line's first glyph draw
 * by its byte offset in this list plus one. A draw starts a new line
 * unless it names the current line's first draw. Zero always starts a
 * line. A box leaves the current line alone. The compositor keeps a
 * copy: the record's bytes are the client's again once it has read
 * them. An empty list, size 0, is no draws. A canvas's delete, or a
 * put of it as another kind, takes its list.
 *
 * A list that is refused leaves the canvas the list it had. The reason
 * is ID for a list of no node; KIND for a node that is no canvas, and
 * for a draw that is no box and no glyph run, or of a paint that is no
 * COLOR; TEXT for
 * a list past SCENE_LIST_MAX, one that is no whole number of draws, or
 * a run that says something; FULL for one that takes the client's lists
 * past SCENE_LISTS_SIZE; and what a node of a draw's fields would be
 * refused with. */
struct scene_list { /* 8 bytes, then size bytes of draws */
    uint32_t id;    /* the node, which is there and a CANVAS */
    uint32_t size;  /* the draws' bytes: 0..SCENE_LIST_MAX, a whole number of draws */
};

/* A canvas's texture. The client has a GPU stream of its own
 * (SCENE_MSG_GPU) and with it a texture that it shares (cell/gpu.h,
 * GPU_SHARE, from 0) and presents when its picture is drawn
 * (GPU_PRESENT). The record names that texture by the handle the client
 * reserved for it and says its size, and the compositor makes a texture
 * of its own device that shows it, which the host passes each presented
 * picture to. A picture's colors are as the compositor's own: linear
 * extended Display P3, multiplied by their alpha. The canvas shows no
 * picture until one is presented after the record, or was before it.
 * The node keeps its texture as it keeps its list, through a put that
 * moves or sizes it, and loses it at its delete, at a put as another
 * kind, and at the next such record, which may name the same texture
 * again. A frame is drawn for each picture that comes, whether or not
 * the client presents its scene, and tells a client that asked
 * (SCENE_MSG_NEXT).
 *
 * The compositor takes the client's word for the handle and the size:
 * a handle that is no shared texture of the client's stream, or of
 * another size, shows nothing and is not refused, since only the host
 * knows. A record is refused with ID for no node; KIND for a node that
 * is no canvas; RESOURCE for a client the compositor vouched for no
 * stream of (a client that was vouched for and given none is not
 * refused, and shows nothing); NUMBER for a side of 0 or past
 * SCENE_IMAGE_SIDE_MAX; and FULL for a canvas more than
 * SCENE_TEXTURES_MAX with a texture, or pixels that take the client's
 * past SCENE_TEXTURE_SIZE_MAX, the canvas keeping what it had. */
struct scene_texture {   /* 20 bytes */
    uint32_t id;         /* the node, which is there and a CANVAS */
    uint32_t texture_id; /* the handle of the client's shared texture */
    uint32_t texture_generation;
    uint32_t w, h; /* its size in pixels, neither 0 */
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
/* A side of an image, at most; the size caps the area. 8192
 * is the largest side of a texture a WebGPU device has by default, and
 * the compositor makes a texture of each resource (docs/m7.md 7). */
#define SCENE_IMAGE_SIDE_MAX 8192

#define SCENE_FORMAT_RGBA8   1 /* straight Display P3, sRGB transfer curve */
#define SCENE_FORMAT_RGBA16F 2 /* straight linear extended Display P3, finite RGB */

struct scene_resource { /* in the RESOURCE message; the bytes are in the object */
    uint32_t kind;      /* SCENE_RESOURCE_* */
    uint32_t w, h;      /* image or outline dimensions */
    uint32_t format;    /* SCENE_FORMAT_* */
    uint64_t size;      /* the bytes, from the object's start */
    uint8_t  hash[32];  /* SHA-256 of the bytes: the name nodes use */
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
/* Client to compositor: the resource whose hash resource.hash is, which
 * the client sent, is the client's no more. A resource is its bytes: a
 * RESOURCE of a hash the client holds is the one it holds, and one
 * RELEASE lets it go however often it was sent. A record of the
 * client's that names it and is read after the RELEASE, which is at the
 * client's next PRESENT for every record not read by then, is refused
 * as naming one the client did not send. The client may send it again,
 * which makes it the client's as before. The compositor keeps it for
 * the nodes of the client's that name it already, one that is going out
 * by a motion among them, and it counts against the client's room
 * (SCENE_RESOURCE_MAX, SCENE_RESOURCE_SIZE_MAX) until the compositor
 * finds no such node. It looks at the RELEASE and at each PRESENT of
 * the client's after, and at no other time: a resource whose last node
 * went out by a motion is held until the client's next PRESENT. So a
 * client that shows a new image in an old one's place sends the new,
 * puts the node with its name, and lets the old go, in any order before
 * its PRESENT. Both are the client's until that PRESENT, so the two
 * together fit its room: an image of more than half of
 * SCENE_RESOURCE_SIZE_MAX is let go, and a frame without it presented,
 * before the next is sent. A hash the client did not send, or has let
 * go, is refused (SCENE_REFUSED_RESOURCE, SCENE_REASON_RESOURCE). A
 * resource the client never lets go is held until its cell is gone. */
#define SCENE_MSG_RELEASE 13
/* Client to compositor: a GPU stream of the client's own, please, with
 * which it draws what it sends as an image (docs/m7.md 4). The message
 * brings the SEND end of a Channel in its reply slot, and the answer
 * comes there, a struct gpu_grant (cell/gpu.h), and never among the
 * compositor's messages: with the client's end of a Channel to the gpu
 * cell, on which it is a client of that cell as any; or with the reason
 * there is none. The compositor does not make the stream and never holds
 * it. It vouches for the client to the gpu cell (GPU_NOTE_MINT), which
 * answers the client; or it answers itself, with GPU_GONE_NO_SERVICE,
 * when it has no gpu cell to ask or the client asked before: a client
 * has one stream in its life, so that the gpu cell's places
 * (GPU_STREAMS_MAX) are not one client's to take. Neither answer waits
 * for the client: the gpu cell's pends on the Channel until it is taken,
 * and the compositor's is lost unless it can be taken at once, as by a
 * client that stands on its end or has a credit out there, or by a
 * Channel with room. A GPU with no reply slot is dropped with a line. A
 * client that ends closes its stream. */
#define SCENE_MSG_GPU         14
#define SCENE_MSG_COMPOSITION 15 /* compositor to focused client: mark, decide, or cancel */
#define SCENE_MSG_CARET       16 /* focused client to compositor: input kind and local caret box */

/* What a client sends the compositor, each kind in one layout, so that a
 * compositor in the language receives them as one record (docs/lang.md 3,
 * "Messages are flat"): RING with the ring's object, READ, in the slot;
 * RESOURCE with the resource, and the object that holds its bytes, READ,
 * in the slot; RELEASE with the resource's hash in resource.hash and the
 * rest of it zero; PRESENT, NEXT and the INFO request with the kind alone; KEYS,
 * the home's alone (SCENE_CLIENT_HOME), with the cell whose client the
 * keys go to from then on, as a press there would give them, or
 * SCENE_KEYS_HOME for the home: one whose client is not there yet has
 * them when it comes, unless a press gave them elsewhere first, and one
 * the home does not show hears none until it is shown; GPU with the
 * Channel its answer goes on, SEND, in the reply slot. The rest is
 * zero. */
#define SCENE_KEYS_HOME    0xFFFFFFFF
#define SCENE_NO_INPUT     0u
#define SCENE_TEXT_INPUT   1u
#define SCENE_MULTI_INPUT  2u
#define SCENE_SECRET_INPUT 3u
struct scene_caret {
    uint32_t node, generation, field;
    float    x, y, w, h; /* local to node, in scene units */
};

struct scene_msg_client {
    uint32_t              kind;
    uint32_t              cell;     /* KEYS */
    struct scene_resource resource; /* RESOURCE; RELEASE, its hash */
    struct sys_cap_slot   object;   /* RING, RESOURCE: the object, tagged */
    struct sys_cap_slot   reply;    /* GPU: the Channel the answer goes on, SEND, tagged */
    struct scene_caret    caret;    /* CARET: the currently focused field */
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
    uint64_t time_ns;      /* Bedrock's time of the record */
};

#define SCENE_MOD_SHIFT 1 /* held, as the compositor counts them from the keys */
#define SCENE_MOD_CTRL  2
#define SCENE_MOD_ALT   4
#define SCENE_MOD_META  8

struct scene_msg_key {     /* 72 bytes */
    uint32_t kind;         /* SCENE_MSG_KEY */
    uint32_t node;         /* the focus */
    uint32_t code;         /* the kernel's KEY_* */
    uint32_t value;        /* 1 down, 0 up, 2 repeat */
    uint32_t modifiers;    /* SCENE_MOD_* */
    uint32_t paste_ticket; /* native clipboard ticket, delivered to the focus with its key */
    uint64_t time_ns;
    uint32_t logical; /* same layout character or named key as in sys_input */
    uint32_t text_size;
    uint8_t  text[SYS_KEY_TEXT_MAX];
};

/* The native input method sees only the caret box and its own composition.
 * node and generation identify the field that accepted this composition.
 * start and end select UTF-8 byte boundaries in text. before counts whole
 * graphemes to replace before a collapsed caret. The message fits one value. */
#define SCENE_MARK_TEXT_MAX 192u
#define SCENE_MARK          0u
#define SCENE_DECIDE        1u
#define SCENE_CANCEL_MARK   2u
struct scene_msg_composition {
    uint32_t kind, node, generation, action;
    uint32_t start, end, before, text_size;
    uint8_t  text[SCENE_MARK_TEXT_MAX];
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

#define SCENE_REFUSED_RECORD   1 /* seq names the record; reason the field */
#define SCENE_REFUSED_RESOURCE 2 /* seq is 0; a RESOURCE or a RELEASE, and nothing says which */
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

#define SCENE_REASON_ID     1   /* id 0, or past SCENE_NODE_MAX */
#define SCENE_REASON_PARENT 2   /* not a node of the client, a cycle, too deep, a CELL node, */
                                /* or a CELL node over children                          */
#define SCENE_REASON_KIND 3     /* an unknown kind, flag, paint or curve; a field set that the */
                                /* node's kind does not name                             */
#define SCENE_REASON_RESOURCE 4 /* a hash this client did not send or has let go, or of the */
                                /* wrong kind; a texture of a client with no GPU stream    */
#define SCENE_REASON_TEXT 5   /* text past SCENE_TEXT_MAX, or a size that does not fit the record */
                              /* or, for a list, SCENE_LIST_MAX and a whole number of draws    */
#define SCENE_REASON_HASH 6   /* the resource's bytes do not hash to its name */
#define SCENE_REASON_FULL 7   /* no room for one more resource, or for its bytes (SIZE_MAX); a */
                              /* surface more than SCENE_SURFACES_MAX; a list that takes the  */
                              /* client's past SCENE_LISTS_SIZE; a texture more than         */
                              /* SCENE_TEXTURES_MAX or past SCENE_TEXTURE_SIZE_MAX           */
#define SCENE_REASON_SOURCE 8 /* an IMAGE paint's source is empty or outside the image; a glyph */
                              /* run's em, weight or a glyph of it is not the font's; an    */
                              /* EFFECT paint's effect is not of the catalog, its source is */
                              /* not numbers its effect takes, or it is on a color font's run */
#define SCENE_REASON_CELL 9   /* a CELL node from a client that is no home, of the home's own */
                              /* cell, or of a cell another node of the home's shows   */
#define SCENE_REASON_COLOR  10 /* non-finite RGB in a node or image */
#define SCENE_REASON_NUMBER 11 /* a position or size that is not finite or is past       */
                               /* SCENE_UNIT_MAX; a size, radius or width below zero; a  */
                               /* texture's side of 0 or past SCENE_IMAGE_SIDE_MAX       */

/* ---- The client library (cell/scene.c) ------------------------------------- */

/* What the compositor sends back, as cell_scene_event hands it over. */
union scene_reply {
    uint32_t kind; /* SCENE_MSG_FRAME, _REFUSED, _POINTER, _KEY, _SCROLLED, _ENDED, or, */
                   /* to a client that follows its tile's size, an unasked _INFO     */
    struct scene_msg_info        info;
    struct scene_msg_frame       frame;
    struct scene_msg_refused     refused;
    struct scene_msg_pointer     pointer;
    struct scene_msg_key         key;
    struct scene_msg_composition composition;
    struct scene_msg_scrolled    scrolled;
    struct scene_msg_ended       ended;
};

/* cell_scene_open, once, with the boot info: the ring made and sent, the
 * root's size and the period asked and put in info; 0, or SYS_E_INVALID
 * when the cell has no Channel to a compositor. cell_node_put: the record,
 * with text_size payload bytes following it in RAM for GLYPH_RUN, into
 * the ring; its sequence number, or SYS_E_FULL when the ring is full,
 * which a present and a wait for its frame cure. cell_node_delete: the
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

_Static_assert(sizeof(struct scene_node) == 192, "a node record is 192 bytes");
_Static_assert(offsetof(struct scene_node, blur) == 172, "a node's blur is at 172");
_Static_assert(offsetof(struct scene_node, effect) == 176, "a node's effect is at 176");
_Static_assert(sizeof(struct scene_ring) == 64, "the ring header is 64 bytes");
_Static_assert(sizeof(struct scene_record) == 16, "a record header is 16 bytes");
_Static_assert(sizeof(struct scene_list) == 8, "a list's header is 8 bytes");
_Static_assert(sizeof(struct scene_texture) == 20, "a canvas's texture is 20 bytes");
_Static_assert(sizeof(struct scene_state) == 40, "a state is 40 bytes");
_Static_assert(sizeof(struct scene_resource) == 56, "a resource is 56 bytes");
_Static_assert(
    sizeof(struct scene_msg_client) == 128 && offsetof(struct scene_msg_client, object) == 64
        && offsetof(struct scene_msg_client, reply) == 80
        && offsetof(struct scene_msg_client, caret) == 96,
    "client message keeps its object and reply slots before the caret");
_Static_assert(sizeof(struct scene_msg_frame) == 48, "a frame message is 48 bytes");
_Static_assert(sizeof(struct scene_msg_pointer) == 40, "a pointer message is 40 bytes");
_Static_assert(sizeof(struct scene_msg_key) == 72, "a key message is 72 bytes");
_Static_assert(sizeof(struct scene_msg_composition) == 224, "a composition fits one message");
_Static_assert(sizeof(struct scene_caret) == 28, "a caret description is 28 bytes");
_Static_assert(sizeof(struct scene_msg_scrolled) == 16, "a scrolled message is 16 bytes");
_Static_assert(sizeof(struct scene_msg_ended) == 8, "an ended message is 8 bytes");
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
