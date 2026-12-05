-- The field accepting a paste keeps its request number until it loses focus.
-- Enumeration never asks a provider for an unselected format.
global available bool

global copyhash bool
global wantpaste bool
global composer u64
global thread int
global requested std.ui.latin.Field
global gesture u32
global sequence u32
global pasteid u32
global copyid u32
global offer u64
global chosen bool
global item u16
global format u16
global received buffer 256 byte

fn requestpaste ticket u32 = {
  composer = 0
  wantpaste = true
  signin.pasting = true
  gesture = ticket
}

fn draftpaste ticket u32 = {
  requestpaste ticket
  composer = std.ui.focus
  thread = current
  requested = draft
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
  if !signin.pasting || wantpaste then {
    erasebytes received[0..received.len]
    trim received
  }
  if offer != 0 && (!signin.pasting || wantpaste) then {
    let _ = std.clipboard.emit out std.clipboard.Head { op = std.clipboard.RELEASE, offer = offer } ""
    offer = 0
  }
  if copyhash then {
    copyhash = false
    copyid = next ()
    if !available || !std.clipboard.publishtext out copyid (look.sourcehash sharing.root) then copied false
  }
  if wantpaste then {
    wantpaste = false
    pasteid = next ()
    chosen = false
    offer = 0
    if !available || !std.clipboard.paste out pasteid gesture then {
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
    let limit = if composer != 0 then draft.text.len else 254
    if body.len > limit - received.len then signin.pasting = false else for b in body {
      push received b
    }
  } else if h.item == item && h.format == format && h.op == clipboard.END_DATA then {
    if composer != 0 then {
      if composer == std.ui.focus && panelshown && !signin.dialog && sharing.phase == sharing.Closed && current == thread && !data.concluded current && requested.caret == draft.caret && requested.anchor == draft.anchor && data.same requested.text[0..requested.len] draft.text[0..draft.len] then {
        let _ = std.ui.latin.insert (ref draft) received
      }
    } else if signin.dialog && !signin.pending && signin.editing () then {
      if signin.second then signin.insert (ref signin.key) received true else signin.insert (ref signin.email) received false
      signin.error = signin.Clear
    } else sharing.paste received
    signin.pasting = false
    erasebytes received[0..received.len]
    trim received
    std.ui.again ()
  }
}
