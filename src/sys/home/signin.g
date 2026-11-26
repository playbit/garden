-- Home owns the two editing buffers until submission. The private AP Channel
-- is carried separately from the gateway and thread traffic.
global dialog bool = false

global available bool = false
global pending bool = false
global committing bool = false
global email std.ui.Field = std.ui.Field { }
global key std.ui.Field = std.ui.Field { }
global second bool = false
global pasteid u64 = 0
global pasting bool = false
global name buffer 254 byte = buffer 254 byte

type Error = enum u32 Clear#0 | Missing#1 | Refused#2 | Offline#3 | Unconfirmed#4

global error Error = Clear
global generation u64 = 0
global command buffer 300 byte = buffer 300 byte

fn request op byte, body str = {
  trim command
  for b in std.account.packet op generation body { push command b }
}

fn requestpaste = {
  pasteid = u64 (clock ())
  pasting = true
  trim command
  for b in std.account.packet std.account.PASTE pasteid "" { push command b }
}

fn close = {
  email = std.ui.Field { }
  key = std.ui.Field { }
  pending = false
  committing = false
  pasting = false
  dialog = false
  error = Clear
  std.ui.letgo ()
  std.ui.again ()
}

fn unavailable = {
  pending = false
  committing = false
  error = Offline
  std.ui.again ()
}

fn disconnected = {
  let unconfirmed = committing || error == Unconfirmed
  available = false
  pasting = false
  unavailable ()
  if unconfirmed then error = Unconfirmed
}

fn cancel = {
  if committing then return
  if pending then request std.account.CANCEL ""
  close ()
}

fn reply packet str = {
  if packet.len == 0 then {
    disconnected ()
    return
  }
  if packet.len < 9 then return
  if packet[0] == std.account.PASTE then {
    if pasting && std.account.serial packet == pasteid && dialog && !pending && name.len == 0 && packet.len <= 263 then {
      pasting = false
      if second then insert key packet[9..packet.len] true else insert email packet[9..packet.len] false
      error = Clear
      std.ui.again ()
    }
    return
  }
  let serial = std.account.serial packet
  if serial != generation && serial != 0 then return
  if packet[0] == std.account.STATUS && packet.len <= 263 then {
    if serial == 0 then available = true
    trim name
    for b in packet[9..packet.len] { push name b }
    if serial != 0 then close ()
    std.ui.again ()
  } else if dialog && pending && serial == generation then {
    if packet[0] == std.account.OFFER then {
      committing = true
      request std.account.CONFIRM ""
    } else if packet[0] == std.account.REFUSED then {
      pending = false
      error = Refused
      second = true
    } else unavailable ()
    std.ui.again ()
  }
}

fn submit = {
  if pending || error == Unconfirmed then return
  pasting = false
  if !available then {
    unavailable ()
    return
  }
  if name.len > 0 then {
    generation = generation + 1
    request std.account.SIGNOUT ""
    committing = true
    pending = true
    std.ui.again ()
    return
  }
  var body = buffer 277 byte
  if key.len != 23 || email.len == 0 || email.len > 254 then {
    error = Missing
    std.ui.again ()
    return
  }
  var start = 0
  var end = email.len
  while start < end && email.text[start] == 32 { start = start + 1 }
  while end > start && email.text[end - 1] == 32 { end = end - 1 }
  var hasat = false
  for i in start..end {
    if email.text[i] == 64 then hasat = true
    if email.text[i] <= 32 then {
      hasat = false
      break
    }
  }
  if !hasat then {
    error = Missing
    std.ui.again ()
    return
  }
  for i in 0..key.len { push body key.text[i] }
  for i in start..end {
    let b = email.text[i]
    push body (if b >= 65 && b <= 90 then b + 32 else b)
  }
  generation = generation + 1
  request std.account.BEGIN body
  key = std.ui.Field { }
  error = Clear
  pending = true
  std.ui.again ()
}

fn width -> int = if name.len == 0 then 16 + 7 * std.ui.font.CELLW else look.min 96 (std.ui.textcells name * std.ui.font.CELLW)

fn control = {
  var pressed = false
  if name.len == 0 then pressed = look.darkbutton 740 "Sign in" false else {
    let p = std.ui.press 740 std.ui.Box { w = width (), h = look.ROW, along = std.ui.Center }
    std.ui.cut name look.WHITE std.ui.Start
    std.ui.close ()
    pressed = p.clicked
  }
  if pressed then {
    dialog = true
    second = false
    std.ui.letgo ()
    std.ui.again ()
  }
}

fn entry id int, f ref std.ui.Field, hint str, secret bool = {
  let focus = second == secret
  let p = std.ui.press id std.ui.Box { w = std.ui.FILL, h = 28, pad = 1, color = (if focus then look.BLACK else look.LIGHTGREY) }
  std.ui.open std.ui.Box { w = std.ui.FILL, h = std.ui.FILL, padx = 7, along = std.ui.Center, color = look.WHITE, clip = true }
  if f.len == 0 then std.ui.text hint look.GREY else if secret then {
    var mask = buffer 256 byte
    for i in 0..f.len { push mask 42 }
    std.ui.text mask look.BLACK
  } else std.ui.text f.text[0..f.len] look.BLACK
  if focus && !pending && std.ui.sunk == 0 then std.ui.els[std.ui.count - 1].caret = std.ui.textcells f.text[0..f.caret] + 1
  std.ui.close ()
  std.ui.close ()
  if !pending && p.clicked && !focus then {
    pasting = false
    second = secret
    std.ui.again ()
  }
}

fn view = {
  let n = std.ui.keyn
  std.ui.keyn = 0
  for i in 0..n {
    let code = std.ui.keycodes[i]
    if code == std.ui.KEY_ESC then {
      cancel ()
      return
    }
    if code == std.ui.KEY_ENTER then submit () else if !pending && name.len == 0 && error != Unconfirmed then {
      if available && code == 47 && std.ui.keymods[i] == std.scene.MOD_META then {
        requestpaste ()
      } else if code == 15 then {
        pasting = false
        second = !second
      } else {
        pasting = false
        std.ui.keycodes[0] = code
        std.ui.keymods[0] = std.ui.keymods[i]
        std.ui.keyn = 1
        if second then { let edited = std.ui.edit key } else { let edited = std.ui.edit email }
        error = Clear
      }
    }
  }
  let shade = std.ui.press 741 std.ui.Box { overlay = true, w = std.ui.FILL, across = std.ui.Center, along = std.ui.Center, color = 0x38CD000000000000 }
  std.ui.open std.ui.Box { w = look.min 312 std.ui.winw, pad = 32, gap = 8, color = look.WHITE }
  if name.len > 0 then std.ui.para name look.BLACK else if error != Unconfirmed then {
    std.ui.text "Sign in to your Playbit account" look.BLACK
    std.ui.box std.ui.Box { h = 18 }
    entry 1 (ref email) "Email" false
    entry 2 (ref key) "Account key" true
  }
  match error {
    Clear => { }
    Missing => std.ui.para "Enter your email and account key." look.BLACK
    Refused => std.ui.para "Email or account key was refused." look.BLACK
    Offline => std.ui.para "Sign-in service is unreachable." look.BLACK
    Unconfirmed => std.ui.para "Reopen Garden to check your sign-in." look.BLACK
  }
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL, gap = 8, along = std.ui.End }
  if !committing && look.button 3 "Cancel" true then cancel ()
  if pending then std.ui.text (if name.len == 0 then "Signing in…" else "Signing out…") look.BLACK else if error != Unconfirmed && look.button 4 (if name.len == 0 then "Sign in" else "Sign out") true then submit ()
  std.ui.close ()
  std.ui.close ()
  std.ui.close ()
}

fn insert f ref std.ui.Field, text str, ascii bool = {
  if text.len > 256 - f.len then return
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
  var i = f.len
  while i > f.caret {
    i = i - 1
    f.text[i + text.len] = f.text[i]
  }
  for b in text {
    f.text[f.caret] = b
    f.caret = f.caret + 1
  }
  f.len = f.len + text.len
}
