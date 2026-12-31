-- The hash belongs to this dialog. Neither a branch notification nor an
-- account reply resolves the selected name again. A generation also keeps
-- a late preview or transfer status out of a subsequently opened dialog.
type Phase = enum#u32 Closed#0 | Entry#1 | Checking#2 | Confirm#3 | SigningIn#4 | Preparing#5 | Fetching#6 | Building#7 | Publishing#8 | Shared#9 | Failed#10 | Connecting#11 | Copying#12 | Uncopied#13

type Action = enum#u32 Share#0 | Run#1 | Add#2 | Keep#3 | Pin#4 | Try#5 | Inspect#6 | Window#7 | Read#8 | Draft#9

global phase Phase = Closed
global hasaccount bool
global action Action = Add
global holds bool
global generation int
global draftspace int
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
  if !receiving () then {
    sign_in.pasting = false
    std.ui.letgo ()
  }
  if phase == Copying then {
    clip.copyhash = false
    clip.copyid = 0
  }
  generation = generation + 1
  phase = Closed
  polling = false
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
  holds = false
  draftspace = 0
  let _ = std.ui.set (ref field) hashtext ""
  trim root
  trim name
  trim pins
  trim message
}

fn fail reason str = {
  if action == Draft then {
    finder.note finder.owner reason
    close ()
    return
  }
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

-- The Source browser and Programs share a single pending transfer.
-- Let the person cancel it explicitly before starting another.
fn progress = {
  std.ui.label (if action == Draft && phase == Preparing then "Checking draft..." else if finding () then if phase == Fetching then "Fetching program..." else "Checking program..." else if phase == Fetching then "Fetching Sketch..." else "Checking Sketch...") look.colors.quiet 11 false
  if look.button 99997 "Cancel" false then cancel ()
}

fn hashbuttons = std.ui.box { row = true, gap = 6, across = std.ui.Center } {
  if receiving () then progress () else {
    if look.button 99998 "Run by hash..." false then enter Run
    if look.button 99999 "Add by hash..." false then enter Add
  }
}

fn keep hash arr 32 byte = {
  start Keep
  holds = true
  files.busy = true
  files.status = std.fs.Ok
  data.add (ref root) (fs.shared.hex hash)
  submit ()
}

-- Install only the exact program whose status the person saw.
-- No file grant or launch follows this request. With opener, asked from a
-- drawing or its versions, the program is also held ready to run.
fn pin hash arr 32 byte, opener bool = {
  start Pin
  holds = opener
  data.add (ref root) (fs.shared.hex hash)
  submit ()
}

fn offer item programs.Version = {
  start Share
  data.add (ref root) (fs.shared.hex item.hash)
  for b in programs.title item { push name b }
  phase = Confirm
}

fn finding -> bool = phase != Closed && (action == Inspect || action == Window || action == Draft || action == Read)
fn receiving -> bool = (action == Try || finding ()) && (phase == Preparing || phase == Fetching || phase == Building)
fn modal -> bool = phase != Closed && !receiving ()
fn demand -> bool = action == Run || action == Try || finding ()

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
    if !ask (if demand () then real.AskStatus else real.AskAdd) then return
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
  if demand () then {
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
  if holds then {
    phase = Building
    programs.refresh ()
    if !devices.ask prepare.Hold generation (look.unhex root) then held generation (-8)
    std.ui.again ()
    return
  }
  if action == Pin then {
    programs.refresh ()
    devices.refresh ()
    close ()
    return
  }
  if action == Read then {
    let hash = look.unhex root
    close ()
    revision.show hash 0
    return
  }
  phase = Building
  if finding () then {
    let _ = ask real.AskEntry
    return
  }
  if !ask (if action == Try then real.AskEntry else real.AskRun) then return
  std.ui.again ()
}

-- Closing the dialog leaves a hold that init has begun to finish. A file
-- waiting for its program opens even when the program could not be held.
fn held request int, status int = {
  if request != generation || phase != Building then return
  if action == Keep then {
    close ()
    return files.dispatch files.Open
  }
  if status == 0 then return close ()
  fail (if status == FULL then "The program is stored here, but there is no room left to keep it ready offline." else if status == prepare.NOCOMPILER then "The program is stored here, but this Garden has no compiler to prepare it for offline use." else if status == prepare.BUSY then "The program is stored here. Home was too busy to prepare it for offline use. Retry." else "The program is stored here, but it could not be prepared for offline use.")
}

const FULL int = -5

fn watching -> bool = phase == Fetching || phase == Connecting || phase == Shared

fn copyhash = {
  trim message
  polling = false
  phase = Copying
  clip.copyhash = true
  std.ui.again ()
}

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

-- The namespace belongs to an immutable Code visit. Only resolve its
-- main against the saved working tree, the branch's head when no session
-- is open. No new session or commit is made.
fn rundraft window int, space int, guard str = {
  if phase != Closed || launch.owner != 0 then return
  let t = (sources.node (sources.node space).root).thread
  if data.concluded t then return finder.note window "This branch is closed."
  let path = sources.path space
  if path.len == 0 || path.len > 123 then return finder.note window "This program name is too long to run."
  finder.owner = window
  finder.note window ""
  start Draft
  draftspace = space
  phase = Preparing
  var entry = buffer 128 byte
  data.add128 (ref entry) path
  data.add128 (ref entry) ".main"
  if !real.queue (if guard.len == 0 then real.AskDraft else real.AskDraftHash) generation entry (data.refname t) guard then fail "Home is busy. Try again."
  std.ui.again ()
}

-- What Source said to rundraft: the session's state, then the entry's
-- hash. With no session open the branch's head is what was saved last.
fn draftreply a real.Ask, result int, text str, err str = {
  let t = (sources.node (sources.node draftspace).root).thread
  if data.concluded t then return fail "This branch is closed."
  if result == std.gateway.SOURCE_CHANGED then {
    if a.kind == real.AskDraftHash then return fail "The saved draft changed. Review it before running again."
    if !real.queue real.AskDraftHash generation a.name a.where "" then fail "Home is busy. Try again."
    return
  }
  if a.kind == real.AskDraftHash && a.other.len == 0 && result != 0 && real.noref () then return fail "Save a draft first, or choose Run Snapshot."
  if result != 0 || real.cut then return fail (if err.len > 0 then err else "Could not read the draft entry.")
  if a.kind == real.AskDraft then {
    var saved = real.Draft { }
    if !branch.snapshot (ref saved) a.where text then return fail "This session belongs to another branch or has an unresolved merge."
    if !real.queue real.AskDraftHash generation a.name a.where (fs.shared.hex (sha256 (encode saved))) then fail "Home is busy. Try again."
    return
  }
  if text.len < 65 || text[64] != 32 || !look.ishex text[0..64] then return fail "Could not find a runnable main in the saved draft."
  root = look.words text[0..64]
  let hash = look.unhex root
  for i in 0..files.VIEWS {
    let app = ref launch.windows[i]
    if app.scene != 0 && app.space == draftspace && std.ap.equal app.hash hash then {
      close ()
      return frame.open (frame.APP - i)
    }
  }
  submit ()
}

-- On-demand programs can have assets that are not local yet. Read the
-- entry from the retained source, as Show Source does. Preparation
-- separately checks the exact argument declaration.
-- Keep Offline can mask an existing source pin with its transfer status.
fn answer a real.Ask, result int, text str, err str = {
  if a.cell != generation then return
  if action == Draft && phase == Preparing && (a.kind == real.AskDraft || a.kind == real.AskDraftHash) then return draftreply a result text err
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
    if result == 0 then copyhash () else fail (if err.len > 0 then err else "Could not publish this revision.")
  } else if a.kind == real.AskEntry && phase == Building && finding () then {
    let end = real.lineend text 0
    if result != 0 || end == 0 || end > 128 || end == text.len then return fail "Could not read the entry for this revision."
    trim name
    for b in text[0..end] { push name b }
    let _ = ask real.AskWindowType
  } else if a.kind == real.AskWindowType && phase == Building && finding () then {
    if result != 0 || !std.ap.equal (files.binding result text).argument (sourceof std.start.Grants) then {
      fail (if data.same name "sketch.window.main" then "This version of Sketch needs a drawing. Choose Try by Hash in Programs." else "This entry cannot open with just a window. It needs a different argument than std.start.Grants.")
      return
    }
    let hash = look.unhex root
    close ()
    if action == Inspect then finder.inspect hash name else launch.start finder.owner hash (finder.title name) draftspace
  } else if a.kind == real.AskEntry && phase == Building && action == Try then {
    if result != 0 then {
      fail "Could not read this version of Sketch. Check that the author is online."
    } else if !real.starts text "sketch.window.main\n" then {
      phase = Entry
      wantkeys = true
      note "This is not a Sketch drawing program. Check the hash."
    } else if trial.file != 0 || trial.preparing () || trial.modal () || files.opening then {
      fail "Finish the current trial or wait for Personal, then try again."
    } else {
      let entry = look.unhex root
      close ()
      trial.received entry
    }
  } else if a.kind == real.AskPreview && phase == Checking then {
    if result != 0 then {
      phase = Entry
      wantkeys = true
      note (if err.len > 0 then err else "This hash does not identify a runnable function.")
    } else {
      for b in text { if name.len < 592 then push name b }
      phase = Confirm
    }
  } else if a.kind == real.AskEntry && phase == Preparing && action == Read then {
    if result == 0 then build () else { let _ = ask real.AskOnDemand }
  } else if a.kind == real.AskStatus && phase == Preparing && demand () then {
    if result != 0 then {
      fail (if err.len > 0 then err else "Could not check this revision.")
    } else if real.starts text "installed " || action == Read && real.starts text "on-demand " then {
      build ()
    } else if action == Read && (real.starts text "failed " || real.starts text "fetching ") then {
      let _ = ask real.AskEntry
    } else {
      let _ = ask real.AskOnDemand
    }
  } else if (a.kind == real.AskAdd || a.kind == real.AskOnDemand) && phase == Preparing then {
    if result != 0 then {
      if action == Pin then fail "Could not keep every asset offline. Check your connection or the local asset source, then retry." else if (action == Keep || action == Try) && real.starts err "source: assign peer=" then fail "No source publisher is connected. Connect and try again." else fail (if err.len > 0 then err else "Could not prepare this revision.")
    } else if real.starts text (if demand () then "ready locally" else "installed locally") then build () else if real.starts text "fetching" then {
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
    if result == 0 && (real.starts text "installed " || demand () && real.starts text "on-demand ") then {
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
  ui.text "Play installed programs" look.colors.quiet
  ui.box { w = ui.FILL, h = look.min 132 (ui.winh / 4), scroll = true } {
    var i = 0
    while i < pins.len {
      let end = real.lineend pins i
      if end > i + 65 && pins[i + 64] == 32 && look.ishex pins[i..i + 64] then {
        let row = ui.press (800 + i) { w = ui.FILL, pady = 4, gap = 2 } {
          ui.cut pins[i + 65..end] look.colors.text ui.Start
          ui.para (look.sourcehash pins[i..i + 64]) look.colors.quiet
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
  ui.press 752 { overlay = true, w = ui.FILL, h = ui.FILL, across = ui.Center, along = ui.Center, color = look.SHADE } {
    ui.box { w = look.min 526 ui.winw, radius = 5, clip = true, color = look.colors.chrome, shadow = 24, shadowy = 12, shadowcolor = look.SHADOW, border = 0.5, bordercolor = look.colors.outline } {
      ui.box { w = ui.FILL, h = 24, along = ui.Center, across = ui.Center, color = look.colors.titlebar } {
        ui.title (if finding () then "Open by Hash" else if action == Share then "Share Program" else if action == Try then "Try Sketch by Hash" else if action == Run then "Run by hash" else if action == Pin then "Keep Offline" else if action == Keep then "Get and Keep" else "Add by hash") look.colors.text
      }
      ui.box { w = ui.FILL, pad = 24, gap = 16 } {
        if phase == Entry then {
          if wantkeys then {
            ui.grab ()
            wantkeys = false
          }
          let submit = ui.latin.field 1 (ref field) hashtext { w = ui.FILL, pad = 8, color = look.colors.window, radius = look.ROUND } look.colors.text "Paste a source hash (Command-V)" look.colors.quiet (ui.latin.medium ()) { what gesture text =>
            if what == ui.edit.PASTE then clip.requestpaste gesture
            what != ui.edit.PASTE && clip.publish text
          }
          if submit then validate ()
        } else {
          if action == Keep then ui.cut files.choice.name look.colors.text ui.Start else if action == Try && phase == Confirm then files.heading "Try a shared version of Sketch?" else if action == Share && name.len > 0 then ui.cuttitle name look.colors.text ui.Start else if name.len > 0 then ui.para name look.colors.text
          if root.len == 64 then ui.para (look.sourcehash root) look.colors.quiet
        }
        if phase == Checking then ui.text "Checking local source..." look.colors.text
        if phase == Entry || phase == Confirm then ui.para (if action == Share then "Anyone with this hash can get the code and its dependencies while you are online. This shares no drawings or invitations." else if action == Try then "Try this version in a blank, temporary drawing. Your saved drawings and default will stay the same." else if action == Inspect then "Fetch this revision to inspect it. You can choose whether to open it afterward." else if action == Run then "Run this revision and fetch data as needed." else "Add installs this revision for offline use, then opens it.") look.colors.text
        if phase == Publishing then ui.text "Publishing..." look.colors.text
        if phase == Uncopied then ui.para "Published. Could not copy the hash to the clipboard." look.colors.text
        if phase == Copying then ui.text "Published. Copying the hash..." look.colors.text
        if phase == Shared then ui.para "Hash copied. Keep Garden online to serve this version." look.colors.text
        if phase == Preparing then ui.text (if action == Run then "Preparing to run..." else "Installing for offline use...") look.colors.text
        if phase == Building then ui.text (if holds then "Preparing for offline use..." else "Building and opening the program...") look.colors.text
        if message.len > 0 then ui.para message look.colors.text
        if action == Keep && (phase == Preparing || phase == Fetching) then ui.para "Cancel stops opening the file. The download may still finish." look.colors.quiet
        ui.box { row = true, w = ui.FILL, gap = 8, along = ui.End } {
          if action == Keep || phase == Entry || phase == Confirm || phase == Checking || phase == Failed then {
            if look.button 753 "Cancel" false then cancel ()
          } else if look.button 757 "Close" false then close ()
          if (phase == Uncopied || phase == Shared) && look.button 758 "Copy Hash" (phase == Uncopied) then copyhash ()
          if phase == Entry && look.button 754 "Review" true then validate ()
          if phase == Confirm && look.button 755 (if action == Share then "Share and Copy Hash" else if action == Inspect then "Get Details" else if action == Try then "Try Once" else if action == Run then "Run" else "Add") true then submit ()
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
}
