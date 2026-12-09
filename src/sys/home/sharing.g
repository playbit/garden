-- The hash belongs to this dialog. Neither a branch notification nor an
-- account reply resolves the selected name again. A generation also keeps
-- a late preview or transfer status out of a subsequently opened dialog.
type Phase = enum#u32 Closed#0 | Entry#1 | Checking#2 | Confirm#3 | SigningIn#4 | Adding#5 | Fetching#6 | Building#7 | Publishing#8 | Shared#9 | Failed#10 | Connecting#11 | Copying#12

global phase Phase = Closed
global hasaccount bool
global author bool
global localprogram bool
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
  signin.pasting = false
  generation = generation + 1
  phase = Closed
  polling = false
  std.ui.letgo ()
  std.ui.again ()
}

fn start publishrequest bool = {
  close ()
  author = publishrequest
  localprogram = false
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

fn addbutton = if look.button 99999 "Add by hash..." false then {
  start false
  phase = Entry
  wantkeys = true
  if !real.queue real.AskInstalled generation "" "" "" then note "Installed programs could not be read."
}

fn publish hash str, full str = {
  start true
  data.add (ref root) hash
  for b in full { push name b }
  proceed ()
}

fn proceed = {
  if (author || !localprogram) && signin.needsupdate then {
    fail signin.UPDATENOTICE
  } else if (author || !localprogram) && hasaccount && signin.name.len == 0 then {
    phase = SigningIn
    signin.dialog = true
    signin.wish = 1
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

-- What the clipboard gave takes the place of what the field held, and
-- is checked as Enter in it would be: a text the field does not take
-- (sys.home.signin.insert) leaves it empty.
fn paste text str = if phase == Entry && signin.pasting then {
  signin.pasting = false
  let _ = std.ui.set (ref field) hashtext ""
  signin.insert (ref field) hashtext text true
  validate ()
}

fn validate = {
  signin.pasting = false
  trim root
  trim name
  if let hash = look.parsehash hashtext[0..field.len] then root = hash else {
    note "Enter the full base58 source hash."
    std.ui.again ()
    return
  }
  phase = Checking
  trim message
  if !real.queue real.AskPreview generation "" root "" then {
    phase = Entry
    wantkeys = true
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
  if signin.needsupdate && watching () then fail signin.UPDATENOTICE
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
      localprogram = text.len > 0
      for b in text { if name.len < 592 then push name b }
      phase = Confirm
    }
  } else if a.kind == real.AskAdd && phase == Adding then {
    if result != 0 then fail (if err.len > 0 then err else "Could not install this program.") else if real.starts text "installed locally" then build () else if real.starts text "fetching" then {
      localprogram = false
      if hasaccount && signin.name.len == 0 then {
        proceed ()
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
    if result == 0 && real.starts text "installed " then {
      note text[0..real.lineend text 0]
      build ()
    } else if result == 0 && real.starts text "fetching " then {
      if !real.starts text "fetching 0 objects " then note text[0..real.lineend text 0]
    } else fail (if err.len > 0 then err else "Transfer stopped. Check that the author is online and try again.")
  }
}

fn outcome id int, status u32 = {
  if phase == Building && id == data.runid && data.runstate == data.RunBuilding && status == u32 std.gateway.RunStarted then close ()
}

fn installed = {
  use std.ui
  if pins.len == 0 then return
  ui.text "Play installed programs" look.GREY
  ui.box ui.Box { w = ui.FILL, h = look.min 132 (ui.winh / 4), scroll = true } {
    var i = 0
    while i < pins.len {
      let end = real.lineend pins i
      if end > i + 65 && pins[i + 64] == 32 && look.ishex pins[i..i + 64] then {
        let row = ui.press (800 + i) ui.Box { w = ui.FILL, pady = 4, gap = 2 } {
          ui.cut pins[i + 65..end] look.BLACK ui.Start
          ui.para (look.sourcehash pins[i..i + 64]) look.GREY
        }
        if row.clicked then {
          trim root
          data.add (ref root) pins[i..i + 64]
          localprogram = true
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
    if ui.keycodes[i] == ui.KEY_ESC then {
      ui.used (i + 1)
      close ()
      return
    }
  }
  ui.press 752 ui.Box { overlay = true, w = ui.FILL, across = ui.Center, along = ui.Center, color = 0x38CD000000000000 } {
    ui.box ui.Box { w = look.min 480 ui.winw, pad = 24, gap = 10, color = look.WHITE, radius = look.CARDROUND } {
      ui.text (if author then "Share program" else "Add by hash") look.BLACK
      if phase == Entry then {
        if wantkeys then {
          ui.grab ()
          wantkeys = false
        }
        let submit = ui.latin.field 1 (ref field) hashtext ui.Box { w = ui.FILL, pad = 8, color = look.LIGHTGREY, radius = look.ROUND } look.BLACK "Paste a source hash (Command-V)" look.GREY (ui.latin.medium ()) { what gesture text =>
          if what == ui.edit.PASTE then clip.requestpaste gesture
          what != ui.edit.PASTE && clip.publish text
        }
        if submit then validate ()
      } else {
        if name.len > 0 then ui.para name look.BLACK
        if root.len == 64 then ui.para (look.sourcehash root) look.GREY
      }
      if phase == Checking then ui.text "Checking local source..." look.BLACK
      if phase == Confirm then ui.para (if localprogram then "Add and play this local version?" else "Fetch and play this version from its author?") look.BLACK
      if phase == Publishing then ui.text "Publishing..." look.BLACK
      if phase == Copying then ui.text "Published. Copying the hash..." look.BLACK
      if phase == Shared then ui.para "Hash copied. Keep Garden online to serve this version." look.BLACK
      if phase == Adding then ui.text "Installing verified source..." look.BLACK
      if phase == Building then ui.text "Building and opening the installed program..." look.BLACK
      if message.len > 0 then ui.para message look.BLACK
      ui.box ui.Box { row = true, w = ui.FILL, gap = 8, along = ui.End } {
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
      }
      if phase == Entry then installed ()
    }
  }
}
