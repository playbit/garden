-- run: garden:1/branch/9223372036854775807/100/E1q2BhfCHU9MojrfvT7uZu
-- run: garden:1/branch/12/100/E1q2BhfCHU9MojrfvT7uZu
-- run: garden:1/revision/ELEP5yHwhGUtCdYZ9o3WocA3pUHMJciK6JCtckqu6ijS/100/E1q2BhfCHU9MojrfvT7uZu
-- run: home_links: ok

-- One spelling for each link, and no way for a link to pick another
-- branch, another project or a view that this Home no longer holds.
fn refused text str = { if let _ = sys.home.links.parse text then panic text }

fn around start str, end str = {
  var text = buffer 256 byte
  for b in start { push text b }
  for b in end { push text b }
  refused text
}

-- The same file in two views is two selections and two owners.
-- A link can lead to a file whose folder has not been read yet.
-- Retire Draft, then let another branch take its name. The old link
-- stays closed. The same ID coming back opens the same view again.
-- Two moves can leave an old listing that holds its own folder. The rows
-- must still lead up to the project, or finding a file never ends. A path
-- is known when every folder on the way is.
fn folder v int, parent int, id int = {
  use sys.home
  home.views.reading = parent
  var staged = buffer home.files.Entry
  var row = home.files.Entry { view = v, id = id, folder = true }
  for b in if id == 200 then "in" else "out" { push row.name b }
  push staged row
  home.views.listed true (ref staged)
}

fn moved v int = {
  use sys.home.views sys.home sys.home.data
  let whole = views.top v
  folder v whole 200
  let outer = views.place views.Target { v, 200 }
  folder v outer 201
  let inner = views.place views.Target { v, 201 }
  folder v inner 200
  assert (views.node outer).parent == inner && (views.node inner).parent == whole
  assert (views.node inner).listing == views.Unlisted && (views.node whole).state == data.Unasked
  assert data.same (views.path views.Target { v, 200 }) ""
  folder v whole 201
  assert (views.node inner).listing == views.Listed && (views.node inner).parent == whole && views.child inner == outer
  assert data.same (views.path views.Target { v, 200 }) "out/in" && data.same (views.path views.Target { v, 201 }) "out"
}

-- A long folder has its files in the order it gives them, without the one
-- that left it and with the two that came. A Garden that joined the project
-- numbers the files it makes from far up.
fn changed v int = {
  use sys.home.views sys.home sys.home.files
  let whole = views.top v
  var staged = buffer files.Entry
  for id in 1000..6000 { push staged files.Entry { view = v, id = id } }
  views.reading = whole
  views.listed true (ref staged)
  staged = buffer files.Entry
  for id in 1001..6001 { push staged files.Entry { view = v, id = id } }
  let far = int (u64 1 << 40) + 1001
  push staged files.Entry { view = v, id = far }
  views.reading = whole
  views.listed true (ref staged)
  var row = views.child whole
  for id in 1001..6001 {
    while !views.inside row { row = views.after row }
    assert (views.node row).entry.id == id && views.place views.Target { v, id } == row
    row = views.after row
  }
  while !views.inside row { row = views.after row }
  assert (views.node row).entry.id == far && views.place views.Target { v, far } == row
  assert (views.node (views.place views.Target { v, 1000 })).listing == views.Gone
}

-- A listing with more new files than the table has room for leaves the
-- last complete one as it was.
fn crowded v int = {
  use sys.home.views sys.home sys.home.files
  let whole = views.top v
  views.reading = whole
  var staged = buffer files.Entry
  push staged files.Entry { view = v, id = 300 }
  push staged files.Entry { view = v, id = 301 }
  views.listed true (ref staged)
  let first = views.place views.Target { v, 300 }
  let second = views.place views.Target { v, 301 }
  assert first != 0 && second != 0 && (views.node whole).state == home.data.Filled
  while views.nodes.len < views.NODES - 1 {
    push views.nodes views.Node { view = v, kind = views.File, listing = views.Gone }
  }
  views.reading = whole
  staged = buffer files.Entry
  for id in 298..302 { push staged files.Entry { view = v, id = id } }
  views.listed true (ref staged)
  assert (views.node whole).state == home.data.Refused
  assert (views.node first).listing == views.Listed && (views.node second).listing == views.Listed
  assert views.place views.Target { v, 298 } == 0
}

-- Cut anywhere, it is no link or names a project Home does not have.
fn main = {
  use sys.home.views sys.home sys.home.links sys.home.files sys.home.data std.fs std.ap
  data.live = false
  data.begin ()
  data.branch "main" ""
  data.branch "stable" ""
  let project = try decode arr 16 byte "identity-project"
  let revision = sha256 "R100"
  let grants, _ = channel fs.Attach 1
  let main = views.admit { filesystem = project, branch = fs.MAIN } "Weather" "Main" fs.Root { clone grants }
  let draft = views.admit { filesystem = project, branch = 12 } "Weather" "Draft" fs.Root { clone grants }
  let pin = views.admit { filesystem = project, revision = revision } "Weather" "R100" fs.Root { clone grants }
  assert main == 1 && draft == 2 && pin == 3 && views.exact pin && !views.exact draft
  for v in 1..4 {
    let text = links.text views.all[v].selector 100
    print text "\n"
    if let link = links.parse text then {
      assert link.file == 100 && views.find link.selector == v
      assert ap.equal (links.text link.selector link.file) text
    } else panic "a link Home wrote was refused"
  }
  assert !views.equal views.Target { main, 100 } views.Target { draft, 100 }
  files.sheets[0] = files.Sheet { view = main, original = 100, scene = 1 }
  assert files.attached views.Target { main, 100 } == 0
  assert files.attached views.Target { draft, 100 } == -1
  assert files.attached (files.personal 100) == -1
  let unread = views.visit views.Target { draft, 100 } "Deep link"
  assert views.place views.Target { draft, 100 } == unread && views.place views.Target { main, 100 } == 0
  assert (views.node unread).listing == views.Unlisted && (views.node unread).parent == views.top draft
  assert ap.equal (views.caption views.Target { draft, 100 }) "Deep link   ·   Draft"
  var long = buffer 255 byte
  for _ in 0..80 { for b in "é" { push long b } }
  let _ = views.visit views.Target { draft, 101 } long
  let title = views.caption views.Target { draft, 101 }
  assert title.len == 63 && ap.equal title[58..63] "Draft"
  moved main
  var blank = buffer 4096 byte
  for _ in 0..4096 { push blank 10 }
  assert views.lines blank == views.LINES && views.lines "one\ntwo" == 7 && views.lines "" == 0
  let pane = files.bywindow home.frame.FILES
  let first = links.text views.all[draft].selector 100
  let _ = std.ui.set (ref pane.field) pane.input first
  assert links.open pane == fs.Ok && files.choice.view == draft && files.choice.id == 100
  assert data.discuss project 12 "Weather" "Draft" "make the sky grey"
  let t = data.talk project 12
  assert t >= 0 && views.open t
  let _ = views.admit { filesystem = project, branch = 12 } "Climate" "Draft" fs.Root { clone grants }
  views.recall ()
  assert data.same data.threads[t].project "Climate"
  views.withdraw draft
  assert !views.open t
  assert links.open pane == fs.Missing
  let other = views.admit { filesystem = project, branch = 13 } "Weather" "Draft" fs.Root { clone grants }
  assert other == 4 && links.open pane == fs.Missing
  assert views.admit { filesystem = project, branch = 12 } "Weather" "Sensor fix" fs.Root { clone grants } == draft
  assert links.open pane == fs.Ok && files.choice.view == draft
  let whole = links.text views.all[main].selector 100
  for n in 0..whole.len {
    if let link = links.parse whole[0..n] then assert views.find link.selector < 0
  }
  let end = whole["garden:1/branch/7/100".len..whole.len]
  refused "garden:1/branch/7/100/"
  refused "garden:1/branch/7/100//"
  around "garden:2/branch/7/100" end
  around "garden:1/branch/07/100" end
  around "garden:1/branch/0/100" end
  around "garden:1/branch/-7/100" end
  around "garden:1/branch/7/0" end
  around "garden:1/branch/7/0100" end
  around "garden:1/branch/7/1 0" end
  around "garden:1/branch/9223372036854775808/1" end
  around "garden:1/branches/7/100" end
  around "garden:1/revision/7/100" end
  around "garden:1/revision/11111111111111111111111111111111/100" end
  around whole "/"
  around whole "1"
  changed main
  crowded main
  print "home_links: ok\n"
}
