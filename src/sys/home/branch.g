-- A browser owns its edit and its review. Only one window may change
-- a thread at a time. Other windows can still read it or work elsewhere.
type Action = enum#u32 New#0 | Edit#1 | Commit#2 | Merge#3 | Discard#4 | Promote#5

type Step = enum#u32 Idle#0 | Naming#1 | Probe#2 | Fork#3 | Session#4 | Opening#5 | Read#6 | Editing#7 | Save#8 | DraftDiff#9 | Head#10 | Compare#11 | Review#12 | Recheck#13 | Clean#14 | Publish#15 | Integrate#16 | Verify#17 | VerifyDraft#18 | Failed#19 | Done#20 | CleanTree#21 | VerifyTree#22

type Page = rec
  step Step,
  action Action,
  thread int,
  window int,
  name buffer 592 byte,
  draft real.Draft,
  head buffer 64 byte,
  stable buffer 64 byte,
  field std.ui.Field,
  code arr 65536 byte,
  input arr 128 byte,
  focus bool,
  keyed bool,
  note buffer 512 byte,
  summary buffer 1024 byte,
  changed bool

global pages arr files.BROWSERS Page

fn page window int -> ref Page = ref pages[frame.FILES - window]
fn active pane ref files.Browser -> bool = (page pane.window).step != Idle

fn holds t int -> bool = {
  for i in 0..files.BROWSERS {
    let p = ref pages[i]
    if p.thread == t && p.step != Idle && p.step != Failed && p.step != Done then return true
  }
  false
}

fn tell p ref Page, text str = {
  trim p.note
  data.addtext (ref p.note) text
  std.ui.again ()
}

fn fail p ref Page, text str = {
  if p.step == Save then p.step = Editing else p.step = Failed
  tell p text
}

fn leave pane ref files.Browser -> bool = {
  let p = page pane.window
  if p.step == Idle then return true
  if p.step == Editing || p.step == Naming then {
    tell p "Save or cancel this edit before leaving."
    return false
  }
  if p.step != Failed && p.step != Done && p.step != Review then return false
  p.step = Idle
  std.ui.again ()
  true
}

fn ask p ref Page, step Step = {
  p.step = step
  trim p.note
  if !real.offer real.AskBranch p.window "" "" "" then fail p "Source is busy. Try again."
  std.ui.again ()
}

fn begin pane ref files.Browser, action Action, t int, name str = {
  let p = page pane.window
  if p.step != Idle then return
  p.action = action
  p.window = pane.window
  p.changed = false
  p.thread = t
  trim p.name
  trim p.note
  trim p.head
  trim p.summary
  p.field = std.ui.Field { }
  if action == New then {
    p.step = Naming
    p.focus = true
    std.ui.again ()
    return
  }
  if action == Promote then {
    if holds data.STABLE then return fail p "Finish reviewing stable in the other browser first."
    trim p.stable
    p.head = look.words name
    return ask p Head
  }
  if t <= data.STABLE || t >= data.threads.len || data.concluded t then return
  if holds t || data.landwait[t] then return fail p "Finish the other operation on this branch first."
  if action == Discard then {
    p.step = Review
    std.ui.again ()
    return
  }
  if action == Edit then {
    if name.len == 0 || name.len >= 592 then return fail p "Cannot edit this path."
    for c in name { push p.name c }
  }
  if action == Merge then ask p Head else ask p Opening
}

fn create p ref Page = {
  if p.field.len == 0 then return tell p "Enter a branch name."
  if p.field.len > 32 then return tell p "Use a shorter name (up to 32 bytes)."
  if data.threads.len >= data.THREADS_MAX || sources.nodes.len + 5 > sources.LIMIT then return tell p "Home has reached its branch limit."
  let name = p.input[0..p.field.len]
  if !answers.oneline name then return tell p "Use a single line for the name."
  var visible = false
  for c in name { if c > 32 then visible = true }
  if !visible then return tell p "Enter a branch name."
  p.thread = data.threads.len
  ask p Probe
}

-- The queue keeps the page occupied until its answer is consumed. Source
-- compares base and working tree together on each guarded operation.
-- The number is not taken yet and can go to another conversation. The
-- answer finds out.
fn sendone g ref std.gateway.Gateway, window int -> bool = {
  use std.gateway
  let p = page window
  let r = if p.step == Probe then look.num "thread-" p.thread else data.refname p.thread
  let s = if p.step == Probe then buffer 64 byte else if p.action == Promote then r else data.sessionname p.thread
  let main = look.words "main"
  let check = gateway.SOURCE_IF_SESSION
  let definition = check | gateway.SOURCE_DEFINITION
  let q = match p.step {
    Probe | Head | Recheck | Verify => real.Query { op = gateway.SourceLog, flags = gateway.SOURCE_HEAD, where = r }
    Fork => real.Query { op = gateway.SourceMerge, where = r, other = main }
    Session | Clean | VerifyDraft => real.Query { op = gateway.SourceSessions, session = s }
    Opening => real.Query { op = gateway.SourceOpen, flags = gateway.SOURCE_RESUME, session = s, where = r }
    Read => real.Query { op = gateway.SourceShow, flags = definition, session = s, where = r, name = p.name }
    Save => real.Query { op = gateway.SourcePut, flags = definition, session = s, where = r, name = p.name }
    CleanTree | VerifyTree => real.Query { op = gateway.SourceHash, where = p.head }
    DraftDiff => real.Query { op = gateway.SourceDiff, flags = check, session = s, where = r }
    Compare => real.Query { op = gateway.SourceDiff, where = (if p.action == Promote then p.stable else main), other = p.head }
    Publish => real.Query { op = gateway.SourceCommit, flags = check, session = s, where = r }
    Integrate => real.Query { op = gateway.SourceMerge, where = (if p.action == Promote then r else main), other = p.head }
    Idle | Naming | Editing | Review | Failed | Done => return false
  }
  let guard = if q.flags & check != 0 then sha256 (encode p.draft) else arr 32 byte
  let text = if p.step == Save then p.code[0..p.field.len] else if p.step == Publish then p.input[0..p.field.len] else ""
  gateway.sourceat g q.op q.flags q.session q.where q.name q.other text 0 guard
}

fn snapshot draft ref real.Draft, r str, text str -> bool = {
  let n = r.len
  if text.len != n + 196 || !data.same text[0..n] r || !look.ishex text[n + 1..n + 65] || !look.ishex text[n + 66..n + 130] || !data.same text[n + 131..n + 195] real.ZERO_HASH then return false
  draft.base = look.unhex text[n + 1..n + 65]
  draft.root = look.unhex text[n + 66..n + 130]
  true
}

fn summary p ref Page, text str = {
  trim p.summary
  var i = 0
  var lines = 0
  while i < text.len {
    let end = real.lineend text i
    if lines < 8 && p.summary.len + end - i < 960 then {
      if p.summary.len > 0 then push p.summary 10
      if end > i + 2 && text[i + 1] == 32 then {
        let kind = if text[i] == 43 then "Added" else if text[i] == 45 then "Removed" else "Modified"
        for c in kind { push p.summary c }
        for c in "    " { push p.summary c }
        for c in text[i + 2..end] { push p.summary c }
      } else for c in text[i..end] {
        push p.summary c
      }
    } else {
      for c in "\nMore changes in the branch..." { push p.summary c }
      break
    }
    lines = lines + 1
    i = end + 1
  }
}

fn finish p ref Page, message str = {
  p.step = Done
  data.rediff p.thread
  programs.refresh ()
  tell p message
}

fn busy t int -> bool = data.activity[t].len > 0 || data.waiting t > 0 || data.landwait[t]

-- A notification can arrive between any two replies, even when there
-- was no work session to guard. Keep checking until the final head read.
fn changed t int = {
  for i in 0..files.BROWSERS {
    let p = ref pages[i]
    if (p.action == Merge || p.action == Promote) && p.thread == t then p.changed = true
  }
}

fn pending p ref Page = {
  data.touched (data.sessionname p.thread)
  fail p "Source has a pending merge. Check it with garden src conflicts "
  data.addtext (ref p.note) (data.sessionname p.thread)
  data.addtext (ref p.note) ". Resolve and commit it before continuing."
}

-- A diff can omit a comment-only namespace, and a conflict can keep
-- our tree. Reject pending merges and compare the session root directly
-- with the immutable commit's root before the final ref check.
fn check p ref Page, result int, text str = {
  let verifying = p.step == Verify || p.step == VerifyDraft || p.step == VerifyTree
  let diagnostic = if verifying then "The reviewed commit was merged. Home could not verify that the branch is still clean, so it remains open." else "The branch changed. Review its latest changes before merging."
  if real.cut || p.changed || busy p.thread then return fail p diagnostic
  if p.step == Clean || p.step == VerifyDraft then {
    if result == std.gateway.SOURCE_CHANGED then return ask p (if verifying then Verify else Recheck)
    if result != 0 || !snapshot (ref p.draft) (data.refname p.thread) text then return fail p diagnostic
    return ask p (if verifying then VerifyTree else CleanTree)
  }
  if result != 0 || text.len != 65 || text[64] != 10 || !look.ishex text[0..64] then return fail p diagnostic
  if p.step == CleanTree || p.step == VerifyTree then {
    if !data.same p.draft.root (look.unhex text[0..64]) then {
      if verifying then return fail p diagnostic
      return fail p "The saved draft differs from this commit. Review the whole draft in Source before merging."
    }
    return ask p (if verifying then Verify else Recheck)
  }
  if p.step == Head then {
    p.head = look.words text[0..64]
    ask p Compare
  } else if !data.same p.head text[0..64] then fail p diagnostic else if verifying then {
    data.landing p.thread
    finish p "The conversation is closed. Existing drawings keep their current revisions."
  } else ask p Integrate
}

-- Compare two immutable commits. A moved main cannot redirect the
-- promotion. Check the destination again before merging into stable.
fn promotion p ref Page, result int, text str, err str = {
  if p.changed && p.step != Integrate then return fail p "Stable changed. Review the comparison again."
  if p.step == Head || p.step == Recheck then {
    var stable = buffer 64 byte
    if result == 0 && !real.cut && text.len == 65 && text[64] == 10 && look.ishex text[0..64] then {
      stable = look.words text[0..64]
    } else if result == 0 || !real.noref () then return fail p "Cannot read stable. Refresh the project and try again."
    if p.step == Recheck then {
      if !data.same stable p.stable then return fail p "Stable changed. Review the comparison again."
      return ask p Integrate
    }
    p.stable = stable
    if stable.len > 0 then return ask p Session
    p.step = Review
    return
  }
  if p.step == Session then {
    if result == 0 then return fail p "A Source session is named stable. Finish that session before promoting."
    if result != std.gateway.SOURCE_CHANGED then return fail p "Could not verify the stable ref. Try again."
    if data.same p.stable p.head then return finish p "Stable already points to this commit."
    return ask p Compare
  }
  if result != 0 then return fail p (if err.len > 0 then err else "Source could not complete the promotion.")
  if p.step == Compare then {
    if real.cut then return fail p "This comparison is too large. Review it in Source before promoting."
    summary p text
    p.step = Review
  } else if p.step == Integrate then {
    data.touched "stable"
    sources.refresh (files.bywindow p.window)
    finish p "Merged the reviewed commit into stable. Existing sessions keep their revisions."
  }
}

fn answer window int, result int, text str, err str = {
  let p = page window
  let t = p.thread
  let step = p.step
  if p.action == Promote then return promotion p result text err
  if step == Probe then {
    if t != data.threads.len then return fail p "Another branch was created. Start again."
    if result == 0 then return fail p "This branch number is already in use in Source."
    if !real.noref () then return fail p "Could not check the new branch in Source."
    let _ = data.start p.input[0..p.field.len] "main"
    data.save ()
    ask p Fork
    return
  }
  if data.concluded t then return fail p "This branch is closed."
  if step == Publish && result == 3 then return pending p
  if step == Head || step == Recheck || step == Clean || step == CleanTree || step == Verify || step == VerifyDraft || step == VerifyTree then return check p result text
  if result != 0 || real.cut then {
    if result == std.gateway.SOURCE_CHANGED then return fail p "The draft changed elsewhere. Copy your edits before reopening it."
    if real.cut then return fail p "This Source reply is too large to show in full."
    if err.len > 0 then return fail p err
    return fail p "Source refused the request. Review the branch and try again."
  }
  if step == Fork then {
    let root = work.ensure t
    if root == 0 then return fail p "Branch created. Reopen Home to browse it."
    p.step = Idle
    data.rediff t
    let pane = files.bywindow window
    files.visit pane root (root - 3)
    return
  }
  if step == Opening then {
    data.touched (data.sessionname t)
    return ask p Session
  }
  if step == Session then {
    if !snapshot (ref p.draft) (data.refname p.thread) text then return fail p "This session belongs to another branch or has unresolved conflicts."
    ask p (if p.action == Edit then Read else DraftDiff)
    return
  }
  if step == Read then {
    p.field = std.ui.Field { flags = std.ui.FIELD_MULTI }
    if text.len == 0 || !std.ui.set (ref p.field) p.code text then return fail p "Cannot load this definition."
    p.focus = true
    p.step = Editing
    return
  }
  if step == Save then {
    data.touched (data.sessionname t)
    if text.len != 65 || !look.ishex text[0..64] then {
      p.step = Failed
      return tell p "Draft saved. Review Changes to verify the new revision."
    }
    p.draft.root = look.unhex text[0..64]
    finish p "Draft saved on this branch. Review the changes before committing."
    return
  }
  if step == Publish then {
    if text.len == 65 && look.ishex text[0..64] then p.head = look.words text[0..64]
    data.touched (data.refname t)
    finish p "Committed to this branch. Main is unchanged."
    return
  }
  if step == Integrate then {
    data.touched "main"
    sources.refresh (files.bywindow window)
    ask p VerifyDraft
    return
  }
  if step == DraftDiff && text.len == 0 then return fail p "No definition changes to review. Go back to check the current branch."
  summary p text
  p.step = Review
  p.focus = p.action == Commit
}

fn actions pane ref files.Browser, t int = {
  if holds t || data.landwait[t] then {
    std.ui.label "In progress" look.colors.quiet 11 false
    return
  }
  data.wantcompared t
  if look.button 39 "Discard..." false then begin pane Discard t ""
  if data.diffs[t] != data.Filled then return
  if data.hassession[t] && data.compared[t] == data.Filled && data.uncommitted[t] then {
    if look.button 40 "Commit..." true then begin pane Commit t ""
  } else if data.landable t && (data.hassession[t] || data.hasref[t]) then {
    if look.button 41 "Merge..." true then begin pane Merge t ""
  }
}

fn paste text str, full bool = {
  let p = page (frame.front ())
  if p.step == Idle then return work.paste text full
  if !clip.asked (ref p.field) then return
  if p.step == Editing then {
    if full || !std.ui.paste (ref p.field) p.code text then tell p "Paste is too large for this definition."
  } else if p.step == Naming || p.step == Review && p.action == Commit then {
    if full || !std.ui.paste (ref p.field) p.input text then tell p "Could not paste this text."
  }
}

fn label p ref Page -> str = {
  if p.step == Done then {
    if p.action == Edit then return "Draft Saved"
    if p.action == Commit then return "Committed"
    if p.action == Merge then return "Merged"
    if p.action == Promote then return "Stable"
    return "Discarded"
  }
  match p.action {
    New => "New Branch"
    Edit => "Edit Definition"
    Commit => "Commit Draft"
    Merge => "Merge into main"
    Discard => "Discard Branch"
    Promote => "Review Promotion"
  }
}

fn confirm p ref Page = {
  let t = p.thread
  if p.step == Naming then return create p
  if data.concluded t then return fail p "This branch is closed."
  if p.step == Editing then {
    if p.field.len == 0 then return tell p "Enter a definition before saving."
    return ask p Save
  }
  if p.step != Review then return
  if p.action == Promote then return ask p Recheck
  if p.action == Discard then {
    data.discard t
    finish p "Closed without merging. The conversation and source remain available to read."
  } else if busy t then tell p "Wait until Agent has finished before continuing." else if p.action == Merge then ask p Clean else if p.action == Commit then {
    if p.field.len == 0 then return tell p "Describe the change before committing."
    ask p Publish
  }
}

fn form p ref Page, h int -> bool = {
  let editing = p.step == Editing
  if editing || p.step == Naming || p.step == Review && p.action == Commit then {
    use std.ui
    if p.focus && frame.front () == p.window && !dialog () then {
      ui.grab ()
      p.focus = false
    }
    let focused = p.keyed && frame.front () == p.window
    let value = if editing then p.code[0..p.code.len] else p.input[0..p.input.len]
    let submit = ui.latin.field 3 (ref p.field) value { w = ui.FILL, h = (if editing then look.max 124 (h - 252) else 38), pad = 10, color = look.colors.well, radius = 4, border = (if focused then 1.5 else 0.5), bordercolor = (if focused then look.colors.accent else look.colors.outline) } look.colors.text (if editing then "Definition" else if p.step == Naming then "Branch name" else "Describe the change") look.colors.quiet (ui.latin.medium ()) { what gesture text =>
      if what == ui.edit.PASTE then clip.sourcepaste gesture
      what != ui.edit.PASTE && clip.publish text
    }
    look.keepkeyed (ref p.keyed)
    return submit && !editing
  }
  false
}

fn view pane ref files.Browser, width int = {
  use std.ui
  let p = page pane.window
  let t = p.thread
  let reviewing = p.step == Review
  let editing = p.step == Editing
  let naming = p.step == Naming
  ui.box { row = true, w = ui.FILL, h = 40, padx = 16, gap = 8, across = ui.Center } {
    look.icon (if p.action == Edit then ui.icons.Fn else ui.icons.Branch) look.colors.text
    ui.cuttitle (label p) look.colors.text ui.Start
  }
  ui.box { w = ui.FILL, h = ui.FILL, pad = 18, gap = 14, scroll = true, color = look.colors.window } {
    if p.action == Promote then {
      files.heading "Garden  /  main"
      ui.para (look.sourcehash p.head) look.colors.text
      if p.stable.len > 0 && (reviewing || p.step == Done) then {
        ui.title "Stable at review" look.colors.text
        ui.para (look.sourcehash p.stable) look.colors.quiet
      }
      if reviewing then {
        files.rule ()
        ui.title (if p.stable.len == 0 then "Create stable?" else "Changes from stable") look.colors.text
        if p.summary.len > 0 then ui.para p.summary look.colors.text else if p.stable.len > 0 then ui.para "No definition changes." look.colors.quiet
        ui.para "Promote merges this commit into stable. Running programs, drawings and the next boot stay unchanged." look.colors.quiet
      }
    } else if p.action == New then {
      files.heading "Start from main"
      ui.para "Work on a separate branch of Garden. You can edit its code yourself or ask Agent later." look.colors.quiet
    } else {
      ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
        if editing then ui.cuttitle p.name look.colors.text ui.Start else ui.cuttitle data.threads[t].name look.colors.text ui.Start
        if editing then ui.label "Unsaved draft" look.colors.quiet 11 false else ui.label (data.refname t) look.colors.quiet 11 false
      }
      if editing then ui.para "Save Draft changes this branch only." look.colors.quiet
      if reviewing then {
        if p.action == Discard then {
          files.heading "Close without merging?"
          ui.para "Agent will stop answering here. The conversation, commits and saved draft stay available. Main and existing drawings stay as they are." look.colors.text
          if busy t then ui.para "Work is pending. An operation already running may still finish." look.colors.quiet
        } else {
          if p.action == Merge then {
            ui.title "Commit to merge" look.colors.text
            ui.para (look.sourcehash p.head) look.colors.quiet
            ui.para "Merge this revision into Garden’s main branch and close the conversation. Running programs and existing drawings keep their revisions." look.colors.text
          } else ui.para "Commit all the draft changes below to this branch. Main stays as it is." look.colors.text
          files.rule ()
          if p.summary.len > 0 then ui.para p.summary look.colors.text else ui.para "No differences from main." look.colors.quiet
        }
      }
    }
    if form p pane.height then confirm p
    if p.step == Done && p.action == Merge then files.heading "Merged into main"
    if p.note.len > 0 then ui.para p.note look.colors.text else if !editing && !naming && !reviewing then ui.para (if p.step == Save then "Saving draft..." else if p.step == Publish then "Committing..." else if p.step == Integrate then "Merging..." else "Checking branch...") look.colors.quiet
    if p.step == Done && p.action == Edit then {
      files.rule ()
      ui.title p.name look.colors.text
      let more = revision.lines p.code[0..p.field.len] 0 12 (width - 36)
      if more then ui.text "More in Review Changes" look.colors.quiet
      let entry = sources.runnable pane.place.id
      if entry != 0 then {
        files.rule ()
        ui.title (sources.path entry) look.colors.text
        ui.para "Run Draft opens a separate window. The snapshot and other windows keep their revisions." look.colors.quiet
      }
    }
    if p.step == Done && p.action != Edit && p.action != Promote then {
      if p.head.len > 0 then {
        ui.title "Branch commit" look.colors.text
        ui.para (look.sourcehash p.head) look.colors.quiet
        if look.button 7 "Browse Commit" false then work.opencommit pane p.head
      }
      files.rule ()
      ui.title "Related work" look.colors.text
      let root = work.ensure t
      files.link pane (root - 4) "Branch history" ""
      files.link pane (root - 1) data.threads[t].name (look.num2 (data.count t) " messages")
    }
  }
  ui.box { row = true, w = ui.FILL, h = 48, padx = 12, gap = 8, across = ui.Center, along = ui.End } {
    if p.step == Failed then {
      if look.button 1 "Back" false then { let _ = leave pane }
    } else if p.step == Done then {
      if p.action == Promote then {
        if look.button 2 "Done" true then { let _ = leave pane }
        return
      }
      let changes = p.action == Edit || p.action == Commit
      let entry = if p.action == Edit then sources.runnable pane.place.id else 0
      let run = entry != 0 && !data.concluded t && sharing.phase == sharing.Closed && launch.owner == 0
      if look.button 2 (if changes then "Review Changes" else "Done") (!run) then {
        p.step = Idle
        let root = work.ensure t
        files.reveal pane (if changes then root - 2 else root)
        ui.again ()
      } else if run && look.button 8 "Run Draft" true then {
        p.step = Idle
        sharing.rundraft pane.window entry (fs.shared.hex (sha256 (encode p.draft)))
      }
    } else if editing || naming || reviewing then {
      if look.button 1 "Cancel" false then {
        p.step = Idle
        ui.again ()
      } else if look.button 2 (if editing then "Save Draft" else if naming then "Create Branch" else if p.action == Commit then "Commit" else if p.action == Merge then "Merge into main" else if p.action == Promote then "Promote to stable" else "Discard Branch") true then confirm p
    }
  }
}
