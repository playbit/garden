-- run: home_projects: ok

-- What Home makes of a project's list of branches.
const OLD int = 50

const FIRST int = 100

-- A conversation can bring a branch back before the project answers. Then
-- comes a list that does not fit, with Main last by name. A branch closed
-- here is known to be closed also then. A whole list says what is closed,
-- also what was never open here.
fn main = {
  use sys.home.projects sys.home.views std.fs
  let tx, _ = channel fs.Attach 1
  var p = projects.Project { root = Some fs.Root { tx } }
  sys.home.data.add (ref p.name) "Cove"
  p.filesystem = id ()
  p.window = sys.home.frame.FILES
  projects.all[0] = p
  projects.count = 1
  let old = views.show (selector OLD) "Cove" "Old" views.PERSONAL
  assert views.find (selector fs.MAIN) == old - 1
  assert std.ap.equal (views.state old) "This project has not answered yet."
  many ()
  done projects.List 0
  let main = views.find (selector fs.MAIN)
  assert views.granted main && projects.all[0].partial
  assert views.find (selector (FIRST + 69)) < 0
  assert !views.all[old].closed
  many ()
  done projects.Close (FIRST + 5)
  assert closed (FIRST + 5) && !closed (FIRST + 6)
  one fs.MAIN "Main"
  one (FIRST + 6) "Branch"
  done projects.List 0
  assert !projects.all[0].partial
  assert views.granted main && !closed (FIRST + 6)
  assert closed (FIRST + 7) && closed OLD
  print "home_projects: ok\n"
}

fn id -> arr 16 byte = {
  var fs = arr 16 byte
  fs[0] = 7
  fs
}

fn selector branch int -> sys.home.views.Selector = sys.home.views.Selector { filesystem = id (), branch = branch }
fn closed branch int -> bool = sys.home.views.all[sys.home.views.find (selector branch)].closed

fn one branch int, name str = {
  var e = sys.home.projects.Event { branch = branch, filesystem = id () }
  for b in name { push e.name b }
  sys.home.projects.take (Some e)
}

fn many = {
  for i in 0..70 { one (FIRST + i) "Branch" }
  one std.fs.MAIN "Main"
}

fn done kind sys.home.projects.OrderKind, made int = sys.home.projects.take (Some sys.home.projects.Event { kind = kind, filesystem = id (), listed = true, made = made })
