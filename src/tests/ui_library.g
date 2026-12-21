-- tests.ui_library: the client library's own rules (docs/scene.md 3.11)
-- with no compositor: each description's records are read as the kit
-- sends them, and the messages a compositor would send are handed to it.
--   ./run.sh incognito=1 _build/tests/ui_library.g.bin
-- run: ui_library: shares of 600 within a minimum and a maximum are 120, 184 and 280, a share of at most 320 is in the middle, and two maximums leave the third 280 whichever comes first
-- run: ui_library: a list of 10000 rows described 25, then 19 at its own height, 27 around row 1000, none for a scroll of two rows, and row 5000 brought into view through a description again
-- run: ui_library: the list's 27 rows of 10000 described, laid out and compared in <n> us
-- run: ui_library: a kept block was described once in five descriptions, once more for a new version, and at each while the pointer was on its press, which watches it
-- run: ui_library: a box came in by two puts, moved with what is in it by one, went out by one put with EXIT and no delete, and its id's next node was put and deleted first
-- run: ui_library: a box that moves and scrolls keeps its own box out of what scrolls, and with no height sends nothing the scene refuses
-- run: ui_library: a cell's picture in a box that went out went at once, and after other nodes took its ids the scene holds the kit's <n> nodes and no other
-- run: ui: more than 65536 bytes of text in a description: the rest is cut
-- run: ui_library: a kept block kept a cut line's dots and its box's paint, described its list again when the window grew, and gave its field the keys
-- run: ui: more than 65536 bytes of text in a description: the rest is cut
-- run: ui: more than 4096 elements in a description: the last 4 are not shown
-- run: ui: 71 nodes of the description are not shown: the compositor holds 4096 a client
-- run: ui_library: a kept block was described again after a description that cut its text and one that left elements of it out, and its list asked for rows after one whose nodes the scene did not all hold and one that gave it no height
-- run: ui: a list of more than 16777216 units: its last 300950 rows are not shown
-- run: ui_library: a row asked into view in a new list is in view, a list scrolled past its rows describes the 10 it has, and a list of a million rows stops where the scene's numbers do
-- run: ui_library: a press's looks went as four states' records after its nodes, then none, then the one that changed and one taken back
-- run: ui: more than 4096 elements in a description: the last 1 are not shown
-- run: ui_library: a look named in a kept block keeps its press a group, 1200 nodes have looks, a look after a text that was lost is no one's, a box with no fill has its look and one in no press none, and a press in a press is the group its own looks make it, and a look after a kept block is its last text's, kept or not, and at a description's start no one's
-- run: ui: more than 65536 bytes of text in a description: the rest is cut
-- run: ui_library: 4000 label edits kept bounded storage, kept text shared identical lines across keys, and a hash collision kept each text its own run
-- run: ui_library: a menu was a surface under its anchor that took no room in its column, its top corners square as asked, its shadow a blurred box of that shape behind it, a menu in it beside its row; one the compositor ended went with its nodes and its open, a kept block that held it described anew; and a clip did not cut its own box's shadow
-- run: ui: more than 4 menus in a description: the last 1 are not shown
-- run: ui: more than 4 menus in a description: the last 1 are not shown
-- run: ui: more than 128 button presses, releases and keys wait for a description: the rest are lost
-- run: ui_library: five menus at once and five deep were four surfaces, three deep under an anchor whose key changed went before the three that came, a menu under a box that scrolls hung from the box's place and one in a menu that scrolls from that menu's surface, one ended while a description was sent was closed by the next and one ended while its own close was sent closed nothing, one under a box that went out by a motion went at once with the menu and the cell's picture in it by one delete, and a click after a menu's end opened it anew where one before it was its row's, an end that came behind 127 waiting inputs and a button down closed its menu and left the button's release its slot, as four keys after it did, which were lost, a sweep before the puts deleted a group over a node that stays, which was first put under the root and was not made anew, with a delete of its own for what went under it, and a menu that became a plain box of its key gave up its surface before a fifth menu's was put
-- run: ui: 2 nodes of the description are not shown: the compositor holds 4096 a client
-- run: ui_library: with every id taken a box that went out by a motion over a box that stays left that box and what is in it in the scene, though its id went to a new node, a box that began to scroll and to move two nodes past the ids showed all but two, and under a group that went before the puts a press's look was taken back and a box that follows its tail stayed where it was scrolled to
-- run: ui: more than 4 menus in a description: the last 1 are not shown
-- run: ui_library: with every id taken and four menus open, a fifth described before them was the one not shown, and no fifth surface was put; at the next description the last was
-- run: ui_library: a box that fades had a group of its own whose alpha is what is left, over its box and what is in it, and one that does not had none; a clip had its box's corners and a scroll's its, each under the group that fades, the box's own beside it; a press with a look that fades said both on one group; another fade was one put; and a fade that went to nothing took its group and put what was under it where the group was
-- run: ui_library: a box's own group was one node and its clip another under it: a clip with no fill had its corners under the group that fades, a cell's picture that fades was under no clip of its corners, a clip moved by its box's curve to a new size and a scroll group by none, a press that clips or scrolls said its states on its own group, what is in a box that fades and clips, in one that moves and scrolls and in a press that scrolls was two levels down, and a fill, a clip or a border given to a box that comes in, or taken, left its own group as it was, the clip put once where the box is, as a scroll group it was given was; and a clip and a scroll group that came with a new box were each put once where the box is, with nowhere to go out to, while the box's own group came in from where its box says
-- run: ui_library: in a shimmer's block each row of a text and each box's fill was the scene's shimmer with the kit's numbers, after a block in it too, and a shadow, a group that fades and what is outside the block were not; the block taken away and put back was one put a node and no delete, a kept block's box of the same version among them, described once more at each and kept between
-- run: ui_library: an image of the program's was a box of the image paint with its name and the whole of it for a source, at the size described, in each place that drew it; described again nothing was sent, and with another image each box was put again; and its box lifted from under a group that went was put there bare, with no name of the image it had shown, and by its own put after with the one it shows
-- run: ui: more than 4 canvases that show a texture in a description: the last 1 are not shown
-- run: ui_library: a canvas that shows a texture was a canvas's node and a record of its texture, nothing when described again and a record alone for another texture; four in a box that went out by a motion, one of them in a menu, went at once, a canvas of draws beside them did not, and the scene took the four that came in their place; a fifth was not shown, and the scene showed none when the four had gone

-- What waits, in mode 44: a line, a paragraph of several rows, a box
-- with a shadow and a border and a box in it, a box that fades, a box
-- in a shimmer's block of its own, which waits whatever is around it,
-- and one after that block, and a kept block of one version with a box
-- in it.
fn waits = {
  use std.ui
  ui.text "waits here" INK
  ui.box { w = 60 } { ui.para "one two three four five six seven" INK }
  ui.box { w = 40, h = 20, color = 91, radius = 4, spread = 1, shadowx = 0.5, shadowy = 1, shadow = 10.5, shadowcolor = 92, border = 0.5, bordercolor = 93 } {
    ui.rect { w = 5, h = 5, color = 94 }
  }
  ui.box { w = 40, h = 20, color = 95, fade = 0.5 } { }
  ui.shimmer { ui.rect { w = 5, h = 5, color = 97 } }
  ui.rect { w = 5, h = 5, color = 98 }
  ui.memo 4400 1 { } {
    keptruns = keptruns + 1
    ui.rect { w = 5, h = 5, color = 89 }
  }
}

-- How many times the kept block of waits was described.
global keptruns int = 0

-- Whether n's paint is the kit's shimmer: the catalog's entry with the
-- kit's numbers and no seed.
fn shimmered n std.scene.Node -> bool = n.paint == std.scene.EffectPaint && n.effect == std.scene.EFFECT_SHIMMER && n.seed == 0 && n.source[0] == std.ui.SHIMMER_PERIOD && n.source[1] == std.ui.SHIMMER_WAVE && n.source[2] == std.ui.SHIMMER_LOW && n.source[3] == 1

-- Whether n's paint is a color, with nothing of an effect.
fn unlit n std.scene.Node -> bool = n.paint == std.scene.ColorPaint && n.effect == 0 && n.seed == 0 && n.source[0] == 0 && n.source[1] == 0 && n.source[2] == 0 && n.source[3] == 0

-- How many glyph runs the last description put, how many of those
-- shimmer, and how many records it deleted a node with.
fn runsput -> int, int, int = {
  var runs = 0
  var wave = 0
  var gone = 0
  for i in 0..count {
    if records[i].remove then gone = gone + 1 else if records[i].n.kind == std.scene.GlyphRun then {
      runs = runs + 1
      if shimmered records[i].n then wave = wave + 1 else if !unlit records[i].n then panic "ui_library: FAILED: a glyph run is neither a color's nor the kit's shimmer\n"
    }
  }
  runs, wave, gone
}

fn shimmers = {
  mode = 44
  lit = true
  frame ()
  let runs, wave, _ = runsput ()
  if runs < 5 || wave != runs - 1 then {
    print "ui_library: of " runs " glyph runs put " wave " shimmer\n"
    panic "ui_library: FAILED: not every glyph run but one, of five or more, shimmers\n"
  }
  assert shimmered (colored 91) && shimmered (colored 94) && shimmered (colored 95) && unlit (colored 92) && unlit (colored 96)
  assert shimmered (colored 97) && shimmered (colored 98) && shimmered (colored 89)
  let shade = colored 92
  let face = colored 91
  assert shade.blur == 10.5 && shade.x == face.x - 0.5 && shade.y == face.y
  assert shade.w == 42 && shade.h == 22 && shade.radii[0] == 5
  assert face.border == 0.5 && face.bordercolor == 93
  let over = grouped (colored 95).parent
  assert over.paint == std.scene.ColorPaint && over.effect == 0 && over.source[0] == 0
  let first = keptruns
  frame ()
  assert count == 0 && keptruns == first
  lit = false
  frame ()
  let plainruns, none, left = runsput ()
  assert count == runs - 1 + 5 && plainruns == runs - 1 && none == 0 && left == 0 && keptruns == first + 1
  assert unlit (colored 91) && unlit (colored 94) && unlit (colored 95) && (colored 91).border == 0.5
  assert unlit (colored 98) && unlit (colored 89)
  frame ()
  assert count == 0 && keptruns == first + 1
  lit = true
  frame ()
  let again, back, lost = runsput ()
  assert count == runs - 1 + 5 && again == runs - 1 && back == again && lost == 0 && keptruns == first + 2
  assert shimmered (colored 91) && shimmered (colored 94) && shimmered (colored 95) && shimmered (colored 89)
  print "ui_library: in a shimmer's block each row of a text and each box's fill was the scene's shimmer with the kit's numbers, after a block in it too, and a shadow, a group that fades and what is outside the block were not; the block taken away and put back was one put a node and no delete, a kept block's box of the same version among them, described once more at each and kept between\n"
}

-- The image mode 45 shows.
global shot std.ui.image.Image

-- The first of the textures mode 47 shows.
global firstdrawn int = 0

-- Texture i of mode 47, as a program that drew it would name it: a
-- handle of its GPU stream, the handle's generation and a size. No
-- device made it. The kit and the scene pass the name on and no more.
fn drawn i int -> std.wgpu.shared.Shared = std.wgpu.shared.Shared { texture = std.wgpu.Texture { id = u32 (100 + i) }, gen = 1, width = 64, height = 32 }

-- Which textures scene 0 shows: bit i for texture i of drawn, each
-- with the generation and the size drawn gave it.
fn showing -> u32 = {
  var which = u32 0
  for s in 0..std.scene.TEXTURES {
    use std.scene.store
    if !store.showing[s].used then continue
    assert store.showing[s].gen == 1 && store.showing[s].w == 64 && store.showing[s].h == 32
    which = which | u32 1 << store.showing[s].id - 100
  }
  which
}

-- A canvas that shows a texture (std.ui.image.show) is a canvas's node
-- and a record of its texture after it: described again nothing is
-- sent, and another texture is a record alone. Four in a box that goes
-- out by a motion, one of them in a menu, go at once: each is one of
-- the scene's four for as long as the scene has it, and the
-- description that has them no more shows four others, which the
-- scene must take (frame). The three in the box have a delete each
-- before the box's put, and the one in the menu goes with the menu's
-- surface and has none, which the scene would refuse. A canvas of
-- draws in the box (std.ui.canvas) has none either: it shows no
-- texture, and goes out with the box. A fifth in a description is not
-- shown, and when the four go the scene shows none.
fn shows = {
  use std.ui
  mode = 47
  shown = true
  menuopen = true
  firstdrawn = 0
  frame ()
  assert ui.ntextureouts == 4 && showing () == 0xF
  frame ()
  assert count == 0 && ui.ntextureouts == 0
  firstdrawn = 4
  frame ()
  assert count == 0 && ui.ntextureouts == 4 && showing () == 0xF0
  shown = false
  crowd = 4
  firstdrawn = 8
  frame ()
  var canvases = 0
  var surfaces = 0
  var exits = 0
  var came = 0
  for i in 0..count {
    let n = records[i].n
    if records[i].remove && n.kind == std.scene.Canvas then {
      assert exits == 0
      canvases = canvases + 1
    }
    if records[i].remove && n.kind == std.scene.Surface then surfaces = surfaces + 1
    if !records[i].remove && n.flags & std.scene.NODE_EXIT != 0 then exits = exits + 1
    if !records[i].remove && n.kind == std.scene.Canvas then came = came + 1
  }
  assert canvases == 3 && surfaces == 1 && exits == 1 && came == 4 && ui.ntextureouts == 4 && showing () == 0xF00
  crowd = 5
  frame ()
  assert count == 0 && ui.ntextureouts == 0 && showing () == 0xF00
  crowd = 0
  menuopen = false
  frame ()
  assert showing () == 0
  print "ui_library: a canvas that shows a texture was a canvas's node and a record of its texture, nothing when described again and a record alone for another texture; four in a box that went out by a motion, one of them in a menu, went at once, a canvas of draws beside them did not, and the scene took the four that came in their place; a fifth was not shown, and the scene showed none when the four had gone\n"
}

-- An image of the program's (std.ui.image.draw): a box of the image
-- paint that names it, the whole of it for its source.
fn images = {
  shot = std.ui.image.Image { w = 64, h = 32 }
  shot.name[0] = 7
  mode = 45
  frame ()
  assert imaged () == 2
  frame ()
  assert count == 0
  shot.name[0] = 8
  frame ()
  assert count == 2 && imaged () == 2
  liftedimage ()
  print "ui_library: an image of the program's was a box of the image paint with its name and the whole of it for a source, at the size described, in each place that drew it; described again nothing was sent, and with another image each box was put again; and its box lifted from under a group that went was put there bare, with no name of the image it had shown, and by its own put after with the one it shows\n"
}

-- A sweep before the puts (manymenus) lifts an image's box from under
-- a clip's group that goes, while the image changes: the program
-- may have let the old one go by then, and a record that names one
-- let go is refused. The box's first record is a put under the root
-- with no image, which the scene takes, and its next has the new
-- image. The scene of this test has no image's box (taken), so
-- the bare one is taken out of it again here.
fn liftedimage = {
  mode = 46
  inner = true
  firstmenu = 0
  menus = 3
  for i in 0..5 { opens[i] = true }
  shot.name[0] = 7
  frame ()
  var id = u32 0
  for i in 0..count {
    if !records[i].remove && records[i].n.paint == std.scene.ImagePaint then id = records[i].id
  }
  assert id != 0
  shot.name[0] = 9
  inner = false
  firstmenu = 3
  menus = 2
  frame ()
  var bare = 0
  var shows = 0
  for i in 0..count {
    if records[i].remove || records[i].id != id then continue
    let n = records[i].n
    if n.paint == std.scene.ImagePaint then {
      assert bare == 1 && n.resource[0] == 9
      shows = shows + 1
    } else {
      assert shows == 0 && n.kind == std.scene.Box && n.parent == 0 && n.w == 40 && n.h == 30 && n.resource[0] == 0 && n.source[2] == 0
      bare = bare + 1
    }
  }
  assert bare == 1 && shows == 1 && std.scene.store.delete 0 id
  for i in 0..5 { opens[i] = false }
  menus = 0
  frame ()
}

-- How many of the last description's puts are a box that shows shot:
-- the first 40 by 30 and the next 20 by 10.
fn imaged -> int = {
  var found = 0
  for i in 0..count {
    let n = records[i].n
    if records[i].remove || n.paint != std.scene.ImagePaint then continue
    assert n.kind == std.scene.Box && std.scene.samename n.resource shot.name && n.source[0] == 0 && n.source[1] == 0 && n.source[2] == 64 && n.source[3] == 32
    assert found == 0 && n.w == 40 && n.h == 30 || found == 1 && n.w == 20 && n.h == 10
    found = found + 1
  }
  found
}

-- The put of the GROUP whose id is id, in the last description's
-- records.
fn grouped id u32 -> std.scene.Node = {
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == std.scene.Group && records[i].id == id then return records[i].n
  }
  panic "ui_library: FAILED: no group of that id was put\n"
}

-- A box that fades has a group of its own, with the opacity that is
-- left as its color's alpha, over its box and what is in it; one that
-- does not has none. A box that clips has its corners on its clip, and
-- one that scrolls on its scroll group, each under the group that
-- fades, which the box's own BOX is under and no clip cuts. A press
-- with a look that fades says both on its one group, which a clip or
-- a scroll group of it is under. A fade that changes is one put, of
-- that group; one that goes to nothing takes the group away and puts
-- what was under it where the group was, each with the curve it has.
-- A box that fades with no curve, or with a curve of no duration, or
-- with a duration and no curve, has no place to come in from or go
-- out to, whatever it says of one: its group is put once, with no
-- curve and no duration, and so is the clip of a box that has a
-- duration and no curve, or a curve and no duration. One that clips
-- to nothing, for having no height, has no group of its own for its
-- fade or for a press's looks, and one with no width has no clip and
-- shows nothing of what is in it. A box of no width that does not
-- clip shows what is in it, and has a group for its fade as any has.
-- A box with a curve of no duration has no group of its own either,
-- nor has one that clips with a duration and no curve, or a curve and
-- no duration: its BOX and its clip are where a box's with neither
-- are. A press that says only where it goes out to comes in by one
-- put. Where a box goes out to is what its last description said,
-- also one that changed nothing else of the box and sent nothing.
fn fades = {
  use std.scene std.ui
  mode = 42
  odd = false
  nofade = false
  frame ()
  let faded = (colored 60).parent
  let half = grouped faded
  assert half.flags == scene.NODE_OPACITY && half.color == 0x3800000000000000 && half.w == 0 && half.h == 0 && half.radii[0] == 0 && (colored 61).parent == (colored 60).parent
  assert (colored 62).parent == half.parent && (colored 63).parent == half.parent
  let shell = grouped (colored 64).parent
  let clip = grouped (colored 65).parent
  assert shell.flags == scene.NODE_OPACITY && shell.color == 0x3A00000000000000 && shell.w == 0 && shell.radii[2] == 0 && clip.parent == (colored 64).parent
  assert clip.flags == 0 && clip.color == 0 && clip.w == 100 && clip.h == 40 && clip.radii[0] == 0 && clip.radii[1] == 0 && clip.radii[2] == 8 && clip.radii[3] == 8
  let gone = grouped (colored 66).parent
  let scrolled = grouped (colored 67).parent
  assert gone.flags == scene.NODE_OPACITY && gone.color == 0 && gone.w == 0 && gone.radii[0] == 0
  assert scrolled.parent == (colored 66).parent && scrolled.flags == scene.NODE_SCROLL && scrolled.color == 0 && scrolled.w == 100 && scrolled.radii[0] == 6 && scrolled.radii[3] == 6
  assert deep 67 == 2 && deep 65 == 2 && deep 61 == 1 && deep 69 == 1 && deep 63 == 0 && deep 95 == 1
  assert deep 101 == 1 && deep 103 == 1 && deep 105 == 1
  assert deep 71 == 2 && deep 72 == 2 && deep 70 == 1
  let still = (colored 106).parent
  let slow = (colored 108).parent
  assert puts still == 1 && ui.sent[int still].outx == 0 && (grouped still).flags == scene.NODE_OPACITY && (grouped still).curve == scene.NoCurve
  assert puts slow == 1 && ui.sent[int slow].outx == 0 && (grouped slow).flags == scene.NODE_OPACITY && (grouped slow).curve == scene.NoCurve
  assert (colored 110).parent == (colored 112).parent && (colored 110).h == 0
  assert (colored 113).parent == (colored 116).parent && (colored 113).h == 0
  var narrow = false
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == scene.Box && records[i].n.color == 123 then narrow = true
  }
  assert (colored 115).parent == (colored 62).parent && (colored 122).parent == (colored 124).parent && (colored 122).w == 0 && (colored 122).h == 10 && !narrow
  let timed = (colored 117).parent
  assert puts timed == 1 && ui.sent[int timed].outx == 0 && ui.sent[int timed].outy == 0 && (grouped timed).flags == scene.NODE_OPACITY && (grouped timed).curve == scene.NoCurve && (grouped timed).duration == 0
  let trimmed = grouped (colored 121).parent
  assert trimmed.flags == 0 && trimmed.curve == scene.NoCurve && trimmed.duration == 0 && trimmed.parent == (colored 62).parent && (colored 120).parent == (colored 62).parent
  assert (grouped (colored 126).parent).curve == scene.NoCurve && (grouped (colored 126).parent).parent == (colored 62).parent && (colored 125).parent == (colored 62).parent
  let thin = grouped (colored 127).parent
  assert thin.flags == scene.NODE_OPACITY && thin.parent == (colored 124).parent && (colored 127).w == 0 && (colored 128).parent == (colored 127).parent
  let presser = (colored 94).parent
  assert puts presser == 1 && ui.sent[int presser].outx == 40 && ui.sent[int presser].outy == 20 && (grouped presser).flags == scene.NODE_STATES | scene.NODE_OPACITY
  let square = grouped (colored 69).parent
  assert square.flags == 0 && square.radii[0] == 0 && square.radii[2] == 0 && (colored 68).parent == half.parent
  let both = scene.NODE_STATES | scene.NODE_OPACITY
  let plain = grouped (colored 70).parent
  let clipped = grouped (colored 71).parent
  let scrolling = grouped (colored 72).parent
  assert plain.flags == both && plain.color == 0x3800000000000000 && plain.w == 0 && clipped.flags == both && clipped.color == 0x3800000000000000 && clipped.w == 0
  assert scrolling.flags == both && scrolling.color == 0x3800000000000000 && scrolling.w == 0
  let inner = within (colored 71).parent
  assert inner.flags == 0 && inner.color == 0 && inner.w == 100 && inner.h == 20 && (within (colored 72).parent).flags == scene.NODE_SCROLL
  let leaves = (colored 73).parent
  let under = (grouped leaves).parent
  let mover = (colored 74).parent
  assert (grouped mover).parent == leaves && (grouped leaves).flags == scene.NODE_OPACITY
  frame ()
  assert count == 0 && ui.sent[int presser].outx == 40
  odd = true
  frame ()
  assert count == 1 && !records[0].remove && records[0].id == faded && records[0].n.kind == scene.Group && records[0].n.color == 0x3A00000000000000 && records[0].n.flags == scene.NODE_OPACITY
  assert ui.sent[int presser].outx == 60 && ui.sent[int presser].outy == 20
  nofade = true
  frame ()
  var deleted = false
  for i in 0..count { if records[i].remove && records[i].id == leaves then deleted = true }
  assert count == 3 && deleted && (colored 73).parent == under && (grouped mover).parent == under && (grouped mover).curve == scene.EaseOut && (grouped mover).duration == 300
  nofade = false
  print "ui_library: a box that fades had a group of its own whose alpha is what is left, over its box and what is in it, and one that does not had none; a clip had its box's corners and a scroll's its, each under the group that fades, the box's own beside it; a press with a look that fades said both on one group; another fade was one put; and a fade that went to nothing took its group and put what was under it where the group was\n"
}

-- The group of its own that a box has when it moves, fades or has
-- looks is one node and its clip another under it, whatever the box
-- looks like. A box with no fill that clips at round corners and
-- fades has the corners on its clip and the opacity on its own group.
-- A cell's picture that fades is under the group that fades and under
-- no clip of its own corners. A box with a curve that clips has the
-- curve on its clip too, which goes to a new size as its BOX does and
-- comes in with the box, having no place of its own to come in from.
-- Such a box that says where it comes in from is given a fill by one
-- put, the BOX's, and loses it by one delete: its own group is the
-- one it had, and nothing comes in or goes out again; so it is when
-- the box is given a clip or a border, or loses one, and the clip it
-- is given is put once, where the box is, and so is a scroll group it
-- is given. A scroll group has no curve,
-- whatever its box has, and comes in with its box as a clip does, put
-- once where the box is while the box's own group is put twice, for a
-- press, for a box that fades and has no fill, and whichever way the
-- box comes in, from where the box says by x and by y; and neither
-- has a place to go out to, which the box's own group has at every
-- description, a press's and that of a box that fades as well. A
-- press with a look that clips says its states on its own group and
-- not on its clip, and one that scrolls not on its scroll group. And
-- what is in a box that fades and clips is two levels down, by the
-- kit's count as in the scene, and so is what is in a box that moves
-- and clips or scrolls and in a press that clips or scrolls, where
-- what is in a box with one of the two groups is one level down: one
-- that fades, one that moves, a press, a clip or a scroll group
-- (fades).
fn shells = {
  use std.ui std.scene
  mode = 43
  odd = false
  nofade = false
  frame ()
  let clip = grouped (colored 75).parent
  let own = grouped clip.parent
  assert clip.flags == 0 && clip.w == 100 && clip.h == 40 && clip.radii[0] == 5 && clip.radii[3] == 5 && clip.curve == scene.NoCurve
  assert own.flags == scene.NODE_OPACITY && own.color == 0x3800000000000000 && own.w == 0 && own.radii[0] == 0
  assert own.parent == 0 && ui.els[2].kind == ui.BoxElement && ui.els[2].b.color == 75 && ui.els[2].depth == 2
  var cell = scene.Node { kind = scene.Group }
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == scene.Cell then cell = records[i].n
  }
  let over = grouped cell.parent
  assert cell.kind == scene.Cell && cell.radii[0] == 6 && over.flags == scene.NODE_OPACITY && over.w == 0 && over.radii[0] == 0 && (within cell.parent).radii[0] == 6
  let comes = grouped (colored 77).parent
  let mover = comes.parent
  assert comes.radii[0] == 8 && comes.curve == scene.EaseOut && comes.duration == 300 && comes.x == 0 && comes.y == 0
  assert (grouped mover).curve == scene.EaseOut && (grouped mover).w == 0
  let grows = grouped (colored 79).parent
  assert grows.h == 40 && grows.curve == scene.EaseOut && grows.duration == 300 && grows.parent == (colored 76).parent && (colored 76).curve == scene.EaseOut
  let scrolls = grouped (colored 81).parent
  assert scrolls.flags == scene.NODE_SCROLL && scrolls.curve == scene.NoCurve && scrolls.duration == 0 && (grouped scrolls.parent).curve == scene.EaseOut && (colored 80).curve == scene.EaseOut
  let cut = grouped (colored 83).parent
  assert cut.flags == 0 && cut.w == 100 && (grouped cut.parent).flags == scene.NODE_STATES && (colored 82).parent == cut.parent
  let stays = (colored 84).parent
  assert (grouped stays).parent == 0 && (colored 85).parent == stays
  let rolls = grouped (colored 88).parent
  assert rolls.flags == scene.NODE_SCROLL && (grouped rolls.parent).flags == scene.NODE_STATES && (colored 87).parent == rolls.parent
  assert deep 81 == 2 && deep 88 == 2 && deep 77 == 2 && deep 83 == 2
  let rolled = (colored 93).parent
  assert (grouped rolled).flags == scene.NODE_SCROLL && puts rolled == 1 && (grouped rolled).x == 0 && puts (grouped rolled).parent == 2 && ui.sent[int rolled].outx == 0
  let roller = (grouped rolled).parent
  let inpress = (colored 88).parent
  assert ui.sent[int roller].outx == 40 && puts inpress == 1 && puts rolls.parent == 2 && ui.sent[int rolls.parent].outx == 40
  assert ui.sent[int inpress].outx == 0 && ui.sent[int inpress].outy == 0
  assert ui.sent[int rolls.parent].outy == 20 && (grouped rolls.parent).x == (settled rolls.parent).x + 40 && (grouped rolls.parent).y == (settled rolls.parent).y + 20
  frame ()
  assert count == 0 && ui.sent[int rolled].outx == 0 && ui.sent[int roller].outx == 40 && ui.sent[int rolls.parent].outx == 40
  assert ui.sent[int inpress].outx == 0 && ui.sent[int inpress].outy == 0 && ui.sent[int rolls.parent].outy == 20
  odd = true
  frame ()
  assert count == 1 && !records[0].remove && records[0].n.kind == scene.Box && records[0].n.color == 78 && records[0].n.parent == mover && untouched mover
  odd = false
  frame ()
  assert count == 1 && records[0].remove && untouched mover
  nofade = true
  frame ()
  assert count == 2 && (colored 76).h == 100 && (colored 76).curve == scene.EaseOut
  let grown = within (colored 76).parent
  assert grown.h == 100 && grown.curve == scene.EaseOut && grown.duration == 300 && grown.radii[0] == 8
  nofade = false
  frame ()
  clipped = true
  frame ()
  let given = (colored 85).parent
  assert count > 0 && untouched stays && given != stays && puts given == 1 && (grouped given).x == 0 && (grouped given).parent == stays
  edged = true
  frame ()
  assert count > 0 && untouched stays && puts given == 0
  clipped = false
  frame ()
  assert count > 0 && untouched stays
  edged = false
  frame ()
  assert count > 0 && untouched stays
  late = true
  frame ()
  let turned = (colored 85).parent
  assert untouched stays && turned != stays && puts turned == 1 && (grouped turned).flags == scene.NODE_SCROLL && (grouped turned).x == 0 && (grouped turned).parent == stays
  let cuts = (colored 97).parent
  let comer = (grouped cuts).parent
  assert puts cuts == 1 && (grouped cuts).x == 0 && (grouped cuts).y == 0 && (grouped cuts).radii[0] == 8 && puts comer == 2
  assert ui.sent[int cuts].outx == 0 && ui.sent[int cuts].outy == 0 && ui.sent[int comer].outx == 40 && ui.sent[int comer].outy == 20
  assert (grouped comer).x == (settled comer).x + 40 && (grouped comer).y == (settled comer).y + 20
  let bare = (colored 98).parent
  let barer = (grouped bare).parent
  assert puts bare == 1 && (grouped bare).flags == scene.NODE_SCROLL && (grouped bare).x == 0 && (grouped bare).y == 0 && puts barer == 2 && (grouped barer).flags == scene.NODE_OPACITY
  assert (grouped barer).x == (settled barer).x + 40 && (grouped barer).y == (settled barer).y + 20
  assert ui.sent[int bare].outx == 0 && ui.sent[int bare].outy == 0 && ui.sent[int barer].outx == 40 && ui.sent[int barer].outy == 20
  frame ()
  assert ui.sent[int bare].outx == 0 && ui.sent[int bare].outy == 0 && ui.sent[int barer].outx == 40 && ui.sent[int barer].outy == 20
  assert ui.sent[int cuts].outx == 0 && ui.sent[int cuts].outy == 0 && ui.sent[int comer].outx == 40 && ui.sent[int comer].outy == 20
  late = false
  print "ui_library: a box's own group was one node and its clip another under it: a clip with no fill had its corners under the group that fades, a cell's picture that fades was under no clip of its corners, a clip moved by its box's curve to a new size and a scroll group by none, a press that clips or scrolls said its states on its own group, what is in a box that fades and clips, in one that moves and scrolls and in a press that scrolls was two levels down, and a fill, a clip or a border given to a box that comes in, or taken, left its own group as it was, the clip put once where the box is, as a scroll group it was given was; and a clip and a scroll group that came with a new box were each put once where the box is, with nowhere to go out to, while the box's own group came in from where its box says\n"
}

-- The last put of the GROUP whose id is id in the last description's
-- records: where a group that came in stays.
fn settled id u32 -> std.scene.Node = {
  var n = grouped id
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == std.scene.Group && records[i].id == id then n = records[i].n
  }
  n
}

-- The group a description put under node p.
fn within p u32 -> std.scene.Node = {
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == std.scene.Group && records[i].n.parent == p then return records[i].n
  }
  panic "ui_library: FAILED: no group was put under that node\n"
}

-- Whether the last description left the group id alone, neither put
-- nor deleted, and put nothing that is to go out (NODE_EXIT), and the
-- kit still has it going out 40 units to the right.
fn untouched id u32 -> bool = {
  for i in 0..count {
    if records[i].id == id || !records[i].remove && records[i].n.flags & std.scene.NODE_EXIT != 0 then return false
  }
  std.ui.sent[int id].live && std.ui.sent[int id].shown && std.ui.sent[int id].outx == 40
}

-- How many times the last description put node id.
fn puts id u32 -> int = {
  var times = 0
  for i in 0..count { if !records[i].remove && records[i].id == id then times = times + 1 }
  times
}

-- How many levels down the scene the kit counts the box whose color
-- is c.
fn deep c u64 -> int = {
  use std.ui
  for i in 0..ui.count {
    if ui.els[i].kind == ui.BoxElement && ui.els[i].b.color == c then return ui.els[i].depth
  }
  panic "ui_library: FAILED: no box of that color was described\n"
}

-- A record a description sent. The kit's ids are a ring of 4,096: the
-- last test takes 4,000, gives them back and takes 4,000 again, which
-- reaches the ids the box that went out had.
type Sent = rec remove bool, id u32, n std.scene.Node

global records buffer 8192 Sent = buffer 8192 Sent
global count int = 0

-- Which view is described, and what it reads.
global mode int = 0

global described int = 0
global bring int = -1
global again bool = false
global room int = 10
global grabs bool = false
global typed std.ui.Field
global typedtext arr 64 byte = arr 64 byte
global listkey int = 5
global long buffer 30000 byte = buffer 30000 byte
global hovers u64 = 32
global presses u64 = 33
global rowcount int = 10000
global runs int = 0
global firstrow int = 0
global version u64 = 0
global shown bool = false
global above int = 0
global crowd int = 0
global label buffer 256 byte = buffer 256 byte
global before int = 0
global menuopen bool = false
global inner bool = false
global levels int = 0
global anchorkey int = 0
global picked int = 0
global opens arr 5 bool = arr 5 bool
global firstmenu int = 0
global menus int = 0
global plain bool = false
global wrap bool = false
global odd bool = false
global nofade bool = false
global clipped bool = false
global edged bool = false
global late bool = false

-- Whether mode 44's things are described in a shimmer's block.
global lit bool = false

-- The surface a description's first record is to be followed by the
-- end of, as a full ring has the kit hear a message while it writes
-- (frame), or 0.
global endduring u32 = 0

const INK u64 = 0x3C00000000000000

fn main = {
  std.ui.start { kind = std.scene.MsgInfo, w = 800, h = 400 }
  std.scene.store.make 0
  shares ()
  lists ()
  keeps ()
  comes ()
  scrolls ()
  leaves ()
  stands ()
  fits ()
  finds ()
  looks ()
  reshapes ()
  floats ()
  manymenus ()
  lifts ()
  fifth ()
  fades ()
  shells ()
  shimmers ()
  images ()
  shows ()
}

-- A description of the window, its records kept. A canvas's texture
-- (std.ui.image.show) goes into the scene after them, as the kit
-- writes it (std.ui.frame), for a client whose GPU stream the
-- compositor calls 1: the scene must take it.
fn frame = {
  use std.ui
  count = 0
  ui.describe { view () }
  ui.changes { remove id n payload =>
    if count == records.len then push records Sent { remove, id, n } else records[count] = Sent { remove, id, n }
    count = count + 1
    taken remove id n payload
    if endduring != 0 then {
      let ended = endduring
      endduring = 0
      ends ended
    }
  }
  for i in 0..ui.ntextureouts {
    if std.scene.store.texture 0 ui.textureouts[i] 1 != std.scene.NoReason then panic "ui_library: FAILED: the scene refused a canvas's texture\n"
  }
  agrees ()
}

-- The scene holds every node the kit holds as shown, under the parent
-- the kit has it under: after each description, whatever went before
-- its puts. An icon's node is not in this scene (taken).
fn agrees = {
  use std.ui
  for id in 1..ui.sent.len {
    if !ui.sent[id].live || !ui.sent[id].shown || ui.sent[id].n.paint == std.scene.ImagePaint then continue
    let i = std.scene.store.nodeof 0 (u32 id)
    if i < 0 || std.scene.store.nodes[i].n.parent != ui.sent[id].n.parent then panic "ui_library: FAILED: the scene has not a node the kit holds, or has it under another node\n"
  }
}

-- A record as the scene takes it: every node but an icon's, which
-- wants an image the test has not sent, goes into scene 0 of
-- std.scene.store, the compositor's own, which must take it, a text's
-- with its glyphs. So a record a compositor would refuse, which ends a
-- program, fails here.
fn taken remove bool, id u32, n std.scene.Node, payload str = {
  use std.scene
  if n.paint == scene.ImagePaint then return
  if remove then {
    if !scene.store.delete 0 id then panic "ui_library: FAILED: the scene has no node to delete\n"
  } else if scene.store.put 0 n payload 0 scene.NoReason != scene.NoReason then panic "ui_library: FAILED: the scene refused a record\n"
}

-- How many nodes scene 0 holds, and how many of them show cell c.
fn held c u32 -> int, int = {
  use std.scene.store
  var nodes = 0
  var cells = 0
  for i in 0..store.NODES {
    if store.nodes[i].used then {
      nodes = nodes + 1
      if store.nodes[i].n.kind == std.scene.Cell && store.nodes[i].n.cell == c then cells = cells + 1
    }
  }
  nodes, cells
}

-- How many nodes the kit holds.
fn kept -> int = {
  var n = 0
  for id in 1..std.ui.sent.len { if std.ui.sent[id].live && std.ui.sent[id].shown then n = n + 1 }
  n
}

fn view = {
  use std.ui
  match mode {
    0 => {
      ui.box { row = true, w = 600, h = 40, gap = 4, pad = 4 } {
        ui.rect { w = ui.FILL, h = ui.FILL, maxw = 120, color = 1 }
        ui.rect { w = ui.FILL, h = ui.FILL, color = 2 }
        ui.rect { w = ui.FILL, h = ui.FILL, minw = 280, color = 3 }
      }
      ui.box { row = true, w = 600, h = 40, along = ui.Center } {
        ui.rect { w = ui.FILL, h = ui.FILL, maxw = 320, color = 4 }
      }
      ui.box { row = true, w = 600, h = 40 } {
        ui.rect { w = ui.FILL, h = ui.FILL, maxw = 100, color = 5 }
        ui.rect { w = ui.FILL, h = ui.FILL, color = 6 }
        ui.rect { w = ui.FILL, h = ui.FILL, maxw = 220, color = 7 }
      }
      ui.box { row = true, w = 300, h = 40 } {
        ui.rect { w = ui.FILL, h = ui.FILL, maxw = 90, color = 13 }
        ui.rect { w = ui.FILL, h = ui.FILL, minw = 250, color = 14 }
        ui.rect { w = ui.FILL, h = ui.FILL, color = 15 }
      }
      ui.box { row = true, w = 40, h = 600 } {
        ui.box { w = ui.FILL, h = ui.FILL } {
          ui.rect { w = ui.FILL, h = ui.FILL, maxh = 220, color = 8 }
          ui.rect { w = ui.FILL, h = ui.FILL, color = 9 }
          ui.rect { w = ui.FILL, h = ui.FILL, maxh = 100, color = 10 }
        }
      }
    }
    1 => {
      described = 0
      if bring >= 0 then ui.rowto bring
      bring = -1
      if again then ui.again ()
      again = false
      ui.list 1 { w = 300, h = 240 } 10000 24 { i =>
        described = described + 1
        ui.box { color = u64 (100 + i) } { }
      }
    }
    2 => {
      ui.memo 1 version { w = 200 } {
        runs = runs + 1
        ui.press 7 { w = 50, h = 20, color = 9, watch = true } { }
        ui.text "kept" INK
      }
    }
    3 => {
      ui.rect { w = 10, h = above }
      if shown then {
        ui.key 1
        ui.box { w = 100, h = 30, color = 11, curve = std.scene.Linear, duration = 200, entery = 40, exity = 40 } {
          ui.rect { w = 10, h = 10, color = 12 }
        }
      }
      for i in 0..crowd { ui.rect { w = 1, h = 1, color = u64 (1000 + i) } }
    }
    _ => more ()
  }
}

-- The views of the cases a review found.
-- The outer row makes the inner list 100 high despite maxh.
fn more = {
  use std.ui std.scene std.ui.image
  match mode {
    27 => {
      ui.box { w = 300, pad = 10, gap = 5 } {
        ui.rect { w = 10, h = 2, color = (if menuopen then 53 else 54) }
        ui.box { w = 120, h = 24, color = 40 } {
          ui.menu 1 (ref menuopen) { w = ui.FILL, pady = 4, color = 42, radius = 6, square = ui.TOP, shadow = 10, shadowy = 4, shadowcolor = 43 } {
            ui.rect { w = ui.FILL, h = 28, color = 44 }
            ui.box { w = ui.FILL, h = 28, color = 45 } {
              ui.menu 2 (ref inner) { w = 90, pady = 4, color = 46 } {
                ui.rect { w = ui.FILL, h = 28, color = 47 }
              }
            }
          }
        }
        ui.rect { w = 120, h = 24, color = 41 }
      }
    }
    28 => {
      ui.memo 3 version { w = 200 } {
        runs = runs + 1
        ui.box { w = 120, gap = 7, color = 40 } {
          ui.rect { w = 10, h = 10, color = 48 }
          ui.menu 1 (ref menuopen) { w = 150, color = 42 } {
            ui.rect { w = ui.FILL, h = 28, color = 44 }
          }
        }
      }
    }
    29 => {
      ui.box { w = 100, h = 50, color = 50, clip = true, curve = scene.Linear, duration = 200, shadow = f32 (8 + above), shadowcolor = 51 } {
        ui.rect { w = 200, h = 10, color = 52 }
      }
    }
    30 => {
      ui.box { w = 300, gap = 5 } {
        for i in 0..5 {
          ui.box { w = 120, h = 24, color = u64 (70 + i) } {
            ui.menu 1 (ref menuopen) { w = ui.FILL, color = 42 } {
              ui.rect { w = ui.FILL, h = 28, color = 44 }
            }
          }
        }
      }
    }
    31 => {
      ui.key anchorkey
      ui.box { w = 120, h = 24, color = 40 } {
        ui.menu 1 (ref menuopen) { w = 90, color = 42 } {
          ui.box { w = ui.FILL, h = 28, color = 44 } {
            ui.menu 2 (ref menuopen) { w = 90, color = 42 } {
              ui.box { w = ui.FILL, h = 28, color = 44 } {
                ui.menu 3 (ref menuopen) { w = 90, color = 42 } {
                  ui.box { w = ui.FILL, h = 28, color = 44 } {
                    if levels > 3 then {
                      ui.menu 4 (ref menuopen) { w = 90, color = 42 } {
                        ui.box { w = ui.FILL, h = 28, color = 44 } {
                          ui.menu 5 (ref menuopen) { w = 90, color = 42 } {
                            ui.rect { w = ui.FILL, h = 28, color = 44 }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    32 => {
      ui.rect { w = 10, h = 7, color = 78 }
      ui.box { w = 200, h = 100, color = 79, scroll = true } {
        ui.rect { w = 10, h = 300 + above, color = 80 }
        ui.menu 1 (ref menuopen) { w = 100, color = 42 } {
          ui.rect { w = ui.FILL, h = 20, color = 44 }
        }
      }
    }
    34 => {
      ui.box { w = 120, h = 24, color = 40 } {
        ui.menu 1 (ref menuopen) { w = 100, h = 60, color = 42, scroll = true } {
          ui.rect { w = ui.FILL, h = 200, color = 44 }
          ui.menu 2 (ref inner) { w = 90, color = 46 } {
            ui.rect { w = ui.FILL, h = 28, color = 47 }
          }
        }
      }
    }
    33 => {
      if shown then {
        ui.key 1
        ui.box { w = 100, h = 30, color = 81, curve = scene.Linear, duration = 200, exity = 40 } {
          ui.menu 1 (ref menuopen) { w = 80, color = 42 } {
            ui.rect { w = ui.FILL, h = 20, color = 44 }
          }
        }
      }
    }
    35 => {
      if shown then {
        ui.key 1
        ui.box { w = 100, h = 30, color = 81, curve = scene.Linear, duration = 200, exity = 40 } {
          ui.menu 1 (ref menuopen) { w = 80, color = 42 } {
            ui.show 7 false { w = 20, h = 20 }
            ui.menu 2 (ref inner) { w = 70, color = 46 } {
              ui.rect { w = ui.FILL, h = 20, color = 47 }
            }
          }
        }
      }
    }
    36 => {
      let p = ui.press 9 { w = 120, h = 24, color = 82 } { _ =>
        ui.menu 1 (ref menuopen) { w = 90, color = 42 } {
          let row = ui.press 10 { w = ui.FILL, h = 20, color = 83 } { _ => }
          if row.clicked then {
            picked = picked + 1
            menuopen = false
            ui.again ()
          }
          let idle = ui.press 11 { w = ui.FILL, h = 20, color = 84 } { _ => }
          if idle.clicked then picked = picked + 1
        }
      }
      if p.clicked then {
        menuopen = !menuopen
        ui.again ()
      }
    }
    37 => {
      ui.key 1
      ui.box { w = 200, h = 100, clip = inner } {
        ui.key 2
        ui.box { w = 150, h = 80, clip = true } {
          ui.rect { w = 10, h = 10, color = 87 }
          if inner then ui.rect { w = 10, h = 10, color = 85 }
          ui.rect { w = 10, h = 10, color = 86 }
        }
      }
      ui.box { w = 100, h = 20, color = 60 } {
        for m in 0..menus {
          ui.menu (firstmenu + m + 1) (ref opens[firstmenu + m]) { w = 50, color = 42 } {
            ui.rect { w = ui.FILL, h = 10, color = 43 }
          }
        }
      }
    }
    38 => {
      ui.box { w = 100, h = 20, color = 60 } {
        for m in 0..menus {
          if m == 0 && plain then {
            ui.key 1
            ui.box { w = 50, color = 42 } { ui.rect { w = ui.FILL, h = 10, color = 43 } }
          } else {
            ui.menu (m + 1) (ref opens[m]) { w = 50, color = 42 } {
              ui.rect { w = ui.FILL, h = 10, color = 43 }
            }
          }
        }
      }
    }
    39 => {
      if !shown then {
        ui.key 3
        ui.rect { w = 10, h = 10, color = 90 }
      }
      ui.key 1
      ui.box { w = 200, h = 100, color = 21, curve = (if shown then scene.Linear else scene.NoCurve), duration = 200, exity = 40 } {
        ui.key 2
        ui.box { w = 150, h = 80, clip = true } {
          ui.rect { w = 10, h = 10, color = 87 }
          if !inner then ui.rect { w = 10, h = 10, color = 86 }
        }
      }
      ui.key 4
      ui.box { w = 1, h = 1, scroll = wrap, curve = (if wrap then scene.Linear else scene.NoCurve), duration = 200 } {
        for i in 0..crowd {
          ui.rect { w = 1, h = 1, color = u64 (1000 + i), shadow = 1, shadowcolor = 7 }
        }
      }
      if odd then {
        ui.key 5
        ui.rect { w = 1, h = 1, color = 91 }
      }
    }
    40 => {
      ui.key 1
      ui.box { w = 200, h = 100, clip = inner } {
        let _ = ui.press 9 { w = 120, h = 24, color = 82, hover = (if plain then 0 else 99) } { _ => }
        ui.key 2
        ui.box { w = 150, h = 50, scroll = true, tail = true } {
          for i in 0..20 { ui.rect { w = 10, h = 10, color = u64 (200 + i) } }
        }
      }
      ui.box { w = 100, h = 20, color = 60 } {
        for m in 0..menus {
          ui.menu (firstmenu + m + 1) (ref opens[firstmenu + m]) { w = 50, color = 42 } {
            ui.rect { w = ui.FILL, h = 10, color = 43 }
          }
        }
      }
    }
    41 => {
      ui.box { w = 100, h = 20, color = 60 } {
        for m in 0..5 {
          ui.menu (m + 1) (ref opens[m]) { w = 50, color = u64 (44 + m) } {
            ui.rect { w = ui.FILL, h = 10, color = 43 }
          }
        }
      }
      ui.key 4
      ui.box { w = 1, h = 1 } {
        for i in 0..crowd {
          ui.rect { w = 1, h = 1, color = u64 (1000 + i), shadow = 1, shadowcolor = 7 }
        }
      }
      if odd then {
        ui.key 5
        ui.rect { w = 1, h = 1, color = 91 }
      }
    }
    42 => {
      ui.box { w = 100, pad = 4, color = 60, fade = (if odd then 0.25 else 0.5) } {
        ui.rect { w = 10, h = 10, color = 61 }
      }
      ui.box { w = 100, pad = 4, color = 62 } { ui.rect { w = 10, h = 10, color = 63 } }
      ui.box { w = 100, h = 40, clip = true, radius = 8, square = ui.TOP, color = 64, fade = 0.25 } {
        ui.rect { w = 10, h = 10, color = 65 }
      }
      ui.box { w = 100, h = 40, scroll = true, radius = 6, color = 66, fade = 1 } {
        ui.rect { w = 10, h = 100, color = 67 }
      }
      ui.box { w = 100, h = 40, clip = true, color = 68 } { ui.rect { w = 10, h = 10, color = 69 } }
      let _ = ui.press 70 { w = 100, h = 20, color = 70, hover = 99, fade = 0.5 } { _ => }
      let _ = ui.press 71 { w = 100, h = 20, clip = true, color = 71, hover = 99, fade = 0.5 } { _ => }
      let _ = ui.press 72 { w = 100, h = 20, scroll = true, color = 72, hover = 99, fade = 0.5 } { _ => }
      ui.box { w = 100, pad = 4, color = 73, fade = (if nofade then 0 else 0.5) } {
        ui.rect { w = 10, h = 10, color = 74, curve = scene.EaseOut, duration = 300 }
      }
      let _ = ui.press 94 { w = 100, h = 20, color = 94, hover = 99, fade = 0.5, curve = scene.EaseOut, duration = 300, exitx = (if odd then 60 else 40), exity = 20 } { _ =>
        ui.rect { w = 4, h = 4, color = 95 }
      }
      ui.box { w = 100, h = 20, color = 100, curve = scene.EaseOut, duration = 300 } {
        ui.rect { w = 4, h = 4, color = 101 }
      }
      let _ = ui.press 102 { w = 100, h = 20, color = 102, hover = 99 } { _ =>
        ui.rect { w = 4, h = 4, color = 103 }
      }
      ui.box { w = 100, h = 20, scroll = true, color = 104 } {
        ui.rect { w = 4, h = 40, color = 105 }
      }
      ui.box { w = 100, h = 20, color = 106, fade = 0.5, enterx = 40, exitx = 40 } {
        ui.rect { w = 4, h = 4, color = 107 }
      }
      ui.box { w = 100, h = 20, color = 108, fade = 0.5, curve = scene.EaseOut, enterx = 40, exitx = 40 } {
        ui.rect { w = 4, h = 4, color = 109 }
      }
      ui.box { w = 100, h = 4 } {
        ui.rect { w = 4, h = 4, color = 112 }
        ui.box { w = 100, h = ui.FILL, clip = true, color = 110, fade = 0.5 } {
          ui.rect { w = 4, h = 4, color = 111 }
        }
      }
      ui.box { w = 100, h = 4 } {
        ui.rect { w = 4, h = 4, color = 116 }
        let _ = ui.press 113 { w = 100, h = ui.FILL, clip = true, color = 113, hover = 99 } { _ =>
          ui.rect { w = 4, h = 4, color = 114 }
        }
      }
      ui.rect { w = 100, h = 20, color = 115, curve = scene.EaseOut }
      ui.box { w = 100, h = 20, color = 117, fade = 0.5, duration = 300, enterx = 40, entery = 20, exitx = 40, exity = 20 } {
        ui.rect { w = 4, h = 4, color = 118 }
      }
      ui.box { w = 100, h = 20, clip = true, color = 120, duration = 300 } {
        ui.rect { w = 4, h = 4, color = 121 }
      }
      ui.box { w = 100, h = 20, clip = true, color = 125, curve = scene.EaseOut } {
        ui.rect { w = 4, h = 4, color = 126 }
      }
      ui.box { row = true, w = 4, h = 10 } {
        ui.rect { w = 4, h = 10, color = 124 }
        ui.box { w = ui.FILL, h = 10, clip = true, color = 122 } {
          ui.rect { w = 4, h = 4, color = 123 }
        }
        ui.box { w = ui.FILL, h = 10, color = 127, fade = 0.5 } {
          ui.rect { w = 4, h = 4, color = 128 }
        }
      }
    }
    45 => {
      image.draw shot 40 30
      ui.box { w = 20, h = 10 } { image.draw shot 20 10 }
    }
    46 => {
      ui.key 1
      ui.box { w = 200, h = 100, clip = inner } { image.draw shot 40 30 }
      ui.box { w = 100, h = 20, color = 60 } {
        for m in 0..menus {
          ui.menu (firstmenu + m + 1) (ref opens[firstmenu + m]) { w = 50, color = 42 } {
            ui.rect { w = ui.FILL, h = 10, color = 43 }
          }
        }
      }
    }
    47 => {
      if shown then {
        ui.key 1
        ui.box { w = 100, h = 60, color = 21, curve = scene.Linear, duration = 200, exity = 40 } {
          for i in 0..3 { image.show (drawn (firstdrawn + i)) 20 10 }
          ui.canvas 9 20 10 1 { ui.draw.box 0 0 5 5 0 130 }
          ui.box { w = 40, h = 10, color = 88 } {
            ui.menu 12 (ref menuopen) { w = 50, color = 42 } {
              image.show (drawn (firstdrawn + 3)) 20 10
            }
          }
        }
      } else {
        for i in 0..crowd { image.show (drawn (firstdrawn + i)) 20 10 }
      }
    }
    44 => {
      ui.text "plain" INK
      if lit then ui.shimmer { waits () } else waits ()
      ui.rect { w = 10, h = 10, color = 96 }
    }
    43 => {
      ui.box { w = 100, h = 40, clip = true, radius = 5, fade = 0.5 } {
        ui.rect { w = 10, h = 10, color = 75 }
      }
      ui.show 7 false { w = 20, h = 20, clip = true, radius = 6, fade = 0.5 }
      ui.box { w = 100, h = 40, clip = true, radius = 8, color = (if odd then 78 else 0), curve = scene.EaseOut, duration = 300, enterx = 40, exitx = 40 } {
        ui.rect { w = 10, h = 10, color = 77 }
      }
      ui.box { w = 100, h = 40, scroll = true, color = 80, curve = scene.EaseOut, duration = 300 } {
        ui.rect { w = 10, h = 100, color = 81 }
      }
      let _ = ui.press 82 { w = 100, h = 20, clip = true, color = 82, hover = 99 } { _ =>
        ui.rect { w = 10, h = 10, color = 83 }
      }
      let _ = ui.press 87 { w = 100, h = 20, scroll = true, color = 87, hover = 99, curve = scene.EaseOut, duration = 300, enterx = 40, entery = 20, exitx = 40, exity = 20 } { _ =>
        ui.rect { w = 10, h = 100, color = 88 }
      }
      ui.box { w = 100, h = 40, scroll = true, color = 92, curve = scene.EaseOut, duration = 300, enterx = 40, exitx = 40 } {
        ui.rect { w = 10, h = 100, color = 93 }
      }
      ui.box { w = 100, h = 40, clip = clipped, scroll = late, border = (if edged then 2 else 0), bordercolor = 86, radius = 8, color = 84, curve = scene.EaseOut, duration = 300, enterx = 40, exitx = 40 } {
        ui.rect { w = 10, h = 10, color = 85 }
      }
      ui.box { w = 100, h = (if nofade then 100 else 40), clip = true, radius = 8, color = 76, curve = scene.EaseOut, duration = 300 } {
        ui.rect { w = 10, h = 10, color = 79 }
      }
      if late then {
        ui.box { w = 100, h = 40, clip = true, radius = 8, color = 96, curve = scene.EaseOut, duration = 300, enterx = 40, entery = 20, exitx = 40, exity = 20 } {
          ui.rect { w = 10, h = 10, color = 97 }
        }
        ui.box { w = 100, h = 40, scroll = true, fade = 0.5, curve = scene.EaseOut, duration = 300, enterx = 40, entery = 20, exitx = 40, exity = 20 } {
          ui.rect { w = 10, h = 100, color = 98 }
        }
      }
    }
    48 => {
      use std.ui.latin
      ui.box { w = 65 } { ui.cutspaced "aaaaaax́xyz" INK ui.Start (latin.medium ()) (13 * 64) 20 }
      ui.cutspaced "b3d9b9d2f2727257" INK ui.Center 0 (13 * 64) 20
      let _ = latin.line "b3d9b9d2f2727257" INK 30 0
      let _ = latin.line "09b11c4fb62316fc" INK 30 0
      let _ = latin.line "b3d9b9d2f2727257" INK 100 0
      let _ = latin.line "b3d9b9d2f2727257" INK 100 (-1)
    }
    23 => {
      ui.text "a label that stays" INK
      ui.text label[0..label.len] INK
    }
    24 => {
      ui.memo 50 version { } {
        runs = runs + 1
        ui.key 5
        ui.text "AAAA" INK
        ui.key 5
        ui.text "AAAA" INK
        ui.key 5
        ui.text "BBBBBBBB" INK
      }
    }
    25 => {
      if before > 0 then ui.text long[0..before] INK
      ui.memo 51 version { } {
        runs = runs + 1
        ui.text long[0..20000] INK
        ui.text long[0..20000] INK
      }
    }
    26 => {
      if before == 1 then ui.press 7 { } { ui.text "the press says this" INK }
      if before == 2 then ui.press 7 { } { ui.text "the kept block says this" INK }
      ui.memo 7 version { } {
        runs = runs + 1
        ui.text "the kept block says this" INK
      }
    }
    22 => {
      ui.states 77 0
      ui.press 43 { w = 60, h = 20, color = 60 } {
        ui.memo 44 version { } {
          runs = runs + 1
          ui.text "kept" INK
        }
        ui.states 78 0
        ui.states 78 0
      }
    }
    17 => {
      ui.press 40 { w = 60, h = 20, color = 60 } {
        ui.memo 41 version { } {
          runs = runs + 1
          ui.rect { w = 10, h = 10, color = 61, hover = 62 }
        }
      }
    }
    18 => {
      for row in 0..600 {
        ui.press (100 + row) { w = 60, h = 1, hover = 70 } {
          ui.text "x" INK
          ui.states 71 0
        }
      }
    }
    19 => {
      ui.press 42 { w = 60, h = 20, color = 60 } {
        for _ in 0..4094 { ui.rect { w = 1, h = 1 } }
        ui.text "lost" INK
        ui.states 34 0
      }
    }
    20 => {
      ui.press 50 { w = 60, h = 20, color = 63 } { ui.rect { w = 20, h = 20, hover = 64 } }
      ui.rect { w = 10, h = 10, color = 65, hover = 66 }
    }
    21 => {
      ui.press 51 { w = 60, h = 40, color = 67 } { _ =>
        ui.press 52 { w = 30, h = 20, color = 68, hover = 69 } { }
        ui.press 53 { w = 30, h = 20, color = 72, watch = true } { }
      }
    }
    10 => {
      ui.press 9 { row = true, w = 100, h = 24, color = 31, hover = hovers, pressed = presses } {
        ui.icon ui.icons.Circle false
        ui.states 0 1
        ui.text "label" INK
        ui.states 0 34
      }
    }
    4 => {
      ui.box { w = 100, h = room } {
        ui.rect { w = 10, h = 10 }
        ui.box { w = 100, h = ui.FILL, scroll = true, scrollto = Some 500, color = 5, curve = scene.Linear, duration = 200 } {
          ui.rect { w = 10, h = 300, color = 6 }
        }
      }
    }
    5 => {
      if shown then {
        ui.key 1
        ui.box { w = 100, h = 60, color = 21, curve = scene.Linear, duration = 200, exity = 40 } {
          ui.box { w = 50, h = 30, clip = true } {
            for i in 0..3 { ui.rect { w = 10, h = 10, color = u64 (22 + i) } }
          }
          ui.show 7 false { w = 20, h = 20 }
        }
      }
      for i in 0..crowd { ui.rect { w = 1, h = 1, color = u64 (1000 + i) } }
    }
    6 => {
      ui.memo 1 version { w = 60 } {
        runs = runs + 1
        ui.paint 77
        ui.cut "a label longer than sixty units" INK ui.Start
      }
      ui.text "NEXT" INK
    }
    7 => {
      ui.memo 1 version { w = 200, h = ui.FILL } {
        runs = runs + 1
        described = 0
        ui.list 2 { w = 200, h = ui.FILL } 10000 24 { i =>
          described = described + 1
          ui.box { color = u64 (100 + i) } { }
        }
      }
    }
    8 => {
      if grabs then ui.grab ()
      grabs = false
      ui.memo 1 version { w = 200 } {
        runs = runs + 1
        let _ = ui.field 3 (ref typed) typedtext { w = 100, h = 20 } INK
      }
    }
    11 => {
      ui.list 20 { w = 300, h = 240 } 1000 100 { i =>
        if i == 1 then {
          ui.list 22 { w = ui.FILL, h = ui.FILL, maxh = 5 } 100 5 { j =>
            ui.box { color = u64 (3000 + j) } { }
          }
        } else ui.box { color = u64 (100 + i) } {
          if i == 0 then {
            ui.list 21 { w = 100, h = 60 } 3 24 { j => ui.box { color = u64 (50 + j) } { } }
          }
        }
      }
    }
    12 => {
      filltext ()
      ui.memo 1 version { w = 60 } { ui.cut "a label longer than sixty units" INK ui.Start }
    }
    13 => {
      if shown then { filltext () }
      ui.memo 1 version { w = 200 } {
        runs = runs + 1
        ui.text "hello world" INK
      }
    }
    14 => {
      for _ in 0..crowd { ui.rect { w = 1, h = 1 } }
      ui.memo 1 version { w = 200 } {
        runs = runs + 1
        for i in 0..10 { ui.rect { w = 1, h = 1, color = u64 (60 + i) } }
      }
    }
    15 => {
      for _ in 0..2 {
        ui.box { row = true, w = ui.FILL, h = 1 } {
          for i in 0..crowd {
            ui.box { w = 1, h = 1, color = u64 (100 + i), clip = true } {
              ui.rect { w = 1, h = 1, color = u64 (900 + i) }
            }
          }
        }
      }
      ui.memo 1 version { w = 200, h = 200 } {
        runs = runs + 1
        ui.list 3 { w = 200, h = 200 } 1000 20 { i => ui.box { color = u64 (2000 + i) } { } }
      }
    }
    16 => {
      ui.rect { w = 200, h = above, color = 5 }
      ui.memo 2 version { w = 200, h = ui.FILL } {
        runs = runs + 1
        firstrow = -1
        ui.list 3 { w = 200, h = ui.FILL } 1000 20 { i =>
          if firstrow < 0 then firstrow = i
          ui.box { color = u64 (2000 + i) } { }
        }
      }
    }
    _ => {
      described = 0
      if bring >= 0 then ui.rowto bring
      bring = -1
      ui.list listkey { w = 300, h = 240 } rowcount 24 { i =>
        described = described + 1
        ui.box { color = u64 (100 + i) } { }
      }
    }
  }
}

-- The put of the BOX whose color is c, in the last description's records.
fn colored c u64 -> std.scene.Node = {
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == std.scene.Box && records[i].n.color == c then return records[i].n
  }
  panic "ui_library: FAILED: no box of that color was put\n"
}

fn shares = {
  mode = 0
  frame ()
  let a = colored 1
  let b = colored 2
  let c = colored 3
  let d = colored 4
  assert a.w == 120 && b.w == 184 && c.w == 280 && a.x == 4 && b.x == 128 && c.x == 316
  assert d.w == 320 && d.x == 140
  assert (colored 5).w == 100 && (colored 6).w == 280 && (colored 7).w == 220
  assert (colored 8).h == 220 && (colored 9).h == 280 && (colored 10).h == 100
  assert (colored 13).w == 25 && (colored 14).w == 250 && (colored 15).w == 25
  print "ui_library: shares of 600 within a minimum and a maximum are " (int a.w) ", " (int b.w) " and " (int c.w) ", a share of at most 320 is in the middle, and two maximums leave the third " (int (colored 6).w) " whichever comes first\n"
}

-- The scroll group the last description put.
fn scroller -> std.scene.Node = {
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == std.scene.Group && records[i].n.flags & std.scene.NODE_SCROLL != 0 then return records[i].n
  }
  panic "ui_library: FAILED: no scroll group was put\n"
}

fn lists = {
  use std.ui std.scene
  mode = 1
  frame ()
  let first = described
  let g = scroller ()
  assert g.contenth == 240000 && g.h == 240 && (colored 100).y == 0 && (colored 124).y == 576
  frame ()
  let own = described
  ui.handle (encode scene.Scrolled { kind = scene.MsgScrolled, node = g.id, scrolly = -24000 })
  assert ui.changed
  frame ()
  let far = described
  assert (colored 1100).y == 24000 && (colored 1092).y == 23808
  ui.handle (encode scene.Scrolled { kind = scene.MsgScrolled, node = g.id, scrolly = -24048 })
  assert !ui.changed
  assert first == 25 && own == 19 && far == 27
  bring = 5000
  again = true
  frame ()
  let there = scroller ()
  assert there.scrolly == -119784 && described == 27 && (colored 5100).y == 120000
  bring = 4995
  frame ()
  assert count == 0
  print "ui_library: a list of 10000 rows described " first ", then " own " at its own height, " far " around row 1000, none for a scroll of two rows, and row 5000 brought into view through a description again\n"
  let t0 = cpuTicks ()
  for _ in 0..20 { frame () }
  print "ui_library: the list's 27 rows of 10000 described, laid out and compared in " ((cpuTicks () - t0) * 1000000 / cpuHz () / 20) " us\n"
}

fn pointer node u32, what std.scene.PointerAction = std.ui.handle (encode std.scene.Pointer { kind = std.scene.MsgPointer, what = what, node = node, button = std.scene.BUTTON_LEFT, x = 4, y = 4 })

fn keeps = {
  mode = 2
  runs = 0
  frame ()
  let press = (colored 9).id
  for _ in 0..4 { frame () }
  assert runs == 1 && std.ui.puts == 0
  version = 1
  frame ()
  assert runs == 2
  frame ()
  assert runs == 2
  pointer press std.scene.PointerEnter
  frame ()
  frame ()
  assert runs == 4
  pointer press std.scene.PointerLeave
  frame ()
  assert runs == 5
  frame ()
  frame ()
  assert runs == 5
  print "ui_library: a kept block was described once in five descriptions, once more for a new version, and at each while the pointer was on its press, which watches it\n"
}

fn comes = {
  use std.scene
  mode = 3
  frame ()
  shown = true
  frame ()
  var group = u32 0
  var puts = 0
  var came = scene.Node { kind = scene.Group }
  var stays = scene.Node { kind = scene.Group }
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == scene.Group then {
      if puts == 0 then came = records[i].n else stays = records[i].n
      group = records[i].id
      puts = puts + 1
    }
  }
  assert puts == 2 && came.y == stays.y + 40 && came.x == stays.x && came.curve == scene.NoCurve && stays.curve == scene.Linear && stays.duration == 200
  assert (colored 11).parent == group && (colored 11).x == 0 && (colored 12).parent == group
  above = 60
  frame ()
  assert count == 1 && records[0].id == group && records[0].n.y == stays.y + 60
  shown = false
  frame ()
  assert count == 1 && !records[0].remove && records[0].id == group && records[0].n.flags & scene.NODE_EXIT != 0 && records[0].n.y == stays.y + 100 && std.ui.deletes == 0
  crowd = 4000
  frame ()
  crowd = 0
  frame ()
  crowd = 4000
  frame ()
  var j = -1
  for i in 0..count { if j < 0 && records[i].id == group then j = i }
  assert j >= 0 && !records[j].remove && records[j].n.kind == scene.Group && records[j + 1].remove && records[j + 1].id == group && !records[j + 2].remove && records[j + 2].id == group && records[j + 2].n.kind == scene.Box
  print "ui_library: a box came in by two puts, moved with what is in it by one, went out by one put with EXIT and no delete, and its id's next node was put and deleted first\n"
}

-- A box with a curve that scrolls: with no height it shows nothing and
-- the scene takes every record; with one, its own BOX is under a group
-- that does not scroll, beside the group that does.
fn scrolls = {
  mode = 4
  room = 10
  frame ()
  room = 40
  frame ()
  let box = colored 5
  var scrolling = u32 0
  var moving = u32 0
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == std.scene.Group then {
      if records[i].n.flags & std.scene.NODE_SCROLL != 0 then scrolling = records[i].id else moving = records[i].id
    }
  }
  assert scrolling != 0 && moving != 0 && box.parent == moving && (scroller ()).parent == moving && (colored 6).parent == scrolling
  assert (scroller ()).scrolly == -270
  room = 10
  frame ()
  print "ui_library: a box that moves and scrolls keeps its own box out of what scrolls, and with no height sends nothing the scene refuses\n"
}

-- A box that goes out with a clip box and a cell's picture in it: the
-- picture goes at once, so the cell has one when the box is shown again
-- while it goes; and when other nodes take the ids of what went, the
-- scene holds what the kit holds and nothing else.
fn leaves = {
  mode = 5
  crowd = 0
  shown = true
  frame ()
  let _, one = held 7
  shown = false
  frame ()
  assert count == 2 && records[0].remove && records[0].n.kind == std.scene.Cell && !records[1].remove && records[1].n.flags & std.scene.NODE_EXIT != 0
  let _, none = held 7
  shown = true
  frame ()
  let _, again = held 7
  assert one == 1 && none == 0 && again == 1
  shown = false
  frame ()
  crowd = 4000
  frame ()
  crowd = 0
  frame ()
  crowd = 4000
  frame ()
  crowd = 0
  frame ()
  crowd = 4000
  frame ()
  let nodes, _ = held 7
  assert nodes == kept ()
  crowd = 0
  frame ()
  print "ui_library: a cell's picture in a box that went out went at once, and after other nodes took its ids the scene holds the kit's " (kept ()) " nodes and no other\n"
}

-- Fill the description's byte budget with instances of one cached line.
-- These checks exercise text admission, including the last cut line.
fn filltext = {
  for _ in 0..std.ui.latin.TEXTMAX / 1024 + 1 {
    std.ui.key 901
    std.ui.text long[0..1024] INK
  }
}

-- What a kept block stands with: a line cut to its width keeps its
-- dots and a box its paint, so a description that keeps it sends
-- nothing; a list in it is asked for rows when the window grows; and a
-- field in it takes the keys a grab gives it. That description runs
-- the block twice: for the grab, and once more for the room the field
-- has, which the layout says the first time it has the keys
-- (std.ui.edit.roomed).
-- The admission limit counts UTF-8 bytes. Four bytes per glyph exercise
-- the same cut offsets with fewer positioned glyphs in the test cell.
fn stands = {
  use std.ui std.scene
  mode = 6
  runs = 0
  version = 10
  frame ()
  frame ()
  frame ()
  assert runs == 1 && count == 0
  mode = 7
  version = 11
  runs = 0
  frame ()
  frame ()
  frame ()
  let before = runs
  let rows = described
  ui.handle (encode scene.Info { kind = scene.MsgInfo, w = 800, h = 1200 })
  frame ()
  frame ()
  frame ()
  assert before == 1 && runs == 2 && described > rows
  ui.handle (encode scene.Info { kind = scene.MsgInfo, w = 800, h = 400 })
  mode = 12
  version = 13
  for _ in 0..7500 { for b in "𐐀" { push long b } }
  frame ()
  frame ()
  mode = 8
  version = 12
  runs = 0
  frame ()
  frame ()
  assert runs == 1 && ui.focus == 0
  grabs = true
  frame ()
  assert runs == 3 && ui.focus != 0
  frame ()
  assert runs == 4 && ui.focus != 0
  ui.letgo ()
  print "ui_library: a kept block kept a cut line's dots and its box's paint, described its list again when the window grew, and gave its field the keys\n"
}

-- A block is not kept where the description ran out of room in it,
-- and is described again in the next: one whose text was cut past
-- what a description may say, and one that had no room for its last
-- elements. A list
-- in a block that was kept while the list had no node, in a
-- description past the scene's nodes or under a box that left it no
-- height, is still a list when it gets one: it is described at its
-- own height then, and again when the wheel takes it past its rows.
-- One that was scrolled when its node went is described from its top
-- at the description after, where a node it gets will start.
fn fits = {
  mode = 13
  version = 14
  shown = true
  runs = 0
  frame ()
  shown = false
  frame ()
  frame ()
  assert runs == 2
  mode = 14
  version = 15
  crowd = 4088
  runs = 0
  frame ()
  crowd = 0
  frame ()
  frame ()
  assert runs == 2
  mode = 15
  version = 16
  crowd = 700
  runs = 0
  frame ()
  assert std.ui.dropped > 0
  crowd = 0
  frame ()
  let g = scroller ()
  frame ()
  frame ()
  assert runs == 2
  std.ui.handle (encode std.scene.Scrolled { kind = std.scene.MsgScrolled, node = g.id, scrolly = -4000 })
  frame ()
  assert runs == 3
  mode = 16
  version = 17
  above = 400
  runs = 0
  frame ()
  above = 200
  frame ()
  let h = scroller ()
  frame ()
  frame ()
  assert runs == 2
  std.ui.handle (encode std.scene.Scrolled { kind = std.scene.MsgScrolled, node = h.id, scrolly = -4000 })
  frame ()
  assert runs == 3 && firstrow > 0
  above = 400
  frame ()
  frame ()
  above = 200
  frame ()
  assert runs == 4 && firstrow == 0
  frame ()
  frame ()
  assert runs == 5
  above = 0
  print "ui_library: a kept block was described again after a description that cut its text and one that left elements of it out, and its list asked for rows after one whose nodes the scene did not all hold and one that gave it no height\n"
}

-- A list finds its rows: a row asked into view in a list not laid out
-- before is in view once it is; a list whose rows became fewer than it
-- was scrolled past describes those it has, at once; and one longer
-- than a scene's numbers go to stops there, and the scene takes it.
fn finds = {
  mode = 9
  listkey = 5
  rowcount = 40
  bring = 35
  frame ()
  let g = int (scroller ()).id
  frame ()
  frame ()
  assert std.ui.sent[g].n.scrolly == -624 && !std.ui.changed
  listkey = 6
  rowcount = 10000
  bring = 9000
  frame ()
  frame ()
  rowcount = 10
  frame ()
  assert described == 10
  let few = described
  listkey = 7
  rowcount = 1000000
  frame ()
  assert (scroller ()).contenth <= 16777216
  mode = 11
  frame ()
  var outer = f32 0
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == std.scene.Group && records[i].n.h == 240 then outer = records[i].n.contenth
  }
  assert outer == 100000 && (colored 3019).y == 95
  print "ui_library: a row asked into view in a new list is in view, a list scrolled past its rows describes the " few " it has, and a list of a million rows stops where the scene's numbers do\n"
}

-- A press that says how it looks hovered and pressed, with an icon and
-- a label that change with it: its box is under a group that says
-- STATES and is told nothing of the pointer's coming and going, and the
-- looks are sent once, as states' records after the nodes, then only
-- the one that changed, and one with no fields for a look taken back.
-- The scene takes each for the nodes it has.
fn looks = {
  use std.ui std.scene
  mode = 10
  frame ()
  var group = u32 0
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == scene.Group && records[i].n.flags & scene.NODE_STATES != 0 then group = records[i].id
  }
  let box = colored 31
  assert group != 0 && box.parent == group && box.x == 0 && box.flags == scene.NODE_INPUT | scene.NODE_QUIET
  assert ui.nstates == 4
  var colors = 0
  var sources = 0
  for i in 0..ui.nstates {
    let st = ui.stateouts[i]
    if st.fields == scene.STATE_COLOR then colors = colors + 1
    if st.fields == scene.STATE_SOURCE then sources = sources + 1
    if st.id == box.id then {
      assert st.color == (if st.state == scene.STATE_HOVER then u64 32 else 33)
      assert scene.store.state 0 st == scene.NoReason
    }
  }
  assert colors == 3 && sources == 1
  frame ()
  assert ui.nstates == 0 && count == 0
  presses = 35
  frame ()
  assert ui.nstates == 1 && ui.stateouts[0].id == box.id && ui.stateouts[0].state == scene.STATE_PRESS && ui.stateouts[0].color == 35 && count == 0
  hovers = 0
  frame ()
  assert ui.nstates == 1 && ui.stateouts[0].state == scene.STATE_HOVER && ui.stateouts[0].fields == 0
  assert scene.store.state 0 ui.stateouts[0] == scene.NoReason
  print "ui_library: a press's looks went as four states' records after its nodes, then none, then the one that changed and one taken back\n"
  mode = 17
  version = 30
  runs = 0
  frame ()
  assert groups () == 1 && ui.nstates == 1
  frame ()
  assert runs == 1 && count == 0 && ui.nstates == 0
  mode = 18
  frame ()
  assert groups () == 600 && ui.nstates == 1200
  mode = 19
  frame ()
  assert ui.nstates == 0
  mode = 20
  frame ()
  assert ui.nstates == 1 && ui.stateouts[0].color == 64 && (colored 0).w == 20 && groups () == 1
  mode = 21
  frame ()
  let inner = colored 68
  assert groups () == 1 && (colored 67).parent == 0 && inner.parent != 0 && inner.flags == scene.NODE_INPUT | scene.NODE_QUIET && (colored 72).flags == scene.NODE_INPUT
  mode = 22
  version = 31
  runs = 0
  frame ()
  assert groups () == 1 && ui.nstates == 1 && ui.stateouts[0].color == 78 && ui.nlookers == 1
  frame ()
  assert runs == 1 && count == 0 && ui.nstates == 0 && ui.nlookers == 1
  print "ui_library: a look named in a kept block keeps its press a group, 1200 nodes have looks, a look after a text that was lost is no one's, a box with no fill has its look and one in no press none, and a press in a press is the group its own looks make it, and a look after a kept block is its last text's, kept or not, and at a description's start no one's\n"
}

-- How many groups that say STATES the last description put.
fn groups -> int = {
  var n = 0
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == std.scene.Group && records[i].n.flags & std.scene.NODE_STATES != 0 then n = n + 1
  }
  n
}

-- How many lines of the description just made say n bytes.
fn saying n int -> int = {
  use std.ui.latin
  var found = 0
  for j in 0..latin.lines.len {
    if latin.lines[j].stamp == latin.generation && latin.lines[j].run.source.len == n then found = found + 1
  }
  found
}

-- Changing text eventually collects its old runs. Kept elements retain
-- their runs even if a press uses the same key, while a block too large
-- for the remaining text budget is still described anew. Two different
-- 16-byte labels have the same FNV-1a hash at the same weight.
-- At this width x fits before the dots but its trailing mark and gap
-- do not. Leave both out so the title never loses just the accent.
fn reshapes = {
  use std.ui.latin
  mode = 23
  for _ in 0..200 { push label 97 }
  for round in 0..4000 {
    label[round % 200] = byte (97 + round % 26)
    label[(round + 7) % 200] = byte (65 + round % 26)
    frame ()
    assert latin.charged - latin.livecost < latin.STALE + 401 || round == 0
  }
  mode = 24
  version = 40
  runs = 0
  frame ()
  frame ()
  assert runs == 1 && count == 0
  frame ()
  assert runs == 1 && count == 0
  mode = 25
  version = 41
  runs = 0
  before = 0
  frame ()
  frame ()
  assert runs == 1 && saying 20000 == 1 && latin.said == 40000
  before = 30000
  frame ()
  assert runs == 2 && latin.textcut && saying 30000 == 1 && saying 20000 == 1 && saying 15536 == 1
  mode = 26
  version = 42
  runs = 0
  before = 0
  frame ()
  frame ()
  assert runs == 1 && saying 24 == 1
  before = 1
  frame ()
  assert runs == 1 && saying 19 == 1 && saying 24 == 1
  frame ()
  assert runs == 1 && saying 19 == 1 && saying 24 == 1
  before = 0
  frame ()
  frame ()
  assert runs == 1 && saying 24 == 1 && latin.visits.len == 1
  before = 2
  frame ()
  frame ()
  assert runs == 1 && saying 24 == 1 && latin.visits.len == 1
  before = 1
  frame ()
  assert runs == 1 && saying 19 == 1 && saying 24 == 1
  mode = 48
  let start = latin.shapes
  frame ()
  assert latin.shapes == start + 5
  var shortened = false
  for j in 0..count {
    let n = records[j].n
    if n.kind == std.scene.GlyphRun && n.saidsize == 6 then {
      assert n.textsize == n.saidsize + u32 (6 * std.scene.PLACEMENT)
      shortened = true
    }
  }
  assert shortened
  let a = "b3d9b9d2f2727257"
  let b = "09b11c4fb62316fc"
  let h = latin.fingerprint a 0
  assert h == latin.fingerprint b 0
  let first = latin.lineof a 0 0 h
  let other = latin.lineof b 0 0 h
  assert first >= 0 && other >= 0 && first != other
  assert latin.lineof a (-1) 0 (latin.fingerprint a (-1)) >= 0
  latin.rowsfor first 1
  let spaced = latin.lineof a 0 20 h
  assert spaced >= 0 && spaced != first
  let extra = (a.len - 1) * 41
  assert latin.lines[spaced].run.advance == latin.lines[first].run.advance + extra
  let rowbase = latin.lines[first].rowbase
  let held = latin.rowtable.len
  let narrow = copy latin.rowtable[rowbase..rowbase + latin.lines[first].rows]
  latin.rowsfor first 2000
  assert latin.lines[first].rows == 1 && narrow.len > 1
  for _ in 0..20 {
    latin.rowsfor first 1
    latin.rowsfor first 2000
  }
  latin.rowsfor first 1
  assert latin.rowtable.len == held && latin.lines[first].rowbase == rowbase
  assert latin.lines[first].rows == narrow.len
  for i in 0..narrow.len {
    assert latin.rowtable[rowbase + i].end == narrow[i].end && latin.rowtable[rowbase + i].next == narrow[i].next
  }
  frame ()
  assert latin.shapes == start + 5
  print "ui_library: 4000 label edits kept bounded storage, kept text shared identical lines across keys, and a hash collision kept each text its own run\n"
}

-- The put of the nth SURFACE in the last description's records.
fn surface nth int -> std.scene.Node = {
  var seen = 0
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == std.scene.Surface then {
      if seen == nth then return records[i].n
      seen = seen + 1
    }
  }
  panic "ui_library: FAILED: no such surface was put\n"
}

-- Whether the last description's records delete node id.
fn deleted id u32 -> bool = {
  for i in 0..count { if records[i].remove && records[i].id == id then return true }
  false
}

-- Whether the last description put node id.
fn put id u32 -> bool = {
  for i in 0..count { if !records[i].remove && records[i].id == id then return true }
  false
}

-- The scene's node id's lifetime, which a node made anew does not keep
-- (std.scene.store, lastlifetime): 0 when the scene has no such node.
fn life id u32 -> u64 = {
  let i = std.scene.store.nodeof 0 id
  if i < 0 then 0 else std.scene.store.nodes[i].lifetime
}

-- The last description's states' records, which the scene takes.
fn styled = {
  use std.ui
  for i in 0..ui.nstates { assert std.scene.store.state 0 ui.stateouts[i] == std.scene.NoReason }
}

-- The compositor says surface id was ended.
fn ends id u32 = std.ui.message (encode std.scene.Ended { kind = std.scene.MsgEnded, node = id })

-- How many surfaces the last description's records put.
fn surfacesput -> int = {
  var n = 0
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == std.scene.Surface then n = n + 1
  }
  n
}

-- Menus at the scene's count of surfaces (std.ui, "Menus"), each record
-- taken by the scene, which refuses a fifth surface. Five menus at once
-- are four surfaces, and so are five deep; the log says which is not
-- shown. Three deep under an anchor whose key changed are three new
-- surfaces after the old ones' deletes, where the old and the new
-- together are more than the scene takes. A menu whose anchor scrolls
-- hangs from the group the anchor is in, at the anchor's bottom. One
-- the compositor ended while a description's records were written is
-- read by the next description, unless that one closed it. A menu under a box that went out
-- by a motion went at once, and with one delete what was in it, a menu
-- and a cell's picture. And an end is read in its turn: a click on the
-- menu's opener after it opens the menu anew, where the opener's
-- program turns over an open the end has set false, and a click on a
-- row before it is the row's.
-- An end that comes when every button and key the kit holds waits
-- has room of its own: the menu closes when the clicks are read.
-- A sweep before the puts, which more menus than the scene holds
-- need: a box that loses its clip's group, around a box that stays
-- and loses its second rect, while three menus go and two come. The
-- group that goes is left for the sweep after the puts, the rect's
-- delete is one the scene takes, and what stayed is where it was.
fn manymenus = {
  use std.scene.store std.scene std.ui
  mode = 30
  menuopen = true
  frame ()
  assert surfacesput () == 4 && store.surfaces 0 == 4
  frame ()
  assert count == 0
  menuopen = false
  frame ()
  assert store.surfaces 0 == 0
  mode = 31
  levels = 5
  menuopen = true
  frame ()
  assert surfacesput () == 4 && store.surfaces 0 == 4
  levels = 3
  frame ()
  assert surfacesput () == 0 && store.surfaces 0 == 3
  anchorkey = 1
  frame ()
  assert records[0].remove && surfacesput () == 3 && store.surfaces 0 == 3
  menuopen = false
  frame ()
  assert store.surfaces 0 == 0
  mode = 32
  above = 0
  menuopen = true
  frame ()
  var scroll = scene.Node { kind = scene.Group }
  for i in 0..count {
    if !records[i].remove && records[i].n.flags & scene.NODE_SCROLL != 0 then scroll = records[i].n
  }
  let hangs = surface 0
  assert scroll.id != 0 && scroll.h == 100 && hangs.parent == scroll.parent && hangs.x == scroll.x && hangs.y == scroll.y + 100 && hangs.w == 100
  above = 1
  endduring = hangs.id
  frame ()
  assert count > 0 && endduring == 0 && menuopen && store.surfaces 0 == 1
  frame ()
  assert !menuopen && deleted hangs.id && store.surfaces 0 == 0
  frame ()
  assert count == 0
  menuopen = true
  frame ()
  let closes = surface 0
  menuopen = false
  endduring = closes.id
  frame ()
  assert endduring == 0 && deleted closes.id && store.surfaces 0 == 0
  menuopen = true
  frame ()
  assert menuopen && store.surfaces 0 == 1
  frame ()
  assert menuopen && count == 0
  menuopen = false
  frame ()
  mode = 34
  menuopen = true
  inner = false
  frame ()
  let outside = surface 0
  inner = true
  frame ()
  let inside = surface 0
  assert inside.parent == outside.id && inside.x == 100 && inside.y == 0 && !store.isended 0 outside.id && store.surfaces 0 == 2
  menuopen = false
  inner = false
  frame ()
  assert store.surfaces 0 == 0
  mode = 33
  shown = true
  menuopen = true
  frame ()
  let leaves = surface 0
  shown = false
  frame ()
  var exits = 0
  for i in 0..count {
    if !records[i].remove && records[i].n.flags & scene.NODE_EXIT != 0 then exits = exits + 1
  }
  assert exits == 1 && deleted leaves.id && records[0].remove && records[0].id == leaves.id && store.surfaces 0 == 0
  menuopen = false
  mode = 35
  shown = true
  menuopen = true
  inner = true
  frame ()
  let outer = surface 0
  let _, pictured = held 7
  assert store.surfaces 0 == 2 && pictured == 1
  shown = false
  frame ()
  var removes = 0
  for i in 0..count { if records[i].remove then removes = removes + 1 }
  let _, unpictured = held 7
  assert removes == 1 && records[0].remove && records[0].id == outer.id && store.surfaces 0 == 0 && unpictured == 0
  shown = true
  frame ()
  assert store.surfaces 0 == 2
  shown = false
  frame ()
  menuopen = false
  inner = false
  frame ()
  mode = 36
  menuopen = true
  picked = 0
  frame ()
  let opener = colored 82
  let first = surface 0
  ends first.id
  pointer opener.id scene.PointerDown
  pointer opener.id scene.PointerUp
  frame ()
  assert !menuopen && deleted first.id && store.surfaces 0 == 0
  frame ()
  let second = surface 0
  let row = colored 83
  assert menuopen && second.id != first.id && store.surfaces 0 == 1 && picked == 0
  pointer row.id scene.PointerDown
  pointer row.id scene.PointerUp
  ends second.id
  frame ()
  assert picked == 1 && !menuopen && deleted second.id && store.surfaces 0 == 0
  menuopen = true
  frame ()
  assert menuopen && store.surfaces 0 == 1
  let third = surface 0
  let idle = colored 84
  frame ()
  assert menuopen && count == 0
  picked = 0
  for _ in 0..63 {
    pointer idle.id scene.PointerDown
    pointer idle.id scene.PointerUp
  }
  pointer idle.id scene.PointerDown
  ends third.id
  for _ in 0..4 {
    var letter = scene.Key { kind = scene.MsgKey, code = 30, value = scene.KeyDown, logical = 97, textsize = 1 }
    letter.text[0] = 97
    ui.handle (encode letter)
  }
  pointer idle.id scene.PointerUp
  var reads = 0
  var went = false
  while ui.due () && reads < 200 {
    frame ()
    if deleted third.id then went = true
    reads = reads + 1
  }
  assert picked == 63 && !menuopen && went && store.surfaces 0 == 0 && ui.held == 0
  frame ()
  mode = 37
  inner = true
  firstmenu = 0
  menus = 3
  for i in 0..5 { opens[i] = true }
  frame ()
  let stays = colored 85
  let lost = colored 86
  let same = colored 87
  let over = store.nodes[store.nodeof 0 same.parent].n.parent
  let born = life same.id
  let bornnext = life stays.id
  assert store.surfaces 0 == 3 && over != 0
  inner = false
  firstmenu = 3
  menus = 2
  frame ()
  assert store.surfaces 0 == 2 && deleted over && deleted lost.id && store.nodeof 0 lost.id < 0
  assert life same.id == born && !put same.id && life stays.id == bornnext && put stays.id && !deleted stays.id && put same.parent
  for i in 0..5 { opens[i] = false }
  menus = 0
  frame ()
  assert store.surfaces 0 == 0
  mode = 38
  plain = false
  menus = 4
  for i in 0..5 { opens[i] = true }
  frame ()
  let was = surface 0
  let box = colored 42
  assert store.surfaces 0 == 4
  plain = true
  menus = 5
  frame ()
  assert store.surfaces 0 == 4 && deleted was.id && store.nodeof 0 box.id >= 0
  for i in 0..5 { opens[i] = false }
  plain = false
  menus = 0
  frame ()
  assert store.surfaces 0 == 0
  print "ui_library: five menus at once and five deep were four surfaces, three deep under an anchor whose key changed went before the three that came, a menu under a box that scrolls hung from the box's place and one in a menu that scrolls from that menu's surface, one ended while a description was sent was closed by the next and one ended while its own close was sent closed nothing, one under a box that went out by a motion went at once with the menu and the cell's picture in it by one delete, and a click after a menu's end opened it anew where one before it was its row's, an end that came behind 127 waiting inputs and a button down closed its menu and left the button's release its slot, as four keys after it did, which were lost, a sweep before the puts deleted a group over a node that stays, which was first put under the root and was not made anew, with a delete of its own for what went under it, and a menu that became a plain box of its key gave up its surface before a fifth menu's was put\n"
}

-- A sweep before the puts takes nothing that stays under a node that
-- goes (std.ui, lifted): the ids all taken, and more surfaces than the
-- scene takes. And a description two nodes past the ids shows all but
-- two.
fn lifts = {
  use std.scene.store std.ui std.scene
  mode = 39
  shown = true
  inner = false
  wrap = false
  odd = false
  crowd = 0
  frame ()
  let under = colored 87
  let goes = colored 86
  let out = (colored 21).parent
  let born = life under.id
  odd = (ui.NODES - kept ()) % 2 == 1
  crowd = (ui.NODES - kept ()) / 2
  frame ()
  assert ui.dropped == 0 && kept () == ui.NODES
  shown = false
  frame ()
  assert ui.dropped == 0 && (colored 90).id == out && life under.id == born && !put under.id && store.nodeof 0 goes.id >= 0
  inner = true
  frame ()
  assert deleted goes.id && life under.id == born
  inner = false
  wrap = true
  frame ()
  let nodes, _ = held 0
  assert ui.dropped == 2 && kept () == ui.NODES && nodes == ui.NODES && life under.id == born
  frame ()
  assert ui.dropped == 2 && kept () == ui.NODES && count == 0
  wrap = false
  crowd = 0
  odd = false
  frame ()
  mode = 40
  inner = true
  plain = false
  firstmenu = 0
  menus = 3
  for i in 0..5 { opens[i] = true }
  frame ()
  styled ()
  let look = colored 82
  let tail = scroller ()
  let bornlook = life look.id
  let borntail = life tail.id
  assert store.styles[2 * store.nodeof 0 look.id].fields == scene.STATE_COLOR && tail.scrolly == -150
  ui.handle (encode scene.Scrolled { kind = scene.MsgScrolled, node = tail.id, scrolly = -20 })
  frame ()
  inner = false
  plain = true
  firstmenu = 3
  menus = 2
  frame ()
  styled ()
  assert store.surfaces 0 == 2 && life look.id == bornlook && life tail.id == borntail
  assert store.styles[2 * store.nodeof 0 look.id].fields == 0 && (scroller ()).scrolly == -20 && ui.sent[int tail.id].n.scrolly == -20
  print "ui_library: with every id taken a box that went out by a motion over a box that stays left that box and what is in it in the scene, though its id went to a new node, a box that began to scroll and to move two nodes past the ids showed all but two, and under a group that went before the puts a press's look was taken back and a box that follows its tail stayed where it was scrolled to\n"
}

-- Four menus open and every id taken; then a fifth, described before
-- them, opens while ten nodes go. The first naming has no id for its
-- surface and keeps the four; the second has one, and the four keep
-- their places still: the fifth is the one not shown, and no surface
-- past the scene's four is put, which the scene would refuse (frame).
-- At the next description, which has ids, the menus are counted in the
-- order described, as always: the last one goes and the first shows.
fn fifth = {
  use std.scene.store std.ui
  mode = 41
  crowd = 0
  odd = false
  for i in 0..5 { opens[i] = false }
  frame ()
  for i in 1..5 { opens[i] = true }
  frame ()
  let last = (colored 48).parent
  let born = life last
  assert store.surfaces 0 == 4
  odd = (ui.NODES - kept ()) % 2 == 1
  crowd = (ui.NODES - kept ()) / 2
  frame ()
  assert ui.dropped == 0 && kept () == ui.NODES && store.surfaces 0 == 4 && born != 0
  opens[0] = true
  crowd = crowd - 5
  frame ()
  assert store.surfaces 0 == 4 && ui.heldmenus == 4 && ui.lostmenus == 1 && life last == born && !deleted last
  frame ()
  assert store.surfaces 0 == 4 && ui.heldmenus == 4 && ui.lostmenus == 1 && deleted last && (colored 44).id != 0
  for i in 0..5 { opens[i] = false }
  crowd = 0
  odd = false
  frame ()
  assert store.surfaces 0 == 0
  print "ui_library: with every id taken and four menus open, a fifth described before them was the one not shown, and no fifth surface was put; at the next description the last was\n"
}

-- Menus and shadows (std.ui, "Menus"). A menu is a surface under its
-- anchor's left end, as wide as the anchor when it asks to fill, as
-- high as what is in it, its shadow a box with a blur behind its own;
-- the column the anchor is in is laid out as if the menu were not
-- there, and so is the anchor, which leaves no gap for it. A menu described in a menu is beside its anchor, its first
-- row level with it. One the compositor ended is not described again,
-- its nodes go and its open is false, also for what the program said
-- of it before the menu, and an ENDED that names no surface changes
-- nothing. A menu opened again is a surface anew. A
-- kept block that holds an ended menu is described anew. And a box
-- that clips, moves and has a shadow keeps the shadow out of its clip,
-- and a shadow whose blur alone changed is put again.
fn floats = {
  use std.scene.store std.scene
  mode = 27
  frame ()
  let anchor = colored 40
  assert store.surfaces 0 == 0
  menuopen = true
  frame ()
  let menu = surface 0
  let shadow = colored 43
  let own = colored 42
  assert count == 6 && (colored 53).w == 10 && menu.parent == anchor.parent && menu.x == anchor.x && menu.y == anchor.y + 24 && menu.w == 120 && menu.h == 64
  assert shadow.parent == menu.id && shadow.blur == 10 && shadow.x == 0 && shadow.y == 4 && shadow.w == 120 && shadow.h == 64 && shadow.radii[0] == 0 && shadow.radii[2] == 6
  assert own.parent == menu.id && own.x == 0 && own.y == 0 && own.blur == 0 && (colored 45).y == 32 && store.surfaces 0 == 1
  assert own.radii[0] == 0 && own.radii[1] == 0 && own.radii[2] == 6 && own.radii[3] == 6
  inner = true
  frame ()
  let beside = surface 0
  assert count == 3 && beside.parent == menu.id && beside.x == 120 && beside.y == 28 && beside.w == 90 && beside.h == 36 && store.surfaces 0 == 2
  ends own.id
  frame ()
  assert count == 0 && menuopen && inner
  ends beside.id
  frame ()
  assert !inner && menuopen && count == 1 && deleted beside.id && store.surfaces 0 == 1
  frame ()
  assert count == 0 && !inner
  inner = true
  frame ()
  assert count == 3 && (surface 0).x == 120 && store.surfaces 0 == 2
  ends menu.id
  frame ()
  assert !menuopen && deleted menu.id && store.surfaces 0 == 0 && (colored 54).w == 10
  frame ()
  assert count == 0 && !menuopen
  mode = 28
  version = 50
  runs = 0
  inner = false
  menuopen = true
  frame ()
  let kept = surface 0
  assert (colored 40).h == 10 && kept.y == (colored 40).y + 10
  frame ()
  frame ()
  assert runs == 1 && count == 0 && kept.w == 150 && kept.h == 28
  ends kept.id
  frame ()
  assert runs == 2 && !menuopen && deleted kept.id && store.surfaces 0 == 0
  frame ()
  assert runs == 2 && count == 0
  mode = 29
  above = 0
  frame ()
  let cast = colored 51
  let box = colored 50
  var clip = scene.Node { kind = scene.Group }
  var moving = scene.Node { kind = scene.Group }
  for i in 0..count {
    if !records[i].remove && records[i].n.kind == scene.Group && records[i].id == cast.parent then moving = records[i].n
    if !records[i].remove && records[i].n.kind == scene.Group && records[i].n.parent == cast.parent then clip = records[i].n
  }
  assert cast.blur == 8 && cast.parent == box.parent && moving.w == 0 && moving.h == 0 && moving.curve == scene.Linear && clip.w == 100 && clip.h == 50 && (colored 52).parent == clip.id
  above = 4
  frame ()
  assert count == 1 && (colored 51).blur == 12
  print "ui_library: a menu was a surface under its anchor that took no room in its column, its top corners square as asked, its shadow a blurred box of that shape behind it, a menu in it beside its row; one the compositor ended went with its nodes and its open, a kept block that held it described anew; and a clip did not cut its own box's shadow\n"
}
