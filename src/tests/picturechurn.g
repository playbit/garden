-- tests.picturechurn: pictures of a client's own shown and let go
-- (cell/scene.h, SCENE_MSG_RELEASE; std.ui.picture), from a client
-- beside the compositor, whose table holds 192 resources and which
-- holds 64 MiB of one client's: 400 pictures of 64 by 32 pixels, each
-- sent, named by the one box and presented, and the one before let go,
-- before that present in every other round and after it in the rest;
-- then pictures of 2 MiB never let go until the compositor has room for
-- no more, one of them let go while the box shows it, which keeps its
-- room until the box shows it no more, those let go, and 40 more of
-- them each let go unshown. The same bytes sent twice are one picture.
-- Then what a picture costs the compositor's frame at two sizes
-- (docs/measurements/ui-pictures.md).
--   ./run.sh incognito=1 compositor=0 gpu=2 _build/apps/compositor.g.bin \
--     _build/tests/picturechurn.g.bin _build/apps/gpu.bin
-- run: picturechurn: 400 pictures, each shown and let go as the next was, before its present or after, were none refused; of pictures of 2 MiB never let go 32 were taken and the next refused for no room, 64 MiB held, while one's bytes sent again were the one held; the last small one, let go and shown no more, was refused when let go again; one let go while the box showed it kept its room until the box showed it no more; and with the 32 let go, the one sent twice by its one release, 40 more, each let go unshown, were none refused
-- run: picturechurn: a frame that showed a new picture of 512 by 512 was composited in <n> us at the least of 12 and <n> at their median, and one that showed the picture it had in <n> and <n> us; of 2560 by 1600 in <n> and <n> us, and <n> and <n> us
const W int = 64

const H int = 32
const ROUNDS int = 400
const BIGW int = 1024
const BIGH int = 512
const BIG int = 40

-- How many pictures of 2 MiB a client's 64 MiB hold.
const FULL int = 32

-- Picture i, of w by h pixels of one color that no other has, sent to
-- the compositor.
fn sends out wchan std.scene.Msg, i int, w int, h int -> std.ui.picture.Picture = {
  let object = try memcreate (w * h * 4)
  let px = try map object
  for p in 0..w * h {
    px[p * 4] = byte (i % 256)
    px[p * 4 + 1] = byte (i / 256)
    px[p * 4 + 2] = 128
    px[p * 4 + 3] = 255
  }
  std.ui.picture.send out (clone object) px w h
}

-- The one box put as picture p, the whole of it.
fn shows bytes view byte, p std.ui.picture.Picture = {
  var n = std.scene.Node { id = 1, kind = std.scene.Box, w = f32 W, h = f32 H, paint = std.scene.ImagePaint, resource = p.name }
  n.source[2] = f32 p.w
  n.source[3] = f32 p.h
  std.scene.put bytes n ""
}

-- The one box put with a color, so that it names no picture.
fn colors bytes view byte = std.scene.put bytes std.scene.Node { id = 1, kind = std.scene.Box, w = f32 W, h = f32 H, color = 0x3C003C003C003C00 } ""

-- Round i, a present and its frame: the compositor has read the ring
-- and every message sent before the present by then, and each refusal
-- of a resource it said came before the frame. An INFO asked and
-- answered would not do for that: the compositor sends one unasked
-- when the display's period changes, as a browser tab's does half a
-- second in. Through ROUNDS - 1 a picture's round, the one before let
-- go before the present or after it. From ROUNDS on, a step a round:
--   0             the last picture let go, the box put with a color
--   1 .. FULL     a large picture kept; the box shows the first
--   FULL + 1      one more, which has no room
--   FULL + 2      the last small picture let go again
--   FULL + 3      the second large one's bytes sent again
--   FULL + 4      the first let go while the box shows it, and one
--                 more sent, which has no room yet
--   FULL + 5      the box put with a color
--   FULL + 6      one more, which has the first one's room
--   .. FULL*2 + 6 the FULL let go, one a round, since the Channel
--                 holds 16 messages the compositor has not taken
--   FULL*2 + 7    the second let go again
-- and BIG rounds of a large picture let go at once.
fn main = {
  use std.scene std.ui.picture
  let ring = try memcreate scene.RING_SIZE
  let bytes = try map ring
  store bytes 0 scene.Ring { magic = scene.RING_MAGIC, size = u32 scene.RING_SIZE }
  let out, inbox = endpoint scene.Msg
  try sendraw out (encode scene.Up { kind = scene.MsgRing, tag = 1 }) (Some ring)
  var last = picture.Picture { }
  var kept = arr 32 picture.Picture
  for i in 0..ROUNDS + FULL * 2 + 8 + BIG {
    let step = i - ROUNDS
    var next = last
    var want = scene.NoReason
    if step < 0 then {
      next = sends (clone out) i W H
      shows bytes next
      if i > 0 && i % 2 == 0 then picture.release (clone out) last
    } else if step == 0 then {
      picture.release (clone out) last
      colors bytes
    } else if step <= FULL then {
      kept[step - 1] = sends (clone out) i BIGW BIGH
      if step == 1 then shows bytes kept[0]
    } else if step == FULL + 1 then {
      let _ = sends (clone out) i BIGW BIGH
      want = scene.BadFull
    } else if step == FULL + 2 then {
      picture.release (clone out) last
      want = scene.BadResource
    } else if step == FULL + 3 then {
      let again = sends (clone out) (ROUNDS + 2) BIGW BIGH
      assert scene.samename again.name kept[1].name
    } else if step == FULL + 4 then {
      picture.release (clone out) kept[0]
      let _ = sends (clone out) i BIGW BIGH
      want = scene.BadFull
    } else if step == FULL + 5 then colors bytes else if step == FULL + 6 then kept[0] = sends (clone out) i BIGW BIGH else if step <= FULL * 2 + 6 then picture.release (clone out) kept[step - FULL - 7] else if step == FULL * 2 + 7 then {
      picture.release (clone out) kept[1]
      want = scene.BadResource
    } else picture.release (clone out) (sends (clone out) i BIGW BIGH)
    try send out (encode scene.Up { kind = scene.MsgPresent })
    if step < 0 then {
      if i % 2 == 1 then picture.release (clone out) last
      last = next
    }
    var refused = 0
    var reason = scene.NoReason
    var heard = false
    while !heard {
      let m = try recv inbox
      let k = try scene.kind m
      if k == scene.MsgFrame then {
        scene.tail = int (try decode scene.Frame m).tail
        heard = true
      }
      if k == scene.MsgRefused then {
        let r = try decode scene.Refused m
        if r.what != scene.RefusedResource then {
          print "picturechurn: FAILED: round " i ": the compositor refused " (u32 r.what) " seq " r.seq " for reason " (u32 r.reason) "\n"
          panic "picturechurn: FAILED: a refusal that is no resource's\n"
        }
        refused = refused + 1
        reason = r.reason
      }
    }
    if refused != (if want == scene.NoReason then 0 else 1) || reason != want then {
      print "picturechurn: FAILED: round " i ": " refused " resources refused, the last for reason " (u32 reason) " where " (u32 want) " was to be\n"
      panic "picturechurn: FAILED: a resource refused, or one not refused, or for another reason\n"
    }
  }
  print "picturechurn: " ROUNDS " pictures, each shown and let go as the next was, before its present or after, were none refused; of pictures of 2 MiB never let go " FULL " were taken and the next refused for no room, 64 MiB held, while one's bytes sent again were the one held; the last small one, let go and shown no more, was refused when let go again; one let go while the box showed it kept its room until the box showed it no more; and with the " FULL " let go, the one sent twice by its one release, " BIG " more, each let go unshown, were none refused\n"
  costs out inbox bytes
}

-- How many frames of each kind a cost is taken from.
const COSTED int = 12

-- What a picture costs the compositor's frame at two sizes
-- (docs/measurements/ui-pictures.md): of each size COSTED frames that
-- each show a new one, the one before let go, and COSTED that show the
-- picture they had, the box a unit further right in every frame so
-- that each is drawn. The least and the median of each kind, in
-- microseconds, as the compositor says a frame's composite
-- (cell/scene.h, composite_ns). A size's first frame, which shows its
-- first picture, is of neither kind.
fn costs out wchan std.scene.Msg, inbox rchan std.scene.Msg, bytes view byte = {
  var got = arr 8 int
  for size in 0..2 {
    let w = if size == 0 then 512 else 2560
    let h = if size == 0 then 512 else 1600
    var took = arr 24 int
    var shown = sends (clone out) (1000 + size * 100) w h
    for i in 0..COSTED * 2 + 1 {
      use std.scene
      if i >= 1 && i <= COSTED then {
        let next = sends (clone out) (1000 + size * 100 + i) w h
        std.ui.picture.release (clone out) shown
        shown = next
      }
      var n = scene.Node { id = 1, kind = scene.Box, x = f32 i, w = f32 64, h = f32 32, paint = scene.ImagePaint, resource = shown.name }
      n.source[2] = f32 w
      n.source[3] = f32 h
      scene.put bytes n ""
      try send out (encode scene.Up { kind = scene.MsgPresent })
      var heard = false
      while !heard {
        let m = try recv inbox
        let k = try scene.kind m
        assert k != scene.MsgRefused
        if k == scene.MsgFrame then {
          let f = try decode scene.Frame m
          scene.tail = int f.tail
          if i > 0 then took[i - 1] = int f.composite / 1000
          heard = true
        }
      }
    }
    std.ui.picture.release (clone out) shown
    let new, newmid = leastmid took[0..COSTED]
    let same, samemid = leastmid took[COSTED..COSTED * 2]
    got[size * 4] = new
    got[size * 4 + 1] = newmid
    got[size * 4 + 2] = same
    got[size * 4 + 3] = samemid
  }
  print "picturechurn: a frame that showed a new picture of 512 by 512 was composited in " got[0] " us at the least of " COSTED " and " got[1] " at their median, and one that showed the picture it had in " got[2] " and " got[3] " us; of 2560 by 1600 in " got[4] " and " got[5] " us, and " got[6] " and " got[7] " us\n"
}

-- The least of t and its median, the upper of the middle two: t is
-- left in order.
fn leastmid t view int -> int, int = {
  for i in 1..t.len {
    var j = i
    while j > 0 && t[j - 1] > t[j] {
      let v = t[j]
      t[j] = t[j - 1]
      t[j - 1] = v
      j = j - 1
    }
  }
  t[0], t[t.len / 2]
}
