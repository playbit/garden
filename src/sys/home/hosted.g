-- The page of the workers that Playbit runs for this account. It shows the
-- hosting service's inventory, which is not who is online: a worker that
-- starts or has stopped is in it and signs in to nothing. sys.home.workers
-- does what is pressed here.
fn view pane ref files.Browser = {
  use std.ui
  if generation () == 0 then {
    ui.box { w = ui.FILL, pad = 8, gap = 8 } {
      ui.title "Run tests on Playbit" look.colors.text
      ui.para "Sign in to run a test on one of Playbit's machines. Everything on this computer works without it." look.colors.quiet
    }
    files.link pane files.ACCOUNT "" ""
    return
  }
  if sending.offer.stage == sending.Nothing then {
    offer pane
    files.rule ()
    choices ()
  } else prepared ()
  let j = latest ()
  if j >= 0 then {
    files.rule ()
    ui.key 900
    job (ref workers.jobs[j])
  }
  files.rule ()
  inventory ()
}

fn generation -> u64 = if sign_in.name.len == 0 then 0 else workers.generation

-- What a person agrees to with one press.
fn offer pane ref files.Browser = {
  use std.ui
  ui.box { w = ui.FILL, pad = 8, gap = 8 } {
    ui.title "Run tests on Playbit" look.colors.text
    ui.para "One test runs on a worker of its own, and then the worker is released. Playbit records what it used." look.colors.quiet
    ui.box { w = ui.FILL } {
      files.property "Account" sign_in.name
      files.property "Worker" "Small, 1 CPU and 256 MB"
      files.property "At most" "10 minutes"
      files.property "Test" workers.TEST
      let p = target ()
      files.property "Saved in" (if p < 0 then "Home only" else projects.all[p].name)
    }
    if projects.count > 1 && files.button 70 "Another Project" ui.icons.Folder false then {
      chosen = projects.all[(target () + 1) % projects.count].filesystem
      ui.again ()
    }
    let busy = workers.current () >= 0 || workers.wish.waits
    if !workers.offered then ui.para "This Garden has no way to reach Playbit's machines." look.colors.quiet else if !workers.connected && !busy then ui.para (absent ()) look.colors.quiet else if !busy && workers.listed then {
      if person 71 "Run Test" then {
        let i = target ()
        problem = 0
        workers.start workers.generation (if i < 0 then arr 16 byte else projects.all[i].filesystem)
      }
    }
    if workers.wish.waits then ui.para (if workers.build == workers.Built then "Connecting to Playbit..." else "Building the test on this computer...") look.colors.quiet
    if workers.failed then ui.para (if workers.build == workers.Unbuildable then "The test could not be built on this computer. Nothing was started." else "Could not start. Try again.") look.colors.text
    if workers.failed && workers.reason.len > 0 then ui.para workers.reason look.colors.quiet
  }
}

-- A press that spends something counts only when a person makes it.
fn person key int, label str -> bool = {
  let p = files.pushed key label std.ui.icons.Play true
  if p.clicked && p.written then print "home: only a person can press " label "\n"
  p.clicked && !p.written && !files.locked ()
}

-- ---- A test from a project ----

-- What was tested here before, newest first and each once. Its exact version
-- can run on a worker too.
const CHOICES int = 4

fn choices = {
  use std.ui
  ui.box { w = ui.FILL, pad = 8, gap = 8 } {
    ui.title "From your projects" look.colors.text
    var last = 0
    var shown = 0
    while shown < CHOICES {
      let i = earlier last
      if i < 0 then break
      let r = ref tests.results[i]
      last = r.number
      let p = projects.find r.filesystem
      if p < 0 || again i then continue
      shown = shown + 1
      ui.key (700 + shown)
      ui.box { w = ui.FILL, h = 36, row = true, gap = 8, across = ui.Center } {
        look.icon ui.icons.File look.colors.text
        ui.box { w = ui.FILL, gap = 2 } {
          files.caption r.program look.colors.text
          ui.label (origin p r.branch r.revision) look.colors.quiet 11 false
        }
        ui.label (tests.verdict r) look.colors.quiet 11 false
        if workers.offered && sending.ready () && files.button 1 "Prepare..." ui.icons.Play false then {
          let _ = sending.prepare r.filesystem r.branch r.revision r.program
        }
      }
    }
    if shown == 0 then ui.para "A test that ran on this computer can run on a worker too. None of a project did yet." look.colors.quiet
  }
}

-- The newest result before this number, or -1. Zero is before none.
fn earlier number int -> int = {
  var newest = -1
  for i in 0..tests.results.len {
    let n = tests.results[i].number
    if (number == 0 || n < number) && (newest < 0 || n > tests.results[newest].number) then newest = i
  }
  newest
}

-- Whether a newer result is of the same program at the same version.
fn again i int -> bool = {
  let r = ref tests.results[i]
  for k in 0..tests.results.len {
    let o = ref tests.results[k]
    if o.number > r.number && o.branch == r.branch && std.ap.equal o.filesystem r.filesystem && std.ap.equal o.revision r.revision && std.ap.equal o.program r.program then return true
  }
  false
}

fn origin p int, branch int, revision std.fs.Digest -> buffer 128 byte = {
  var text = buffer 128 byte
  data.add128 (ref text) projects.all[p].name
  let v = views.find { filesystem = projects.all[p].filesystem, branch = branch }
  if v >= 0 then {
    data.add128 (ref text) ", "
    data.add128 (ref text) views.all[v].name
  }
  data.add128 (ref text) ", version "
  data.add128 (ref text) (look.short (std.base58.encode revision))
  text
}

-- All that a person agrees to with the second press.
fn prepared = {
  use std.ui
  let o = ref sending.offer
  let made = ref o.report
  ui.box { w = ui.FILL, pad = 8, gap = 8 } {
    ui.title o.program look.colors.text
    let p = projects.find o.filesystem
    if p >= 0 then ui.para (origin p o.branch o.revision) look.colors.quiet
    match o.stage {
      sending.Ready => {
        ui.para "It was built on this computer. Nothing was sent yet." look.colors.quiet
        ui.box { w = ui.FILL } {
          files.property "Account" sign_in.name
          files.property "Sends" (look.num2 ((made.bytes + 1023) / 1024) " KB: the built program and its name")
          files.property "Keeps here" "The source and the rest of the project"
          files.property "Worker" "Small, 1 CPU and 256 MB"
          files.property "At most" "10 minutes"
          files.property "Uses up to" "600 CPU-seconds, 150 GB-seconds"
        }
        ui.para "Playbit records what it used. Nothing is charged." look.colors.quiet
        if !workers.connected then ui.para (absent ()) look.colors.quiet else if workers.listed && person 74 "Send and Run" then {
          let _ = sending.send ()
        }
      }
      sending.Unfit => {
        ui.para "This test cannot run on a worker. Nothing was sent." look.colors.text
        ui.para (sending.why ()) look.colors.quiet
      }
      _ => ui.para "Building the test on this computer..." look.colors.quiet
    }
    if files.button 75 (if o.stage == sending.Unfit then "Back" else "Cancel") ui.icons.Cross false then sending.withdraw ()
  }
}

-- Why there is no conversation with the service.
fn absent -> str = match workers.line.door {
  std.service.Opened | std.service.Offline | std.service.Changed => "Connecting to Playbit..."
  std.service.Unsupported => "This access point does not offer Playbit's machines."
  std.service.Unavailable => "Playbit's machines are not available now."
  std.service.Denied => "This account cannot use Playbit's machines yet."
  std.service.Busy => "Playbit is busy. Home tries again by itself."
}

-- The project that a result goes to.
global chosen arr 16 byte

fn target -> int = {
  let i = projects.find chosen
  if i >= 0 then i else projects.count - 1
}

-- The newest job of this account, or -1.
fn latest -> int = {
  var newest = -1
  for i in 0..workers.jobs.len {
    if workers.same workers.jobs[i].account workers.who && (newest < 0 || workers.jobs[i].before > workers.jobs[newest].before) then newest = i
  }
  newest
}

fn job j ref workers.Job = {
  use std.ui
  let over = workers.finished j
  ui.box { w = ui.FILL, pad = 8, gap = 8 } {
    ui.title (headline j) look.colors.text
    if j.number != 0 then ui.label j.name look.colors.quiet 11 false
    if !over && workers.away then ui.para "Home looks again when it is connected. The worker goes on without it." look.colors.quiet
    let more = explained j
    if more.len > 0 then ui.para more look.colors.quiet
    if j.ran == workers.Finished then {
      if j.result.cut then ui.label "The end of what it wrote" look.colors.quiet 11 false
      if j.result.output.len > 0 then ui.box { w = ui.FILL, pad = 8, color = look.colors.well, radius = 4 } {
        ui.para (clean (ref j.result.output)) look.colors.text
      } else ui.para (silence j) look.colors.quiet
    }
    if j.worker.ready > 0 && j.worker.state == hosting.Ended then files.property "Used" (usage j.worker.cpums j.worker.byteseconds)
    if over && j.have == workers.Over then {
      ui.box { row = true, w = ui.FILL, gap = 8, across = ui.Center } {
        ui.para (saved j) look.colors.quiet
        if problem != 0 && j.saving == workers.Unsaved && !std.ap.equal j.project (arr 16 byte) && files.button 72 "Save Again" ui.icons.File false then {
          problem = 0
          ui.again ()
        }
      }
    }
  }
}

-- A test passed when it exited with 0 and wrote what its source says. An
-- exit with 0 alone does not say so.
fn headline j ref workers.Job -> str = {
  use std.compute
  if !workers.finished j then {
    if j.have == workers.Granted || j.have == workers.Wanted then return "Asking for a worker..."
    if j.release || j.have == workers.Over || !workers.live (ref j.worker) then return "Releasing the worker..."
    if j.worker.state == hosting.Booting then return "The worker is starting..."
    if j.ran == workers.Sent then return "The test is running..."
    return if j.ran == workers.Unsent then "The worker is ready" else "Releasing the worker..."
  }
  if j.have == workers.Refused then return "No worker"
  match j.ran {
    workers.Finished => match j.result.end {
      compute.Exited => if j.result.code != 0 then "Failed" else match j.result.said {
        compute.Same => "Passed"
        compute.Other => "Printed something else"
        compute.Unchecked => "Ended with code 0"
      }
      compute.Faulted => "Failed with a fault"
      compute.Stopped => "Stopped before it ended"
    }
    workers.Lost => "Outcome unknown"
    _ => "The test did not run"
  }
}

fn explained j ref workers.Job -> buffer 128 byte = {
  use std.compute
  var text = buffer 128 byte
  if !workers.finished j then return text
  data.add128 (ref text) (if j.have == workers.Refused then match j.why {
    compute.Quota => "This account has all the workers it may have at once or in a day. Nothing was started."
    compute.Capacity => "Every machine is in use. Nothing was started."
    compute.Denied => "Playbit does not offer this account such a worker. Nothing was started."
    compute.Expired => "Nobody answered in time. Nothing was started."
    _ => "Playbit could not provide a worker. Nothing was started."
  } else if j.ran == workers.Lost then "The test may have run. Nobody can say how it ended, so it is neither passed nor failed." else if j.ran == workers.Never || j.ran == workers.Unsent then "The worker was released before the test started." else "")
  if j.ran == workers.Finished && j.result.end == compute.Exited then {
    if j.result.code != 0 then data.add128 (ref text) (look.num "Exit code " j.result.code) else match j.result.said {
      compute.Same => { }
      compute.Other => data.add128 (ref text) "It ended with code 0, but its source says that it prints something else."
      compute.Unchecked => data.add128 (ref text) "It was not compared with its source."
    }
  }
  text
}

fn silence j ref workers.Job -> str = if j.result.lost then "What it wrote is lost." else "It wrote nothing."

-- Output is whatever the test wrote. A field shows lines and no controls.
fn clean text ref buffer std.compute.OUTPUT byte -> buffer std.compute.OUTPUT byte = {
  var out = buffer std.compute.OUTPUT byte
  for b in text { push out (if b < 32 && b != 10 then 32 else b) }
  while out.len > 0 && out[out.len - 1] == 10 { out = shorter out }
  out
}

fn shorter text buffer std.compute.OUTPUT byte -> buffer std.compute.OUTPUT byte = {
  var out = buffer std.compute.OUTPUT byte
  for b in text[0..text.len - 1] { push out b }
  out
}

-- Reserved, not measured: what the worker had from readiness to its end.
fn usage cpums int, byteseconds int -> buffer 64 byte = {
  var text = tenths (cpums / 100)
  data.add (ref text) " CPU-seconds, "
  data.add (ref text) (tenths (byteseconds / 107374182))
  data.add (ref text) " GB-seconds"
  text
}

fn tenths n int -> buffer 64 byte = {
  var text = look.num "" (n / 10)
  data.add (ref text) (look.num "." (n % 10))
  text
}

-- ---- The inventory ----

fn inventory = {
  use std.ui
  ui.box { w = ui.FILL, pad = 8, gap = 8 } {
    ui.title "Workers" look.colors.text
    if !workers.known then ui.para "Not known yet." look.colors.quiet else if workers.rows.len == 0 then ui.para "This account has none." look.colors.quiet else {
      for i in 0..look.min workers.rows.len SHOWN { worker i }
      if workers.rows.len > SHOWN then ui.label (look.num2 (workers.rows.len - SHOWN) " older ones") look.colors.quiet 11 false
    }
    if workers.stale then ui.para "That worker had already changed. Nothing was stopped." look.colors.text
  }
}

const SHOWN int = 8

-- A row is an allocation. A guest that starts again keeps its row, and the
-- press names the boot that the row showed.
fn worker i int = {
  use std.ui
  let w = ref workers.rows[i]
  let id = w.id
  let boot = w.boot
  ui.key (800 + i)
  ui.box { w = ui.FILL, h = 36, row = true, gap = 8, across = ui.Center } {
    look.icon ui.icons.Window look.colors.text
    ui.box { w = ui.FILL, gap = 2 } {
      files.caption (name w) look.colors.text
      ui.label (if workers.find w.request >= 0 then "Started here" else "Started by another Garden") look.colors.quiet 11 false
    }
    let ending = workers.doomed.some && workers.same workers.doomed.worker id
    ui.label (if ending then look.words "Stopping" else state w) look.colors.quiet 11 false
    if workers.live w && !workers.away && !workers.doomed.some && files.button 1 "Stop" ui.icons.Cross false then workers.stop id boot
  }
}

fn name w ref hosting.Allocation -> buffer 64 byte = {
  var text = look.words "Worker "
  let id = std.base58.encode w.id
  data.add (ref text) id[0..6]
  text
}

fn state w ref hosting.Allocation -> buffer 64 byte = match w.state {
  hosting.Booting => look.words "Starting"
  hosting.Ready => look.num2 (look.max 1 ((w.deadline - workers.now () + 59999) / 60000)) " min left"
  hosting.Stopping => look.words "Stopping"
  _ => look.words (match w.reason {
    hosting.EXPIRED => "Time was up"
    hosting.FAILED => "Did not start"
    hosting.LOST => "Lost"
    _ => "Stopped"
  })
}

-- ---- On the page of instances ----

fn summary -> buffer 64 byte = {
  if !workers.known then return look.words ""
  var n = 0
  for i in 0..workers.rows.len { if workers.live (ref workers.rows[i]) then n = n + 1 }
  look.num "" n
}

-- Look at the service only while a window shows what it says.
fn tend = {
  var shown = false
  for i in 0..files.windows.len {
    let place = files.windows[i].place.id
    if files.windows[i].window != 0 && frame.index files.windows[i].window >= 0 && (place == files.HOSTED || place == files.INSTANCES) then shown = true
  }
  if shown != workers.shown then {
    workers.shown = shown
    workers.poke ()
  }
  save ()
}

-- ---- The result in the project ----

-- The job whose result a project is saving, and what came of the last try.
global saving bool

global written hosting.Id
global place int
global problem int

fn saved j ref workers.Job -> buffer 128 byte = {
  var text = buffer 128 byte
  if j.number != 0 then data.add128 (ref text) "Kept with the tests of its branch." else if j.saving == workers.Saved then {
    data.add128 (ref text) "Saved as "
    data.add128 (ref text) (filename j)
  } else data.add128 (ref text) (if std.ap.equal j.project (arr 16 byte) then "Kept in Home. Make a project to save the next result in." else if problem == 0 then "Saving in the project..." else "Kept in Home. The project could not take it.")
  text
}

fn filename j ref workers.Job -> buffer 64 byte = {
  var text = look.words "test-result-"
  let id = std.base58.encode j.request
  data.add (ref text) id[0..8]
  data.add (ref text) ".txt"
  text
}

-- Once the worker is over and its use is final. The name is the request's,
-- so a second try after a lost answer finds the first one's file.
fn save = {
  if saving || problem != 0 then return
  for k in 0..workers.jobs.len {
    let j = ref workers.jobs[k]
    if j.saving == workers.Saved || !workers.finished j || j.have != workers.Over || std.ap.equal j.project (arr 16 byte) then continue
    let i = projects.find j.project
    if i < 0 then continue
    let text = report j
    let path = filename j
    var body = buffer 4096 byte
    for b in path { push body b }
    for b in text { push body b }
    let q = std.gateway.ThreadFiles { op = u32 std.gateway.FilesSave, size = text.len, digest = sha256 text, path = u32 path.len }
    if projects.order i { kind = projects.Files, branch = std.fs.MAIN, ask = q, text = body } 0 0 then {
      saving = true
      written = j.request
      place = i
    }
    return
  }
}

-- A project answers one order for files at a time, so the next answer
-- from that project is this one's.
fn take e ref projects.Event = {
  if !saving || e.project != place || e.kind != projects.Files && e.kind != projects.Ended then return
  saving = false
  std.ui.again ()
  let k = workers.find written
  if k < 0 then return
  if e.kind == projects.Files && (e.made >= 0 || e.made == std.gateway.FILES_EXISTS) then workers.kept k else problem = if e.kind == projects.Ended then std.gateway.FILES_OFFLINE else e.made
}

-- A project can be shared, so this names no account.
fn report j ref workers.Job -> buffer 3072 byte = {
  var out = buffer 3072 byte
  item (ref out) "Test" workers.TEST
  item (ref out) "Source" (std.base58.encode j.root)
  item (ref out) "Program" (std.base58.encode j.hash)
  item (ref out) "Result" (headline j)
  let more = explained j
  if more.len > 0 then item (ref out) "" more
  item (ref out) "Ran on" "Playbit, small worker, 1 CPU and 256 MB"
  item (ref out) "Worker" (std.base58.encode j.worker.id)
  item (ref out) "Boot" (std.base58.encode j.worker.boot)
  item (ref out) "Used" (usage j.worker.cpums j.worker.byteseconds)
  if j.ran == workers.Finished && j.result.output.len == 0 then item (ref out) "Output" (silence j) else if j.ran == workers.Finished then {
    add (ref out) (if j.result.cut then "\nThe end of its output:\n" else "\nOutput:\n")
    add (ref out) (clean (ref j.result.output))
    add (ref out) "\n"
  }
  out
}

fn item out ref buffer 3072 byte, key str, value str = {
  add out key
  for _ in key.len..8 { push out 32 }
  add out value
  push out 10
}

fn add out ref buffer 3072 byte, text str = { for b in text { push out b } }
