-- A paste goes into the field its chord was typed in, when the
-- clipboard answers while that field is as it was at the chord (asked).
-- What a field copied or cut is published at the next pump.
-- Enumeration never asks a provider for an unselected format.
global available bool

global copyhash bool
global wantpaste bool
global gesture u32
global sequence u32
global pasteid u32
global copyid u32
global offer u64
global chosen bool
global item u16
global format u16
global received buffer editor.LIMIT byte

-- The field that asked for the paste that waits: what had the keys at
-- the chord, which was it, its length, its selection and its version
-- then, and how many edits the kit had made (std.ui.edit.edits);
-- whether it is the composer, and then the thread it wrote in.
global holder u64

global requested std.ui.Field
global made int
global limit int
global composer bool
global thread int

-- The field worked on asks for a paste, its chord's ticket given: in
-- the block of that field's own call, where std.ui.edit.ed is what the
-- field is at the chord, which its record is once its call returns.
fn requestpaste ticket u32 = {
  use std.ui.edit std.ui
  composer = false
  limit = if editor.phase == editor.Editing then editor.LIMIT else 254
  wantpaste = true
  sign_in.pasting = true
  gesture = ticket
  holder = ui.focus
  requested = ui.Field { id = edit.ed.key, len = edit.ed.len, caret = edit.ed.head, anchor = edit.ed.anchor, version = edit.ed.version }
  made = edit.edits
}

-- Reject an oversized source paste as a whole, including when it spans
-- many packets. Count bytes replaced by the selection as available room.
fn sourcepaste ticket u32 = {
  requestpaste ticket
  let selected = look.max requested.anchor requested.caret - look.min requested.anchor requested.caret
  limit = look.min editor.LIMIT (std.ui.edit.ed.limit - requested.len + selected)
}

fn draftpaste ticket u32 = {
  requestpaste ticket
  limit = DRAFT
  composer = true
  thread = current
}

-- Whether f is the field that asked for the paste that waits, as it
-- was then: it has the keys still, its length and its selection are
-- what they were, and neither the kit nor Home has written a field's
-- text since, so a text edited back to the same length is not taken
-- for the one the paste was asked into.
fn asked f ref std.ui.Field -> bool = holder != 0 && holder == std.ui.focus && requested.id == f.id && requested.len == f.len && requested.caret == f.caret && requested.anchor == f.anchor && requested.version == f.version && made == std.ui.edit.edits

-- What a field copied or cut, which the next pump publishes.
global copytext buffer editor.LIMIT byte

global wantcopy bool

-- A field's copy or cut taken for the clipboard: false with no
-- clipboard to give it to, and a cut then takes nothing out.
fn publish text str -> bool = {
  if !available then return false
  trim copytext
  for b in text { if copytext.len < editor.LIMIT then push copytext b }
  wantcopy = true
  true
}

-- The compositor hands the clipboard owner the shown text it selected. All
-- publish transactions on this channel run in the same coroutine.
fn selection port ref std.clipboard.Link, s arr byte = {
  if available then { let _ = std.clipboard.publishtext port (next ()) s }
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
  } else sharing.phase = sharing.Uncopied
  std.ui.again ()
}

fn gone = {
  available = false
  erasebytes received[0..received.len]
  trim received
  offer = 0
  chosen = false
  if copyid != 0 then copied false
  if sign_in.pasting then pastefailed ()
}

fn unavailable = {
  if copyhash then {
    copyhash = false
    copied false
  }
  if wantpaste then {
    wantpaste = false
    pastefailed ()
  }
}

fn pump out ref std.clipboard.Link = {
  if !sign_in.pasting || wantpaste then {
    erasebytes received[0..received.len]
    trim received
  }
  if offer != 0 && (!sign_in.pasting || wantpaste) then {
    let _ = std.clipboard.emit out { op = std.clipboard.RELEASE, offer = offer } ""
    offer = 0
  }
  if copyhash then {
    copyhash = false
    copyid = next ()
    if !std.clipboard.publishtext out copyid (look.sourcehash sharing.root) then copied false
  }
  if wantcopy then {
    wantcopy = false
    let _ = std.clipboard.publishtext out (next ()) copytext
    trim copytext
  }
  if wantpaste then {
    wantpaste = false
    pasteid = next ()
    chosen = false
    offer = 0
    if !std.clipboard.paste out pasteid gesture then pastefailed ()
  }
}

fn pastefailed = {
  sign_in.pasting = false
  if editor.phase == editor.Editing then editor.note "Clipboard unavailable."
  if sharing.phase == sharing.Entry then sharing.note "Clipboard unavailable. Type the source hash."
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
  if !sign_in.pasting || h.request != pasteid then {
    if h.op == clipboard.BEGIN then {
      let _ = clipboard.emit out { op = clipboard.RELEASE, offer = h.offer } ""
    }
    return
  }
  if h.op == clipboard.BEGIN then offer = h.offer else if h.op == clipboard.DONE then sign_in.pasting = false else if h.offer != offer || offer == 0 then return else if h.op == clipboard.FORMAT && !chosen && body.len > 1 && data.same body[1..body.len] (clipboard.textformat ()) then {
    chosen = true
    item = h.item
    format = h.format
  } else if h.op == clipboard.PUBLISH then {
    pasteid = next ()
    sign_in.pasting = chosen && clipboard.emit out { op = clipboard.READ, request = pasteid, offer = offer, item = item, format = format } ""
  } else if h.item == item && h.format == format && h.op == clipboard.DATA then {
    if body.len > limit - received.len then {
      sign_in.pasting = false
      if editor.phase == editor.Editing && asked (ref editor.field) then editor.note "Paste is too large for this part." else if frame.isbrowser (frame.front ()) then {
        let pane = files.bywindow (frame.front ())
        if asked (ref pane.field) then files.pasted pane "" true else branch.paste "" true
      } else revision.paste "" true
    } else for b in body {
      push received b
    }
  } else if h.item == item && h.format == format && h.op == clipboard.END_DATA then {
    use std.ui
    if composer then {
      if asked (ref draft) && panelshown && !sign_in.dialog && !sharing.modal () && editor.phase == editor.Closed && current == thread && !data.concluded current then {
        let _ = ui.paste (ref draft) drafttext received
      }
    } else if editor.phase == editor.Editing && asked (ref editor.field) then {
      let selected = look.max editor.field.anchor editor.field.caret - look.min editor.field.anchor editor.field.caret
      if received.len > editor.LIMIT - editor.field.len + selected then editor.note "Paste is too large for this part." else if !ui.paste (ref editor.field) editor.code received then editor.note "Could not paste this text."
    } else if sign_in.dialog && !sign_in.pending && sign_in.editing () then {
      if asked (ref sign_in.key) then sign_in.insert (ref sign_in.key) sign_in.keytext received true
      if asked (ref sign_in.email) then sign_in.insert (ref sign_in.email) sign_in.emailtext received false
      sign_in.error = sign_in.Clear
    } else if asked (ref sharing.field) then sharing.paste received else if frame.isbrowser (frame.front ()) then {
      let p = finder.page (frame.front ())
      if asked (ref p.field) then {
        let _ = ui.paste (ref p.field) p.input received
      } else if asked (ref (files.bywindow (frame.front ())).field) then {
        let pane = files.bywindow (frame.front ())
        files.pasted pane received false
      } else if !appearance.page.paste received then branch.paste received false
    } else revision.paste received false
    sign_in.pasting = false
    erasebytes received[0..received.len]
    trim received
    ui.again ()
  }
}
