-- std.ui.image: an image of the program's own in a description: its
-- pixels sent to the compositor once (send), shown in as many boxes as
-- name it (draw), and let go when the program shows it no more
-- (release). An image that changes is a new one each time: send the
-- new, describe it, let the old go.
-- An image is its bytes. The same bytes sent again are the image
-- that was sent, by the same name, and one release lets it go however
-- often it was sent: a program that sends an image in another's
-- place lets the other go only if the two differ
-- (std.scene.samename), as the gallery does.
-- The compositor holds 64 MiB of a program's images, the old one's
-- too until the frame that shows the new one: an image of more than
-- half of that is let go and shown no more before the next is sent.
-- Each send and each release is a message on the scene's channel,
-- which holds 16 the compositor has not taken, and neither waits for
-- room: more than that in one turn ends the program.

-- An image sent: the name the compositor knows it by, the hash of its
-- bytes, and its size in pixels.
type Image = rec name arr 32 byte, w int, h int

-- The w by h pixels at the start of px, the bytes of object: rows top
-- down with nothing between them, four bytes a pixel, red, green, blue
-- and alpha, straight Display P3 by the sRGB curve (cell/scene.h,
-- SCENE_FORMAT_RGBA8). The compositor has the object from here and
-- reads it when it next draws, so the bytes stay as they are until
-- the image is let go and the frame of a present after that has
-- come.
fn send ch wchan scene.Msg, object cap Memory, px view byte, w int, h int -> Image = {
  let size = w * h * 4
  let desc = scene.Resource { kind = scene.ImageResource, w = u32 w, h = u32 h, format = scene.FORMAT_RGBA8, size = u64 size, hash = sha256 px[0..size] }
  Image { sendasset ch Asset { desc, object }, w, h }
}

-- The compositor keeps image p no longer than the nodes that show it
-- now (cell/scene.h, SCENE_MSG_RELEASE). No description from here may
-- draw it: a kept block that does is to be described again first. An
-- image let go twice, or one never sent, is refused, which ends the
-- program.
fn release ch wchan scene.Msg, p Image = try sendraw ch (encode scene.Up { kind = scene.MsgRelease, resource = scene.Resource { hash = p.name } }) None

-- Image p, the whole of it, in a box of w by h units of the box
-- described now. p is one that was sent and not let go since: the
-- compositor refuses a node that names any other, which ends the
-- program.
fn draw p Image, w int, h int = {
  let i = add ImageElement
  if i < 0 then return
  els[i].resource = p.name
  els[i].srcw = p.w
  els[i].srch = p.h
  els[i].b.w = max 0 w
  els[i].b.h = max 0 h
}
