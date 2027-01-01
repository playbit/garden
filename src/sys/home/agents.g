-- Branches whose files agents may open and save. A person allows one branch
-- at a time on its page. An agent names only a conversation. Home finds the
-- branch it belongs to and looks here again at every request, so stopping
-- works at once.

type Grant = rec filesystem arr 16 byte, branch int

const LIMIT int = 64

persist granted buffer LIMIT Grant

fn find filesystem arr 16 byte, branch int -> int = {
  for i in 0..granted.len {
    if granted[i].branch == branch && std.ap.equal granted[i].filesystem filesystem then return i
  }
  -1
}

fn allowed v int -> bool = v != views.PERSONAL && find views.all[v].selector.filesystem views.all[v].selector.branch >= 0

-- Main is what everybody starts from, so an agent works on a branch of it.
-- A review's result has no conversation.
fn offered v int -> bool = v != views.PERSONAL && views.all[v].source == views.PERSONAL && views.granted v && !views.exact v && !views.all[v].closed && views.all[v].selector.branch != std.fs.MAIN

fn allow v int = {
  if !offered v || allowed v || granted.len == LIMIT then return
  let s = views.all[v].selector
  push granted Grant { s.filesystem, s.branch }
  commit granted
}

fn stop v int = {
  let s = views.all[v].selector
  keep Grant { s.filesystem, s.branch } false
}

-- Take out one branch, or with closed every branch of its project that Home
-- no longer finds there. A closed branch never opens again.
fn keep out Grant, closed bool = {
  var left = buffer LIMIT Grant
  for g in granted {
    let v = views.find { filesystem = g.filesystem, branch = g.branch }
    let goes = std.ap.equal g.filesystem out.filesystem && (if closed then v < 0 || views.all[v].closed else g.branch == out.branch)
    if !goes then push left g
  }
  if left.len == granted.len then return
  granted = left
  commit granted
  tests.prune ()
}

-- Zero, or why an agent may not have the files of thread t's branch.
fn gate t int -> int = {
  use std.gateway
  if t >= data.threads.len || data.threads[t].state != data.Project then return gateway.FILES_INVALID
  let th = ref data.threads[t]
  let v = views.find { filesystem = th.filesystem, branch = th.branch }
  if v >= 0 && views.all[v].closed then return gateway.FILES_CLOSED
  if find th.filesystem th.branch < 0 then return gateway.FILES_DENIED
  if v < 0 || !views.granted v then return gateway.FILES_OFFLINE
  if offered v then 0 else gateway.FILES_DENIED
}

-- ---- A request ----

-- The one request that a project works on. The gateway sends Home no other
-- before its answer, unless whoever asked gave up.
type Pending = rec thread int, project int, save bool

global pending opt Pending

fn sound q std.gateway.ThreadFiles, text str -> bool = {
  use std.gateway
  if q.reserved != 0 || int q.path > text.len || q.path > u32 gateway.THREAD_PATH_MAX then return false
  if !answers.oneline text[0..int q.path] then return false
  let piece = text.len - int q.path
  if q.op == u32 gateway.FilesSave then return piece <= gateway.THREAD_PIECE_MAX && q.offset >= 0 && q.size >= 0 && q.offset <= q.size - piece && (piece > 0 || q.size == 0)
  if q.op == u32 gateway.FilesPack then return piece > 0 && piece <= gateway.THREAD_PIECE_MAX && q.offset >= 0 && q.offset <= q.size - piece
  q.op >= u32 gateway.FilesList && q.op <= u32 gateway.FilesStandard && piece == 0 && q.offset == 0 && q.size == 0
}

fn serve g ref std.gateway.Gateway, q std.gateway.ThreadFiles, text str = {
  use std.gateway
  let t = int q.thread
  var why = if sound q text then 0 else gateway.FILES_INVALID
  if why == 0 && q.op == u32 gateway.FilesStandard then return answers.done g gateway.MsgThreadFiles (tests.standard g t q.digest text)
  if why == 0 && q.op >= u32 gateway.FilesBegin then return seed g q text
  if why == 0 then why = gate t
  if why == 0 && q.op == u32 gateway.FilesSave && data.stopped t then why = gateway.FILES_STOPPED
  if why == 0 && q.size > gateway.THREAD_FILE_MAX then why = gateway.FILES_LARGE
  if why == 0 then {
    let i = projects.find data.threads[t].filesystem
    if i >= 0 && projects.order i { kind = projects.Files, branch = data.threads[t].branch, ask = q, text = text } 0 0 then {
      pending = Some Pending { thread = t, project = i, save = q.op == u32 gateway.FilesSave }
      return
    }
    why = gateway.FILES_BUSY
  }
  answers.done g gateway.MsgThreadFiles why
}

-- A whole directory becomes a new project, which no conversation has yet. The
-- path begins with the project's name. Only a project whose Main has nothing
-- takes one, so this reads and changes nothing that a person has.
fn seed g ref std.gateway.Gateway, q std.gateway.ThreadFiles, text str = {
  use std.gateway
  let path = text[0..int q.path]
  let name = path[0..projects.seed.split path]
  var why = if q.thread != 0 || q.size > std.fs.pack.LIMIT then gateway.FILES_LARGE else gateway.FILES_BUSY
  if q.op == u32 gateway.FilesBegin && !projects.named name && !projects.fresh name then why = gateway.FILES_FULL
  if why == gateway.FILES_BUSY then for i in 0..projects.count {
    if data.same projects.all[i].name name && projects.all[i].mine > 0 && projects.all[i].heard then {
      if projects.order i { kind = projects.Files, ask = q, text = text } 0 0 then {
        pending = Some Pending { thread = 0, project = i, save = true }
        return
      }
    }
  }
  answers.done g gateway.MsgThreadFiles why
}

-- Another request came first, so nobody waits for this one. It gets its
-- answer all the same, since the gateway counts them.
fn abandon g ref std.gateway.Gateway = { if let _ = pending then finish g std.gateway.FILES_BUSY }

fn finish g ref std.gateway.Gateway, result int = {
  pending = None
  answers.done g std.gateway.MsgThreadFiles result
}

-- What the project's cell says about files. A person may stop agents during
-- a read. Nothing more goes out then. A save that was already under way is
-- answered as it ended.
fn take g ref std.gateway.Gateway, e ref projects.Event = {
  let p = if let p = pending then p else return
  if p.project != e.project then return
  if e.kind == projects.Ended then return finish g std.gateway.FILES_OFFLINE
  if e.kind != projects.Files && e.kind != projects.Piece then return
  let why = if p.save then 0 else gate p.thread
  if why != 0 then finish g why else if e.kind == projects.Files then finish g e.made else {
    let _ = std.gateway.threadfile g e.token e.size e.folder e.text
  }
}

-- ---- On the branch's page ----

-- An agent may have the mouse and the keys too, but not this answer.
fn view v int = {
  use std.ui
  if !offered v then return
  let held = allowed v
  ui.box { w = ui.FILL, padx = 20, pady = 8, gap = 8 } {
    ui.para (if held then "An agent that answers in the conversation can open and save this branch's files. It sends what it reads to its maker's servers." else "Agents cannot open or save files here. If you let them, an agent that answers in the conversation gets this branch's files, and sends what it reads to its maker's servers.") look.colors.quiet
    if held then {
      if look.button 57 "Stop Agents" false then {
        stop v
        ui.again ()
      }
    } else offer v
  }
}

fn offer v int = {
  if granted.len == LIMIT then return std.ui.para "Agents may already edit 64 branches, which is as many as Home keeps. Stop them on another one first." look.colors.quiet
  if tests.person 58 "Let Agents Edit" then {
    allow v
    std.ui.again ()
  }
}

-- Over the composer of the branch's conversation: who gets what is written
-- there, what an agent may do, and the same buttons as on the branch's page.
-- The agent chose its name itself, so it has a line of its own.
fn permits v int = {
  use std.ui
  if !offered v then return
  let held = allowed v
  let t = views.thread v
  var text = buffer 512 byte
  if held then {
    data.addtext (ref text) "Agents can open and save the files of "
    data.addtext (ref text) views.all[v].name
    data.addtext (ref text) (tests.left v)
  } else {
    if t >= 0 && data.waiting t > 0 then data.addtext (ref text) "No agent has answered this. "
    data.addtext (ref text) "Agents cannot open this branch. If you let them edit, they get this conversation and the files of "
    data.addtext (ref text) views.all[v].name
    data.addtext (ref text) ", and send what they read to their makers."
  }
  ui.para text look.colors.quiet
  if data.agent.len > 0 && !data.same data.agent llm.AGENT then {
    var name = buffer 64 byte
    data.add (ref name) "Connected: "
    data.add (ref name) data.agent
    ui.para name look.colors.quiet
  }
  ui.box { row = true, w = ui.FILL, gap = 8 } {
    if held then {
      if look.button 57 "Stop Agents" false then {
        stop v
        ui.again ()
      }
      tests.buttons v
    } else offer v
  }
}

-- Under the composer: who gets what is written there.
fn reader v int -> str = if allowed v then "Agents can read and answer this" else "Kept on this computer"
