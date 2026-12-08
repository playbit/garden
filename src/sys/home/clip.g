-- A paste goes into the field its key was typed in, which keeps the
-- request's number until the clipboard has answered or a sign-in starts.
-- Enumeration never asks a provider for an unselected format.
global available bool

global copyhash bool
global wantpaste bool
global composer u64
global thread int
global gesture u32
global sequence u32
global pasteid u32
global copyid u32
global offer u64
global chosen bool
global item u16
global format u16
global received buffer 65536 byte

fn requestpaste ticket u32 = {
  composer = 0
  wantpaste = true
  signin.pasting = true
  gesture = ticket
}

fn draftpaste ticket u32 = {
  requestpaste ticket
  composer = draft.id
  thread = current
}

-- A field's selection, copied or cut, goes to the clipboard at the
-- next pump: the scene says what it was and the program publishes it.
global copytext buffer 65536 byte

global wantcopy bool

fn publish text str = {
  trim copytext
  for b in text { push copytext b }
  wantcopy = true
}

fn next -> u32 = {
  sequence = sequence + 1
  if sequence == 0 then sequence = 1
  sequence
}

fn copied ok bool = {
  copyid = 0
  if sharing.phase != sharing.Copying then return
  if ok then {
    sharing.phase = sharing.Connecting
    sharing.statusowed = true
    sharing.note "Hash copied. Connecting to serve this version..."
  } else sharing.fail "Revision published. Could not copy its hash."
  std.ui.again ()
}

fn pump out ref std.clipboard.Link = {
  use std.clipboard
  if !signin.pasting || wantpaste then {
    erasebytes received[0..received.len]
    trim received
  }
  if offer != 0 && (!signin.pasting || wantpaste) then {
    let _ = clipboard.emit out clipboard.Head { op = clipboard.RELEASE, offer = offer } ""
    offer = 0
  }
  if copyhash then {
    copyhash = false
    copyid = next ()
    if !available || !clipboard.publishtext out copyid (look.sourcehash sharing.root) then copied false
  }
  if wantcopy then {
    wantcopy = false
    let _ = available && clipboard.publishtext out (next ()) copytext
    trim copytext
  }
  if wantpaste then {
    wantpaste = false
    pasteid = next ()
    chosen = false
    offer = 0
    if !available || !clipboard.paste out pasteid gesture then {
      signin.pasting = false
      if sharing.phase == sharing.Entry then sharing.note "Clipboard unavailable. Type the source hash."
    }
  }
}

fn reply out ref std.clipboard.Link, packet str = {
  use std.clipboard
  if packet.len < clipboard.HEADER then return
  let h = clipboard.header packet
  let body = packet[clipboard.HEADER..packet.len]
  if copyid != 0 && h.request == copyid && h.op == clipboard.DONE then {
    copied (body.len == 1 && body[0] == clipboard.OK)
    return
  }
  if !signin.pasting || h.request != pasteid then {
    if h.op == clipboard.BEGIN then {
      let _ = clipboard.emit out clipboard.Head { op = clipboard.RELEASE, offer = h.offer } ""
    }
    return
  }
  if h.op == clipboard.BEGIN then offer = h.offer else if h.op == clipboard.DONE then signin.pasting = false else if h.offer != offer || offer == 0 then return else if h.op == clipboard.FORMAT && !chosen && body.len > 1 && data.same body[1..body.len] (clipboard.textformat ()) then {
    chosen = true
    item = h.item
    format = h.format
  } else if h.op == clipboard.PUBLISH then {
    pasteid = next ()
    signin.pasting = chosen && clipboard.emit out clipboard.Head { op = clipboard.READ, request = pasteid, offer = offer, item = item, format = format } ""
  } else if h.item == item && h.format == format && h.op == clipboard.DATA then {
    let limit = if composer != 0 then DRAFT else 254
    if body.len > limit - received.len then signin.pasting = false else for b in body {
      push received b
    }
  } else if h.item == item && h.format == format && h.op == clipboard.END_DATA then {
    if composer != 0 then {
      if composer == draft.id && draft.keyed && panelshown && !signin.dialog && sharing.phase == sharing.Closed && current == thread && !data.concluded current then std.ui.paste (ref draft) received
    } else if signin.dialog && !signin.pending && signin.editing () then {
      if signin.pastesecond then signin.insert (ref signin.key) received true else signin.insert (ref signin.email) received false
      signin.error = signin.Clear
    } else sharing.paste received
    signin.pasting = false
    erasebytes received[0..received.len]
    trim received
    std.ui.again ()
  }
}
