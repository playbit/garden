-- The hash belongs to this dialog. Neither a branch notification nor an
-- account reply resolves the selected name again. A generation also keeps
-- a late preview or transfer status out of a subsequently opened dialog.
type Phase = enum#u32 Closed#0 | Entry#1 | Checking#2 | Confirm#3 | SigningIn#4 | Preparing#5 | Fetching#6 | Building#7 | Publishing#8 | Shared#9 | Failed#10 | Connecting#11 | Copying#12

type Action = enum#u32 Share#0 | Run#1 | Add#2 | Keep#3 | Pin#4

global phase Phase = Closed
global hasaccount bool
global action Action = Add
global generation int
global statusowed bool
global polling bool

-- The dialog's field and its text, a base58 hash's bytes at most
-- (sys.home.look.parsehash), and whether the field takes the keys at
-- the dialog's next description.
const HASH int = 44

global field std.ui.Field = std.ui.Field { }
global hashtext arr HASH byte = arr HASH byte
global wantkeys bool = false
global root buffer 64 byte = buffer 64 byte
global name buffer 592 byte = buffer 592 byte
global message buffer 512 byte = buffer 512 byte
global pins buffer 12288 byte = buffer 12288 byte

fn note s str = {
  trim message
  data.addtext (ref message) s
}

fn close = {
  sign_in.pasting = false
  generation = generation + 1
  phase = Closed
  polling = false
  std.ui.letgo ()
  std.ui.again ()
}

fn cancel = {
  if action == Keep then {
    files.busy = false
    files.offer = None
  }
  close ()
}

fn start choice Action = {
  close ()
  action = choice
  let _ = std.ui.set (ref field) hashtext ""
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

fn enter choice Action = {
  start choice
  phase = Entry
  wantkeys = true
  if choice == Add && !real.queue real.AskInstalled generation "" "" "" then note "Installed programs could not be read."
}

fn hashbuttons = std.ui.box { row = true, gap = 6 } {
  if look.button 99998 "Run by hash..." false then enter Run
  if look.button 99999 "Add by hash..." false then enter Add
}

fn keep hash arr 32 byte = {
  start Keep
  files.busy = true
  files.status = std.fs.Ok
  data.add (ref root) (fs.shared.hex hash)
  submit ()
}

-- Install only the exact program whose status the person saw.
-- No file grant or launch follows this request.
fn pin hash arr 32 byte = {
  start Pin
  data.add (ref root) (fs.shared.hex hash)
  submit ()
}

fn publish hash str, full str = {
  start Share
  data.add (ref root) hash
  for b in full { push name b }
  submit ()
}

fn account = {
  if sign_in.needsupdate then {
    fail sign_in.UPDATENOTICE
  } else if hasaccount && sign_in.name.len == 0 then {
    phase = SigningIn
    sign_in.dialog = true
    sign_in.wish = 1
    std.ui.letgo ()
    std.ui.again ()
  } else confirmed ()
}

-- Source can prepare a pin or complete it from the public read origin
-- while signed out. Ask for the account if Source needs a peer transfer.
fn submit = if action == Share then account () else confirmed ()

fn confirmed = {
  trim message
  if action == Share then {
    phase = Publishing
    if !ask real.AskShare then return
  } else {
    phase = Preparing
    if !ask (if action == Run then real.AskStatus else real.AskAdd) then return
  }
  std.ui.again ()
}

-- What the clipboard gave takes the place of what the field held, and
-- is checked as Enter in it would be: a text the field does not take
-- (sys.home.sign_in.insert) leaves it empty.
fn paste text str = if phase == Entry && sign_in.pasting then {
  sign_in.pasting = false
  let _ = std.ui.set (ref field) hashtext ""
  sign_in.insert (ref field) hashtext text true
  validate ()
}

fn validate = {
  sign_in.pasting = false
  trim root
  trim name
  if let hash = look.parsehash hashtext[0..field.len] then root = hash else {
    note "Enter the full base58 source hash."
    std.ui.again ()
    return
  }
  trim message
  if action == Run then {
    phase = Confirm
    std.ui.again ()
    return
  }
  phase = Checking
  if !real.queue real.AskPreview generation "" root "" then {
    phase = Entry
    wantkeys = true
    note "Home is busy. Review this hash again."
  }
  std.ui.again ()
}

-- A file opener needs the launcher's scoped OpenFile argument. Resume
-- the original Open instead of running the pin as a desktop client.
fn build = {
  if action == Pin then {
    programs.refresh ()
    devices.refresh ()
    close ()
    return
  }
  if action == Keep then {
    close ()
    files.dispatch files.Open
    return
  }
  phase = Building
  if !ask real.AskRun then return
  std.ui.again ()
}

fn watching -> bool = phase == Fetching || phase == Connecting || phase == Shared

fn advance = {
  if sign_in.needsupdate && watching () then fail sign_in.UPDATENOTICE
  if phase == SigningIn && sign_in.dialog && sign_in.name.len > 0 && !sign_in.pending then sign_in.close ()
  if phase == SigningIn && !sign_in.dialog then {
    if sign_in.name.len == 0 then fail "Sign in was cancelled." else confirmed ()
  }
  if statusowed && watching () && !polling then {
    statusowed = false
    polling = ask real.AskStatus
  }
}

fn answer a real.Ask, result int, text str, err str = {
  if a.cell != generation then return
  if a.kind == real.AskRun && a.name.len == 0 && phase == Building then {
    if result >= 0 then close () else fail err
    return
  }
  if a.kind == real.AskInstalled && phase == Entry then {
    if result == 0 then {
      for b in text { if pins.len < 12288 then push pins b }
    } else note "Installed programs could not be read."
    return
  }
  if !data.same a.where root then return
  if a.kind == real.AskShare && phase == Publishing then {
    if result == 0 then {
      phase = Copying
      clip.copyhash = true
    } else fail (if err.len > 0 then err else "Could not publish this revision.")
  } else if a.kind == real.AskPreview && phase == Checking then {
    if result != 0 then {
      phase = Entry
      wantkeys = true
      note (if err.len > 0 then err else "This hash does not identify a runnable function.")
    } else {
      for b in text { if name.len < 592 then push name b }
      phase = Confirm
    }
  } else if a.kind == real.AskStatus && phase == Preparing && action == Run then {
    if result != 0 then {
      fail (if err.len > 0 then err else "Could not check this revision.")
    } else if real.starts text "installed " then build () else {
      let _ = ask real.AskOnDemand
    }
  } else if (a.kind == real.AskAdd || a.kind == real.AskOnDemand) && phase == Preparing then {
    if result != 0 then {
      if action == Pin then fail "Could not keep this program and its assets offline. The drawing is unchanged." else if action == Keep && real.starts err "source: assign peer=" then fail "No source publisher is connected. Connect and try again." else fail (if err.len > 0 then err else "Could not prepare this revision.")
    } else if real.starts text (if action == Run then "ready locally" else "installed locally") then build () else if real.starts text "fetching" then {
      if sign_in.needsupdate || hasaccount && sign_in.name.len == 0 then {
        account ()
        return
      }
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
    if result == 0 && (real.starts text "installed " || action == Run && real.starts text "on-demand ") then {
      note text[0..real.lineend text 0]
      build ()
    } else if result == 0 && real.starts text "fetching " then {
      if !real.starts text "fetching 0 objects " then note text[0..real.lineend text 0]
    } else fail (if err.len > 0 then err else "Transfer stopped. Check that the author is online and try again.")
  }
}

fn installed = {
  use std.ui
  if pins.len == 0 then return
  ui.text "Play installed programs" look.GREY
  ui.box { w = ui.FILL, h = look.min 132 (ui.winh / 4), scroll = true } {
    var i = 0
    while i < pins.len {
      let end = real.lineend pins i
      if end > i + 65 && pins[i + 64] == 32 && look.ishex pins[i..i + 64] then {
        let row = ui.press (800 + i) { w = ui.FILL, pady = 4, gap = 2 } {
          ui.cut pins[i + 65..end] look.BLACK ui.Start
          ui.para (look.sourcehash pins[i..i + 64]) look.GREY
        }
        if row.clicked then {
          trim root
          data.add (ref root) pins[i..i + 64]
          build ()
        }
      }
      i = end + 1
    }
  }
}

-- The dialog, over all of Home. Escape closes it, whatever has the
-- keys: the keys up to it are taken out, and those after it are for
-- what the dialog was over. Its field has the keys from when it opens;
-- the field's paste chord asks the clipboard, which answers later
-- (sys.home.clip), its copy and its cut go there, and its Enter checks
-- the hash as Review does.
fn view = {
  use std.ui
  for i in 0..ui.keyn {
    if ui.keyevents[i].logical == ui.KEY_ESC then {
      ui.used (i + 1)
      cancel ()
      return
    }
  }
  ui.press 752 { overlay = true, w = ui.FILL, across = ui.Center, along = ui.Center, color = 0x38CD000000000000 } {
    ui.box { w = look.min 480 ui.winw, pad = 24, gap = 10, color = look.WHITE, radius = look.CARDROUND } {
      ui.text (if action == Share then "Share program" else if action == Run then "Run by hash" else if action == Pin then "Keep Offline" else if action == Keep then "Get and Keep" else "Add by hash") look.BLACK
      if phase == Entry then {
        if wantkeys then {
          ui.grab ()
          wantkeys = false
        }
        let submit = ui.latin.field 1 (ref field) hashtext { w = ui.FILL, pad = 8, color = look.LIGHTGREY, radius = look.ROUND } look.BLACK "Paste a source hash (Command-V)" look.GREY (ui.latin.medium ()) { what gesture text =>
          if what == ui.edit.PASTE then clip.requestpaste gesture
          what != ui.edit.PASTE && clip.publish text
        }
        if submit then validate ()
      } else {
        if action == Keep then ui.cut files.choice.name look.BLACK ui.Start else if name.len > 0 then ui.para name look.BLACK
        if root.len == 64 then ui.para (look.sourcehash root) look.GREY
      }
      if phase == Checking then ui.text "Checking local source..." look.BLACK
      if phase == Entry || phase == Confirm then ui.para (if action == Run then "Run this revision and fetch data as needed." else "Add installs this revision for offline use, then opens it.") look.BLACK
      if phase == Publishing then ui.text "Publishing..." look.BLACK
      if phase == Copying then ui.text "Published. Copying the hash..." look.BLACK
      if phase == Shared then ui.para "Hash copied. Keep Garden online to serve this version." look.BLACK
      if phase == Preparing then ui.text (if action == Run then "Preparing to run..." else "Installing for offline use...") look.BLACK
      if phase == Building then ui.text "Building and opening the program..." look.BLACK
      if message.len > 0 then ui.para message look.BLACK
      if action == Keep && (phase == Preparing || phase == Fetching) then ui.para "Cancel stops opening the file. The download may still finish." look.GREY
      ui.box { row = true, w = ui.FILL, gap = 8, along = ui.End } {
        if action == Keep || phase == Entry || phase == Confirm || phase == Checking || phase == Failed then {
          if look.button 753 "Cancel" false then cancel ()
        } else if look.button 757 "Close" false then close ()
        if phase == Entry && look.button 754 "Review" true then validate ()
        if phase == Confirm && look.button 755 (if action == Run then "Run" else "Add") true then submit ()
        if (phase == Failed || phase == Fetching) && look.button 756 "Retry" true then {
          polling = false
          generation = generation + 1
          submit ()
        }
      }
      if phase == Entry then installed ()
    }
  }
}
