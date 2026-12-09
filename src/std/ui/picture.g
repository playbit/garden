-- std.ui.picture: an image of the program's own in a description: its
-- pixels sent to the compositor once (send), shown in as many boxes as
-- name it (draw), and let go when the program shows it no more
-- (release). A picture that changes is a new one each time: send the
-- new, describe it, let the old go.
-- A picture is its bytes. The same bytes sent again are the picture
-- that was sent, by the same name, and one release lets it go however
-- often it was sent: a program that sends a picture in another's
-- place lets the other go only if the two differ
-- (std.scene.samename), as the gallery does.
-- The compositor holds 64 MiB of a program's pictures, the old one's
-- too until the frame that shows the new one: a picture of more than
-- half of that is let go and shown no more before the next is sent.
-- Each send and each release is a message on the scene's channel,
-- which holds 16 the compositor has not taken, and neither waits for
-- room: more than that in one turn ends the program.

-- A picture sent: the name the compositor knows it by, the hash of its
-- bytes, and its size in pixels.
type Picture = rec name arr 32 byte, w int, h int

-- The w by h pixels at the start of px, the bytes of object: rows top
-- down with nothing between them, four bytes a pixel, red, green, blue
-- and alpha, straight Display P3 by the sRGB curve (cell/scene.h,
-- SCENE_FORMAT_RGBA8). The compositor has the object from here and
-- reads it when it next draws, so the bytes stay as they are until
-- the picture is let go and the frame of a present after that has
-- come.
fn send ch wchan scene.Msg, object cap Memory, px view byte, w int, h int -> Picture = {
  let size = w * h * 4
  let desc = scene.Resource { kind = scene.ImageResource, w = u32 w, h = u32 h, format = scene.FORMAT_RGBA8, size = u64 size, hash = sha256 px[0..size] }
  Picture { sendasset ch Asset { desc, object }, w, h }
}

-- The compositor keeps picture p no longer than the nodes that show it
-- now (cell/scene.h, SCENE_MSG_RELEASE). No description from here may
-- draw it: a kept block that does is to be described again first. A
-- picture let go twice, or one never sent, is refused, which ends the
-- program.
fn release ch wchan scene.Msg, p Picture = try sendraw ch (encode scene.Up { kind = scene.MsgRelease, resource = scene.Resource { hash = p.name } }) None

-- Picture p, the whole of it, in a box of w by h units of the box
-- described now. p is one that was sent and not let go since: the
-- compositor refuses a node that names any other, which ends the
-- program.
fn draw p Picture, w int, h int = {
  let i = add ImageElement
  if i < 0 then return
  els[i].resource = p.name
  els[i].srcw = p.w
  els[i].srch = p.h
  els[i].b.w = max 0 w
  els[i].b.h = max 0 h
}
