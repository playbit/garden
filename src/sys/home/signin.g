-- Home owns the email's text and the key's until submission, each the
-- text of a field of the dialog, the key's a secret one. The private AP
-- Channel is carried separately from the gateway and thread traffic.
-- The account key goes to the vault alone, on Home's control Channel,
-- and the AP client hears the email and the slot it was deposited
-- under (docs/vault.md).
global dialog bool = false

global available bool = false
global pending bool = false
global committing bool = false

-- The most bytes of an email address, and of an account key as it is
-- typed: the hex digits of a dual key, a seed's 23 characters being
-- fewer.
const EMAIL int = 254

const KEY int = 2 * std.account.DUAL_BYTES

global email std.ui.Field = std.ui.Field { }
global emailtext arr EMAIL byte = arr EMAIL byte
global key std.ui.Field = std.ui.Field { flags = std.ui.FIELD_SECRET }
global keytext arr KEY byte = arr KEY byte

-- The field that takes the keys at the dialog's next description: 1
-- the email's, 2 the key's, 0 for neither.
global wish int = 0

global pasting bool = false
global name buffer 254 byte = buffer 254 byte
global needsupdate bool

const UPDATENOTICE str = "Update Garden to sign in to this access point."

-- Locked asks the person whether to reset the vault. Unkept says that no
-- reset can help: this Garden has no key to make a vault with.
type Error = enum#u32 Clear#0 | Missing#1 | Refused#2 | Offline#3 | Unconfirmed#4 | Locked#5 | Unkept#6 | ResetPending#7 | StorageFull#8 | Incompatible#9

global error Error = Clear
global generation u64 = 0
global command buffer 300 byte = buffer 300 byte

-- The vault's control Channel: whether Home holds one, the request that
-- waits to be sent, and the one request that waits for its reply.
global keeps bool = false

global outgoing buffer 1536 byte = buffer 1536 byte
global asked u32 = 0
global depositing bool = false
global resetting bool = false

-- The attempt: its key slot, the decoded key until the vault has it, and
-- the address the AP client signs in with.
global slot byte = 0

global secret buffer std.account.DUAL_BYTES byte
global address buffer 254 byte = buffer 254 byte

fn request op byte, body str = {
  trim command
  for b in std.account.packet op generation body { push command b }
}

fn wipe = {
  erasebytes secret[0..secret.len]
  trim secret
  depositing = false
  resetting = false
}

-- The dialog closed: its fields empty, the key's bytes erased with it
-- (std.ui.set).
fn close = {
  use std.ui
  let _ = ui.set (ref email) emailtext ""
  let _ = ui.set (ref key) keytext ""
  wipe ()
  wish = 0
  pending = false
  committing = false
  pasting = false
  dialog = false
  if error != Unconfirmed then error = Clear
  ui.letgo ()
  ui.again ()
}

-- The sign-in service or the vault did not answer. The key's field,
-- which a sign-in under way had emptied and taken the keys from
-- (submit), has them again.
fn unavailable = {
  wipe ()
  pending = false
  committing = false
  error = Offline
  if std.ui.focus == 0 then wish = 2
  std.ui.again ()
}

fn ask request arr byte = {
  if request.len < 4 then return
  asked = load u32 request 0
  trim outgoing
  for b in request { push outgoing b }
}

-- Both states hold the typed key until a deposit succeeds or the person cancels.
fn retrydeposit -> bool = error == ResetPending || error == StorageFull

fn editing -> bool = name.len == 0 && error != Unconfirmed && error != Locked && error != Incompatible && !retrydeposit ()

fn deposit = {
  depositing = true
  ask (std.vault.deposit (std.account.keyname slot) secret)
}

-- Asked for by the person, from the Locked notice alone.
fn reset = {
  if error != Locked || pending then return
  error = Clear
  pending = true
  resetting = true
  ask (std.vault.reset ())
  std.ui.again ()
}

-- The vault has the key under this slot's name: the AP client can start.
fn begin = {
  var body = buffer 255 byte
  push body slot
  for b in address { push body b }
  wipe ()
  generation = generation + 1
  request std.account.BEGIN body
}

-- A reply on the control Channel. A name in use means an earlier pair
-- holds that slot, so the other is tried once.
fn kept packet str = {
  use std.vault
  if packet.len == 0 then {
    keeps = false
    if depositing || resetting || retrydeposit () then unavailable ()
    return
  }
  if let reply = decode vault.Reply packet then {
    if reply.serial != asked || !depositing && !resetting then return
    if resetting then {
      resetting = false
      slot = 1
      match reply.status {
        vault.Ok => deposit ()
        vault.Full => {
          pending = false
          error = ResetPending
        }
        vault.Locked => {
          wipe ()
          pending = false
          error = Unkept
          wish = 2
        }
        _ => unavailable ()
      }
    } else if reply.status == vault.Full then {
      depositing = false
      pending = false
      error = StorageFull
    } else if reply.status == vault.Ok then {
      error = Clear
      begin ()
    } else if reply.status == vault.Exists && slot == 1 then {
      slot = 2
      deposit ()
    } else if reply.status == vault.Locked then {
      depositing = false
      pending = false
      error = Locked
    } else unavailable ()
    std.ui.again ()
  }
}

fn disconnected = {
  let unconfirmed = committing || error == Unconfirmed
  available = false
  pasting = false
  unavailable ()
  if unconfirmed then error = Unconfirmed
}

-- A request the vault has not answered cannot be taken back. It answers
-- in the time of one commit, and the dialog waits for that.
fn cancel = {
  if committing || depositing || resetting then return
  if pending then request std.account.CANCEL ""
  close ()
}

fn reply packet str = {
  use std.account std.ui
  if packet.len == 0 then {
    disconnected ()
    return
  }
  if packet.len < 9 then return
  let serial = account.serial packet
  if serial != generation && serial != 0 then return
  if packet[0] == account.UNCONFIRMED then {
    pasting = false
    unavailable ()
    error = Unconfirmed
    available = false
  } else if (packet[0] == account.STATUS || serial == 0 && packet[0] == account.INCOMPATIBLE) && packet.len <= 263 then {
    if error == Unconfirmed then error = Clear
    needsupdate = packet[0] == account.INCOMPATIBLE
    available = true
    trim name
    for b in packet[9..packet.len] { push name b }
    if serial != 0 then close ()
    ui.again ()
  } else if dialog && pending && serial == generation then {
    match packet[0] {
      account.OFFER => {
        committing = true
        request account.CONFIRM ""
      }
      account.REFUSED => {
        pending = false
        error = Refused
        wish = 2
      }
      account.INCOMPATIBLE => {
        pending = false
        error = Incompatible
      }
      _ => unavailable ()
    }
    ui.again ()
  }
}

scrub fn readkey text str, out ref buffer std.account.DUAL_BYTES byte -> bool = {
  if text.len == 23 then {
    if let seed = std.account.seed text then {
      for b in seed { push out b }
      return true
    }
    return false
  }
  if text.len != 2 * std.account.DUAL_BYTES then return false
  for i in 0..std.account.DUAL_BYTES {
    let hi = look.hexdigit text[2 * i]
    let lo = look.hexdigit text[2 * i + 1]
    if hi < 0 || lo < 0 then return false
    push out (byte (hi * 16 + lo))
  }
  std.account.dualkey out
}

fn submit = {
  use std.ui
  if pending || error == Unconfirmed || error == Locked || error == Incompatible then return
  pasting = false
  if !available || !keeps && (name.len == 0 || retrydeposit ()) then {
    unavailable ()
    return
  }
  if retrydeposit () then {
    pending = true
    deposit ()
    ui.again ()
    return
  }
  if name.len > 0 then {
    generation = generation + 1
    request std.account.SIGNOUT ""
    committing = true
    pending = true
    ui.again ()
    return
  }
  if key.len != 23 && key.len != KEY || email.len == 0 then {
    error = Missing
    ui.again ()
    return
  }
  var start = 0
  var end = email.len
  while start < end && emailtext[start] == 32 { start = start + 1 }
  while end > start && emailtext[end - 1] == 32 { end = end - 1 }
  var hasat = false
  for i in start..end {
    if emailtext[i] == 64 then hasat = true
    if emailtext[i] <= 32 then {
      hasat = false
      break
    }
  }
  if !hasat then {
    error = Missing
    ui.again ()
    return
  }
  trim address
  for i in start..end {
    let b = emailtext[i]
    push address (if b >= 65 && b <= 90 then b + 32 else b)
  }
  wipe ()
  let valid = readkey keytext[0..key.len] (ref secret)
  let _ = ui.set (ref key) keytext ""
  if valid then {
    slot = 1
    error = Clear
    pending = true
    ui.letgo ()
    deposit ()
  } else {
    wipe ()
    error = Refused
    wish = 2
  }
  ui.again ()
}

fn title -> str = if needsupdate then "Update Garden" else name[0..name.len]
fn width -> int = if name.len == 0 then 16 + look.wide (label ()) else look.min 96 (look.widetitle (title ()))

-- The control's button while no one is signed in.
fn label -> str = if error == Unconfirmed then "Account" else "Sign in"

-- The top bar's left end: the button to sign in, or the account's
-- name, a title as the bar's others are, at most 96 wide. A press on
-- either opens the dialog.
fn control = {
  use std.ui
  var pressed = false
  if name.len == 0 then pressed = look.darkbutton 740 (label ()) false else {
    let p = ui.press 740 ui.Box { w = width (), h = look.ROW, along = ui.Center } {
      ui.cuttitle (title ()) look.WHITE ui.Start
    }
    pressed = p.clicked
  }
  if pressed then {
    dialog = true
    wish = 1
    ui.letgo ()
    ui.again ()
  }
}

-- An entry of the dialog: field f, whose text is t, in a frame a unit
-- wide that is black while the field has the keys (std.ui.keyed). id
-- is its key and what wish names it by. Its paste chord asks the clipboard,
-- which answers later (sys.home.clip), and its copy and its cut go
-- there. A key or a press that changed its text or its selection
-- clears the error shown, and its Enter signs in.
fn entry id int, f ref std.ui.Field, t view byte, hint str = {
  use std.ui
  if wish == id then {
    ui.grab ()
    wish = 0
  }
  let len = f.len
  let caret = f.caret
  let anchor = f.anchor
  ui.box ui.Box { w = ui.FILL, h = 28, pad = 1, color = look.LIGHTGREY, radius = look.ROUND } {
    let entered = ui.latin.field id f t ui.Box { w = ui.FILL, h = 26, padx = 7, pady = 5, color = look.WHITE, radius = look.ROUND - 1 } look.BLACK hint look.GREY (ui.latin.medium ()) { what gesture text =>
      if what == ui.edit.PASTE && available && !pending then clip.requestpaste gesture
      what != ui.edit.PASTE && clip.publish text
    }
    if ui.keyed () then {
      ui.paint look.BLACK
      if f.len != len || f.caret != caret || f.anchor != anchor then error = Clear
    }
    if entered && !needsupdate then submit ()
  }
}

-- The dialog, over all of Home. Escape closes it, whatever has the
-- keys, unless a sign-in is past where it can be taken back (cancel):
-- the keys up to it are taken out, and those after it are for what the
-- dialog was over. Tab and Shift-Tab are the kit's, between the two
-- fields. No field has the keys while the fields are not shown; and
-- of the keys no field has, read once the fields are described, Enter
-- signs in or out, as it does in a field.
fn view = {
  use std.ui
  var q = 0
  while q < ui.keyn {
    q = q + 1
    if ui.keycodes[q - 1] == ui.KEY_ESC then {
      ui.used q
      q = 0
      cancel ()
      if !dialog then return
    }
  }
  if !editing () && ui.focus != 0 then ui.letgo ()
  ui.press 741 ui.Box { overlay = true, w = ui.FILL, across = ui.Center, along = ui.Center, color = 0x38CD000000000000 } {
    ui.box ui.Box { w = look.min 312 ui.winw, pad = 32, gap = 8, color = look.WHITE, radius = look.CARDROUND } {
      if name.len > 0 then ui.para name look.BLACK else if editing () then {
        ui.text "Sign in to your Playbit account" look.BLACK
        ui.rect ui.Box { h = 18 }
        entry 1 (ref email) emailtext "Email"
        entry 2 (ref key) keytext "Account key"
      }
      if needsupdate then ui.para UPDATENOTICE look.BLACK
      match error {
        Clear => { }
        Missing => ui.para "Enter your email and account key." look.BLACK
        Refused => ui.para "Email or account key was refused." look.BLACK
        Incompatible => ui.para UPDATENOTICE look.BLACK
        Offline => ui.para "Sign-in service is unreachable." look.BLACK
        Unconfirmed => ui.para "Reopen Garden to check your sign-in." look.BLACK
        Locked => ui.para "This Garden cannot open its vault. Reset the vault to sign in. A reset forgets every secret the vault keeps." look.BLACK
        ResetPending => ui.para "Your vault was reset. Cleanup is pending." look.BLACK
        StorageFull => ui.para "Vault storage is unavailable. Try again when space is available." look.BLACK
        Unkept => ui.para "This Garden has no key to keep a vault with." look.BLACK
      }
      ui.box ui.Box { row = true, w = ui.FILL, gap = 8, along = ui.End } {
        if !committing && !depositing && !resetting && look.button 3 "Cancel" true then cancel ()
        if pending then ui.text (if name.len == 0 || retrydeposit () then "Signing in..." else "Signing out...") look.BLACK else if error == Locked then {
          if look.button 4 "Reset vault" true then reset ()
        } else if error != Unconfirmed && error != Incompatible && look.button 4 (if retrydeposit () then "Retry sign-in" else if name.len == 0 then "Sign in" else "Sign out") true then submit ()
      }
    }
  }
  let n = ui.keys ()
  var entered = false
  for i in 0..n { if ui.keycodes[i] == ui.KEY_ENTER then entered = true }
  ui.used n
  if entered && !needsupdate then submit ()
}

-- What the clipboard gave, put in place of the selection of field f,
-- whose text is t (std.ui.paste): all of it or none. Not text longer
-- than the field has room for, nor one with a control character or
-- that is not UTF-8; an ascii field takes no other byte, and its text
-- comes without the line end a copy of a whole line has.
fn insert f ref std.ui.Field, t view byte, pasted str, ascii bool = {
  var end = pasted.len
  if ascii && end > 0 && pasted[end - 1] == 10 then {
    end = end - 1
    if end > 0 && pasted[end - 1] == 13 then end = end - 1
  }
  let text = pasted[0..end]
  let selected = look.max f.caret f.anchor - look.min f.caret f.anchor
  if text.len > t.len - f.len + selected then return
  var pos = 0
  while pos < text.len {
    let lead = text[pos]
    if lead < 32 || lead == 127 then return
    pos = pos + 1
    if lead >= 128 then {
      if ascii || lead < 194 || lead > 244 then return
      let n = if lead < 224 then 1 else if lead < 240 then 2 else 3
      if pos + n > text.len then return
      let next = text[pos]
      if lead == 194 && next < 160 || lead == 224 && next < 160 || lead == 237 && next >= 160 || lead == 240 && next < 144 || lead == 244 && next >= 144 then return
      for j in pos..pos + n { if text[j] & 192 != 128 then return }
      pos = pos + n
    }
  }
  let _ = std.ui.paste f t text
}
