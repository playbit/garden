-- The hash belongs to this dialog. Neither a branch notification nor an
-- account reply resolves the selected name again. A generation also keeps
-- a late preview or transfer status out of a subsequently opened dialog.
type Phase = enum u32 Closed#0 | Entry#1 | Checking#2 | Confirm#3 | SigningIn#4 | Adding#5 | Fetching#6 | Building#7 | Publishing#8 | Shared#9 | Failed#10 | Connecting#11

global phase Phase = Closed
global hasaccount bool
global author bool
global localprogram bool
global generation int
global requestid int
global statusowed bool
global polling bool
global field std.ui.Field = std.ui.Field { }
global root buffer 64 byte = buffer 64 byte
global name buffer 592 byte = buffer 592 byte
global message buffer 512 byte = buffer 512 byte
global pins buffer 12288 byte = buffer 12288 byte

fn note s str = {
  trim message
  data.addtext (ref message) s
}

fn close = {
  signin.pasting = false
  generation = generation + 1
  phase = Closed
  requestid = 0
  polling = false
  std.ui.letgo ()
  std.ui.again ()
}

fn start publishrequest bool = {
  close ()
  author = publishrequest
  localprogram = false
  field = std.ui.Field { }
  trim root
  trim name
  trim pins
  trim message
}

fn fail reason str = {
  phase = Failed
  note reason
  std.ui.again ()
}

fn ask kind real.RequestKind -> bool = {
  if real.queue kind generation "" root "" then return true
  fail "Home is busy. Try again."
  false
}

fn addbutton = if look.button 99999 "Add by hash..." false then {
  start false
  phase = Entry
  if !real.queue real.AskInstalled generation "" "" "" then note "Installed programs could not be read."
}

fn publish hash str, full str = {
  start true
  data.add (ref root) hash
  for b in full { push name b }
  proceed ()
}

fn proceed = {
  if (author || !localprogram) && hasaccount && signin.name.len == 0 then {
    phase = SigningIn
    signin.dialog = true
    signin.second = false
    std.ui.letgo ()
    std.ui.again ()
  } else confirmed ()
}

fn confirmed = {
  trim message
  if author then {
    phase = Publishing
    if !ask real.AskShare then return
  } else {
    phase = Adding
    if !ask real.AskAdd then return
  }
  std.ui.again ()
}

fn paste packet str = if phase == Entry && signin.pasting && std.account.serial packet == signin.pasteid then {
  signin.pasting = false
  field = std.ui.Field { }
  signin.insert (ref field) packet[9..packet.len] true
  validate ()
}

fn validate = {
  signin.pasting = false
  trim root
  trim name
  if let hash = look.parsehash field.text[0..field.len] then root = hash else {
    note "Enter the full base58 source hash."
    std.ui.again ()
    return
  }
  phase = Checking
  trim message
  if !real.queue real.AskPreview generation "" root "" then {
    phase = Entry
    note "Home is busy. Review this hash again."
  }
  std.ui.again ()
}

fn build = {
  localprogram = true
  if data.runout () then {
    fail "A build is already running. Try again when it finishes."
    return
  }
  phase = Building
  data.run root "main"
  std.ui.again ()
}

fn watching -> bool = phase == Fetching || phase == Connecting || phase == Shared

fn advance = {
  if phase == SigningIn && signin.dialog && signin.name.len > 0 && !signin.pending then signin.close ()
  if phase == SigningIn && !signin.dialog then {
    if signin.name.len == 0 then fail "Sign in was cancelled." else confirmed ()
  }
  if statusowed && watching () && !polling then {
    statusowed = false
    polling = ask real.AskStatus
  }
  if phase == Building then {
    let state = data.runof root
    if state == data.RunFailed then fail data.runtext else if state == data.RunBusy || state == data.RunNoService then fail "The build service is unavailable. Try again." else if state == data.RunIdle then fail "The build request could not be queued."
  }
}

fn answer a real.Ask, result int, text str, err str = {
  if a.cell != generation then return
  if a.kind == real.AskInstalled && phase == Entry then {
    if result == 0 then {
      for b in text { if pins.len < 12288 then push pins b }
    } else note "Installed programs could not be read."
    return
  }
  if !data.same a.where root then return
  if a.kind == real.AskShare && phase == Publishing then {
    if result > 0 then requestid = result else fail "The Mac sharing service is busy or unavailable."
  } else if a.kind == real.AskPreview && phase == Checking then {
    if result != 0 then {
      phase = Entry
      note (if err.len > 0 then err else "This hash does not identify a runnable function.")
    } else {
      localprogram = text.len > 0
      for b in text { if name.len < 592 then push name b }
      phase = Confirm
    }
  } else if a.kind == real.AskAdd && phase == Adding then {
    if result != 0 then fail (if err.len > 0 then err else "Could not install this program.") else if real.starts text "installed locally" then build () else if real.starts text "fetching" then {
      phase = Fetching
      note "Waiting for the author..."
      statusowed = true
    } else fail "The source owner could not start this transfer."
  } else if a.kind == real.AskStatus && (phase == Connecting || phase == Shared) then {
    polling = false
    if result == 0 && real.has text "\nserving\n" then {
      phase = Shared
      trim message
    } else if result == 0 && real.has text "\nconnecting\n" then {
      phase = Connecting
      note "Hash copied. Connecting to serve this version..."
    } else fail "Hash copied. Unable to serve it. Check your connection and retry."
  } else if a.kind == real.AskStatus && phase == Fetching then {
    polling = false
    if result == 0 && real.starts text "installed " then {
      note text[0..real.lineend text 0]
      build ()
    } else if result == 0 && real.starts text "fetching " then {
      if !real.starts text "fetching 0 objects " then note text[0..real.lineend text 0]
    } else fail (if err.len > 0 then err else "Transfer stopped. Check that the author is online and try again.")
  }
}

fn outcome id int, status u32, text str = {
  if phase == Publishing && id == requestid && requestid > 0 then {
    if status == u32 std.gateway.RunShared then {
      phase = Connecting
      statusowed = true
      note "Hash copied. Connecting to serve this version..."
    } else fail (if text.len > 0 then text else "The Mac sharing service is unavailable.")
    std.ui.again ()
  }
  if phase == Building && id == data.runid && data.runstate == data.RunBuilding && status == u32 std.gateway.RunStarted then close ()
}

fn installed = {
  if pins.len == 0 then return
  std.ui.text "Play installed programs" look.GREY
  std.ui.open std.ui.Box { w = std.ui.FILL, h = look.min 132 (std.ui.winh / 4), scroll = true }
  var i = 0
  while i < pins.len {
    let end = real.lineend pins i
    if end > i + 65 && pins[i + 64] == 32 && look.ishex pins[i..i + 64] then {
      let row = std.ui.press (800 + i) std.ui.Box { w = std.ui.FILL, pady = 4, gap = 2 }
      std.ui.cut pins[i + 65..end] look.BLACK std.ui.Start
      std.ui.para (look.sourcehash pins[i..i + 64]) look.GREY
      std.ui.close ()
      if row.clicked then {
        trim root
        data.add (ref root) pins[i..i + 64]
        localprogram = true
        build ()
      }
    }
    i = end + 1
  }
  std.ui.close ()
}

fn view = {
  for i in 0..std.ui.keyn {
    if std.ui.keycodes[i] == std.ui.KEY_ESC then {
      close ()
      return
    }
  }
  let shade = std.ui.press 752 std.ui.Box { overlay = true, w = std.ui.FILL, across = std.ui.Center, along = std.ui.Center, color = 0x38CD000000000000 }
  std.ui.open std.ui.Box { w = look.min 480 std.ui.winw, pad = 24, gap = 10, color = look.WHITE }
  std.ui.text (if author then "Share program" else "Add by hash") look.BLACK
  if phase == Entry then {
    var submit = false
    let n = std.ui.keyn
    std.ui.keyn = 0
    for i in 0..n {
      let code = std.ui.keycodes[i]
      let mods = std.ui.keymods[i]
      if code == 47 && mods == std.scene.MOD_META then {
        if signin.available then signin.requestpaste () else note "Mac paste is unavailable. Type the source hash."
      } else {
        signin.pasting = false
        std.ui.keycodes[0] = code
        std.ui.keymods[0] = mods
        std.ui.keyn = 1
        if std.ui.edit (ref field) then submit = true
      }
    }
    std.ui.open std.ui.Box { w = std.ui.FILL, pad = 8, color = look.LIGHTGREY, clip = true }
    if field.len == 0 then std.ui.text "Paste a source hash (Command-V)" look.GREY else std.ui.para field.text[0..field.len] look.BLACK
    std.ui.close ()
    if submit then validate ()
  } else {
    if name.len > 0 then std.ui.para name look.BLACK
    if root.len == 64 then std.ui.para (look.sourcehash root) look.GREY
  }
  if phase == Checking then std.ui.text "Checking local source..." look.BLACK
  if phase == Confirm then std.ui.para (if localprogram then "Add and play this local version?" else "Fetch and play this version from its author?") look.BLACK
  if phase == Publishing then std.ui.text "Publishing..." look.BLACK
  if phase == Shared then std.ui.para "Hash copied to the Mac clipboard. Keep Garden online to serve this version." look.BLACK
  if phase == Adding then std.ui.text "Installing verified source..." look.BLACK
  if phase == Building then std.ui.text "Building and opening the installed program..." look.BLACK
  if message.len > 0 then std.ui.para message look.BLACK
  std.ui.open std.ui.Box { row = true, w = std.ui.FILL, gap = 8, along = std.ui.End }
  if phase == Entry || phase == Confirm || phase == Checking || phase == Failed then {
    if look.button 753 "Cancel" false then close ()
  } else if look.button 757 "Close" false then close ()
  if phase == Entry && look.button 754 "Review" true then validate ()
  if phase == Confirm && look.button 755 "Add" true then proceed ()
  if (phase == Failed || phase == Fetching) && look.button 756 "Retry" true then {
    polling = false
    generation = generation + 1
    proceed ()
  }
  std.ui.close ()
  if phase == Entry then installed ()
  std.ui.close ()
  std.ui.close ()
}
