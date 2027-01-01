-- run: home_agents: ok

-- Which conversations give an agent the files of their branch.
const EVENING int = 100

const AGAIN int = 101
const MORNING int = 102

fn main = {
  use sys.home.projects sys.home.views sys.home.data sys.home.agents std.fs std.gateway
  let tx, _ = channel fs.Attach 1
  var p = projects.Project { root = Some fs.Root { tx } }
  data.add (ref p.name) "Cove"
  projects.all[0] = p
  projects.count = 1
  talk EVENING
  talk AGAIN
  talk fs.MAIN
  push data.threads data.Thread { state = data.Open }
  one fs.MAIN "Main"
  one EVENING "Evening"
  one MORNING "Morning"
  whole ()
  let evening = views.find (selector EVENING)
  let main = views.find (selector fs.MAIN)

  -- Nothing is granted until a person asks, and never Main.
  assert agents.offered evening && !agents.offered main && !agents.offered views.PERSONAL
  assert agents.gate 0 == gateway.FILES_DENIED && agents.gate 2 == gateway.FILES_DENIED
  assert agents.gate 3 == gateway.FILES_INVALID && agents.gate 4 == gateway.FILES_INVALID
  agents.allow main
  agents.allow evening
  agents.allow evening
  assert agents.granted.len == 1 && agents.gate 0 == 0 && agents.gate 2 == gateway.FILES_DENIED

  -- A new name keeps it. The branch beside it does not have it.
  one fs.MAIN "Main"
  one EVENING "Night"
  one MORNING "Evening"
  whole ()
  assert agents.gate 0 == 0 && !agents.allowed (views.find (selector MORNING))

  -- Stopping one branch leaves the other.
  agents.allow (views.find (selector MORNING))
  agents.stop evening
  assert agents.gate 0 == gateway.FILES_DENIED && agents.granted.len == 1 && agents.granted[0].branch == MORNING

  -- A branch that closed loses it, also to a later one with its name.
  agents.allow evening
  one fs.MAIN "Main"
  one MORNING "Evening"
  one AGAIN "Night"
  whole ()
  assert agents.gate 0 == gateway.FILES_CLOSED && agents.gate 1 == gateway.FILES_DENIED && agents.granted.len == 1

  -- As after a start of Home, when the project has not answered yet.
  push agents.granted agents.Grant { other (), EVENING }
  data.threads[0].filesystem = other ()
  assert agents.gate 0 == gateway.FILES_OFFLINE

  -- No more than Home keeps.
  while agents.granted.len < agents.LIMIT { push agents.granted agents.Grant { other (), 1000 + agents.granted.len } }
  agents.allow (views.find (selector AGAIN))
  assert agents.gate 1 == gateway.FILES_DENIED && agents.granted.len == agents.LIMIT
  requests ()
  answered ()
  print "home_agents: ok\n"
}

-- What a request may hold.
fn requests = {
  use sys.home.agents std.gateway
  let list = gateway.ThreadFiles { op = u32 gateway.FilesList }
  assert agents.sound list ""
  assert !agents.sound list "app.g"
  assert !agents.sound { op = 0 } "" && !agents.sound { op = u32 gateway.FilesStandard + 1 } ""
  assert !agents.sound { op = u32 gateway.FilesRead, path = 6 } "app.g"
  assert !agents.sound { op = u32 gateway.FilesRead, path = 5, offset = 1 } "app.g"
  assert !agents.sound { op = u32 gateway.FilesRead, path = 5, reserved = 1 } "app.g"
  assert !agents.sound { op = u32 gateway.FilesRead, path = 5 } "ap\n.g"
  let save = u32 gateway.FilesSave
  assert agents.sound { op = save, path = 1, size = 2 } "abc" && agents.sound { op = save, path = 1 } "a"
  assert agents.sound { op = save, path = 1, size = 9, offset = 7 } "abc"
  assert !agents.sound { op = save, path = 1, size = 1 } "abc"
  assert !agents.sound { op = save, path = 1, size = 9 } "a"
  assert !agents.sound { op = save, path = 1, size = 9, offset = -1 } "abc"
  assert !agents.sound { op = save, path = 1, size = 9, offset = 9223372036854775807 } "abc"
  assert !agents.sound { op = save, path = 1, size = -9223372036854775807 } "abc"
}

-- Every request gets one DONE, whatever happens while the project works on it.
fn answered = {
  use sys.home.projects sys.home.agents sys.home.answers std.gateway
  let tx, rx = channel std.scene.Msg 16
  let back, inbox = channel std.scene.Msg 1
  var g = gateway.Gateway { out = tx, inbox = inbox }
  var port = gateway.Gateway { out = back, inbox = rx }
  let ask, orders = channel projects.Order 3
  projects.all[0].orders = Some ask
  trim agents.granted
  let v = sys.home.views.find (selector AGAIN)
  let read = gateway.ThreadFiles { thread = 1, op = u32 gateway.FilesRead, path = 5 }
  let save = gateway.ThreadFiles { thread = 1, op = u32 gateway.FilesSave, path = 5 }
  answers.serve (ref g) (gateway.Files { read, copy "app.g" })
  assert next (ref port) == gateway.FILES_DENIED && next (ref port) == NONE && !projects.all[0].editing

  -- Stopped in the middle of a read. The rest does not go out.
  agents.allow v
  answers.serve (ref g) (gateway.Files { read, copy "app.g" })
  assert next (ref port) == NONE && projects.all[0].editing
  if let o = recv orders then assert o.branch == AGAIN && o.text.len == 5 else panic "no order"
  hear (ref g) projects.Piece 0
  assert next (ref port) == PIECE
  agents.stop v
  hear (ref g) projects.Piece 0
  assert next (ref port) == gateway.FILES_DENIED
  hear (ref g) projects.Piece 0
  hear (ref g) projects.Files 9
  assert next (ref port) == NONE && !projects.all[0].editing

  -- Stopped during a save, which the answer still says was made.
  agents.allow v
  answers.serve (ref g) (gateway.Files { save, copy "app.g" })
  agents.stop v
  hear (ref g) projects.Piece 0
  hear (ref g) projects.Files 0
  assert next (ref port) == PIECE && next (ref port) == 0 && next (ref port) == NONE

  -- Whoever asked gave up. The late answer comes first and once, and the
  -- project takes no other request until it is done with that one.
  agents.allow v
  answers.serve (ref g) (gateway.Files { read, copy "app.g" })
  answers.serve (ref g) (gateway.Files { read, copy "app.g" })
  assert next (ref port) == gateway.FILES_BUSY && next (ref port) == gateway.FILES_BUSY && next (ref port) == NONE
  hear (ref g) projects.Piece 0
  hear (ref g) projects.Files 9
  assert next (ref port) == NONE

  -- The project's cell ended.
  var ended = projects.Event { kind = projects.Ended }
  answers.serve (ref g) (gateway.Files { read, copy "app.g" })
  agents.take (ref g) (ref ended)
  agents.take (ref g) (ref ended)
  assert next (ref port) == gateway.FILES_OFFLINE && next (ref port) == NONE
}

const NONE int = 1000
const PIECE int = 1001

-- What Home says next: a DONE's result, a piece or nothing.
fn next port ref std.gateway.Gateway -> int = {
  use std.gateway
  select {
    recv port.inbox m => {
      let msg = try m
      if gateway.kind msg == u32 gateway.MsgThreadFile then return PIECE
      if let d = gateway.done msg then return d.result
      panic "neither a piece nor DONE"
    }
    default => return NONE
  }
}

fn hear g ref std.gateway.Gateway, kind sys.home.projects.OrderKind, made int = {
  var e = sys.home.projects.Event { kind = kind, made = made }
  sys.home.agents.take g (ref e)
  sys.home.projects.take (ref e)
}

fn id -> arr 16 byte = {
  var fs = arr 16 byte
  fs[0] = 7
  fs
}

fn other -> arr 16 byte = {
  var fs = arr 16 byte
  fs[0] = 8
  fs
}

fn selector branch int -> sys.home.views.Selector = sys.home.views.Selector { filesystem = id (), branch = branch }
fn talk branch int = push sys.home.data.threads sys.home.data.Thread { state = sys.home.data.Project, filesystem = id (), branch = branch }

fn one branch int, name str = {
  var e = sys.home.projects.Event { branch = branch, filesystem = id () }
  e.revision[0] = 1
  for b in name { push e.name b }
  sys.home.projects.take (ref e)
}

fn whole = {
  var e = sys.home.projects.Event { filesystem = id (), listed = true }
  sys.home.projects.take (ref e)
}
