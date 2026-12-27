-- run: home_projects: ok

-- What Home makes of a project's list of branches.
const OLD int = 50

const FIRST int = 100
const MANY int = 140

-- A conversation can bring a branch back before the project answers, and one
-- of a project that Home was not given. Neither loses its name. A look that
-- was cut short closes nothing. One that is whole does, also with more
-- branches than Home can show, and every branch it shows stays up to date.
fn main = {
  use sys.home.projects sys.home.views sys.home.data std.fs
  let tx, _ = channel fs.Attach 1
  var p = projects.Project { root = Some fs.Root { tx } }
  data.add (ref p.name) "Cove"
  p.window = sys.home.frame.FILES
  projects.all[0] = p
  projects.count = 1
  talk "Cove" (id ()) "Old"
  talk "Lake" (other ()) "Shore"
  views.recall ()
  assert data.same data.threads[0].project "Cove" && data.same data.threads[1].project "Lake"
  let old = views.find (selector OLD)
  assert data.same (views.title (views.home old)) "Cove"
  assert views.find (selector fs.MAIN) == old - 1
  assert data.same (views.state old) "This project has not answered yet."
  let lake = views.find { filesystem = other (), branch = OLD }
  assert data.same (views.state lake) "You do not have access to this version."
  one fs.MAIN "Main" 1
  done projects.List 0 false
  assert !views.all[old].closed && !projects.all[0].heard && projects.all[0].stale
  many 1
  done projects.List 0 true
  let main = views.find (selector fs.MAIN)
  assert views.granted main && projects.all[0].partial && projects.all[0].heard && views.full ()
  assert views.find (selector (FIRST + MANY - 1)) < 0 && closed OLD
  many 2
  done projects.List 0 true
  for i in 1..views.all.len {
    if views.granted i then assert views.all[i].revision[0] == 2
  }
  many 2
  done projects.Close (FIRST + 5) true
  assert closed (FIRST + 5) && !closed (FIRST + 6)
  one fs.MAIN "Main" 2
  one (FIRST + 6) "Branch" 2
  done projects.List 0 true
  assert !projects.all[0].partial && !projects.all[0].stale
  assert views.granted main && !closed (FIRST + 6) && closed (FIRST + 7)
  refused projects.Close "This project has no room for that."
  refused projects.Fork "Saves were made apart here that Home cannot join, so no branch can start from it yet."
  print "home_projects: ok\n"
}

-- The project had no room. A Fork says which branch it could not start from.
fn refused kind sys.home.projects.OrderKind, why str = {
  use sys.home.files sys.home.projects sys.home.data
  let pane = files.bywindow projects.all[0].window
  pane.editing = if kind == projects.Fork then files.NewBranch else files.CloseBranch
  pane.ticket = projects.all[0].ticket
  var e = projects.Event { kind = kind, filesystem = id (), listed = true, status = std.fs.Full, made = FIRST + 6 }
  projects.take (ref e)
  assert data.same pane.note why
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
fn closed branch int -> bool = sys.home.views.all[sys.home.views.find (selector branch)].closed

fn talk project str, filesystem arr 16 byte, name str = {
  var t = sys.home.data.Thread { state = sys.home.data.Project, filesystem = filesystem, branch = OLD }
  for b in project { push t.project b }
  for b in name { push t.origin b }
  push sys.home.data.threads t
}

fn one branch int, name str, revision byte = {
  var e = sys.home.projects.Event { branch = branch, filesystem = id () }
  e.revision[0] = revision
  for b in name { push e.name b }
  sys.home.projects.take (ref e)
}

fn many revision byte = {
  for i in 0..MANY { one (FIRST + i) "Branch" revision }
  one std.fs.MAIN "Main" revision
}

fn done kind sys.home.projects.OrderKind, made int, whole bool = {
  var e = sys.home.projects.Event { kind = kind, filesystem = id (), listed = whole, made = made }
  sys.home.projects.take (ref e)
}
