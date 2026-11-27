-- A restored ancestor has no inherited body. A real assignment in history
-- cannot be reintroduced as the selected base of a later metadata patch.
fn cases = {
  deletion.base ()
  let old = (get 2).fields.body
  let writer = edit 1 2 "Anne"
  remove (edit 1 1 "Owner") 2
  submit writer (writebody writer 3 "new")
  checkout 7
  expect 2 1 "Drafts" ""
  let later = edit 7 1 "Owner"
  var stale = try setkind later 2 "restored"
  stale.fields.body = old
  submit later stale
  checkout 15
  assert work.rejected == 1
  expect 2 1 "Drafts" ""
  assert (get 2).fields.kind.bytes.len == 0
  deletion.base ()
  let same = edit 1 2 "Anne"
  let drafts = get 2
  if let patch = setkind same 2 "directory" then submit same patch
  assert log.len == 1
  var falsechange = drafts.fields
  falsechange.kind.stamp = same.stamp
  submit same sys.fs.resolver.Fact { op = sys.fs.resolver.Change, id = 2, fields = falsechange }
  remove (edit 1 1 "Owner") 2
  checkout 7
  absent 2
  assert work.rejected == 1
  reset ()
  let unknown = edit 0 1 "A"
  var fields = sys.fs.resolver.Fields { kind = sys.fs.resolver.Value { unknown.stamp, "type" } }
  submit unknown sys.fs.resolver.Fact { op = sys.fs.resolver.Change, id = 2, fields = fields }
  let misplaced = edit 0 2 "B"
  submit misplaced (birth misplaced 3 88 "missing parent" "")
  let cycle = edit 0 3 "C"
  var pair = buffer sys.fs.resolver.Fact
  push pair (birth cycle 5 6 "x" "")
  push pair (birth cycle 6 5 "y" "")
  assert sys.fs.resolver.receive log facts cycle pair
  let good = edit 0 4 "D"
  var family = buffer sys.fs.resolver.Fact
  push family (birth good 8 9 "child" "")
  push family (birth good 9 1 "parent" "ok")
  assert sys.fs.resolver.receive log facts good family
  assert permutations () == 24
  assert work.rejected == 3 && rows.len == 3
  expect 9 1 "parent" "ok"
  expect 8 9 "child" ""
  let patch = edit 8 4 "D"
  var invalid = arr 1 byte
  invalid[0] = 255
  var changes = buffer sys.fs.resolver.Fact
  var invalidfields = (get 9).fields
  invalidfields.kind = sys.fs.resolver.Value { patch.stamp, invalid }
  push changes sys.fs.resolver.Fact { op = sys.fs.resolver.Change, id = 9, fields = invalidfields }
  assert !sys.fs.resolver.receive log facts patch changes
  var targets = buffer sys.fs.resolver.File
  push targets sys.fs.resolver.File { 1, -1 }
  push targets sys.fs.resolver.File { 0, 4 }
  push targets sys.fs.resolver.File { -1, 4 }
  push targets sys.fs.resolver.File { 2, 0 }
  for target in targets {
    var broken = (get 8).fields
    broken.alias = sys.fs.resolver.Alias { patch.stamp, target }
    changes[0] = sys.fs.resolver.Fact { op = sys.fs.resolver.Change, id = 8, fields = broken }
    assert !sys.fs.resolver.receive log facts patch changes
  }
  assert log.len == 4
  print "fsresolver: causal base, group admission and metadata passed\n"
}

-- Each operation admits only its own assignments. All bad groups are
-- complete, and adding them to the author's history cannot change the view.
fn operations = {
  deletion.base ()
  let e = edit 1 2 "Anne"
  var bad = buffer sys.fs.resolver.Fact
  var changed = writebody e 3 "replacement"
  changed.op = sys.fs.resolver.Move
  changed.parent = 1
  changed.name = "away"
  changed.origin = e.stamp
  changed.rank = 2
  push bad changed
  push bad (writebody e 3 "")
  var mixed = writebody e 3 "new"
  mixed.fields.alias = sys.fs.resolver.Alias { e.stamp, file 6 }
  push bad mixed
  var stray = writebody e 3 "new"
  stray.parent = 1
  push bad stray
  var wrongbirth = birth e 12 1 "new" "body"
  wrongbirth.rank = 8
  push bad wrongbirth
  push bad sys.fs.resolver.Fact { op = sys.fs.resolver.Delete, id = 2, name = "unused" }
  push bad sys.fs.resolver.Fact { op = sys.fs.resolver.Fallback, id = 3, origin = log[0].edit.stamp, rank = 2, parent = 2, name = "report", fields = (get 3).fields }
  for f in bad {
    var single = buffer sys.fs.resolver.Fact
    push single f
    assert !sys.fs.resolver.receive log facts e single
  }
  assert log.len == 1
  var adjusted = changed
  adjusted.fields = (get 3).fields
  adjusted.fields.body = sys.fs.resolver.Value { }
  submit e adjusted
  checkout 3
  assert work.rejected == 1
  expect 3 2 "report" "old"
  let install = edit 1 3 "Owner"
  if let patch = setalias install 2 1 6 then submit install patch
  assert log.len == 2
  var fields = (get 2).fields
  fields.alias = sys.fs.resolver.Alias { install.stamp, file 6 }
  submit install sys.fs.resolver.Fact { op = sys.fs.resolver.Change, id = 2, fields = fields }
  checkout 7
  assert work.rejected == 2 && (get 2).fields.alias.target.id == 0
  let partial = edit 1 4 "Owner"
  submit partial sys.fs.resolver.Fact { op = sys.fs.resolver.Delete, id = 2 }
  checkout 15
  assert work.rejected == 3
  expect 2 1 "Drafts" "folder"
  reset ()
  let copied = edit 0 1 "Owner"
  var group = buffer sys.fs.resolver.Fact
  var parent = birth copied 2 1 "copy" "own"
  parent.fields.alias = sys.fs.resolver.Alias { copied.stamp, file 9 }
  push group parent
  push group (birth copied 3 2 "child" "")
  assert sys.fs.resolver.receive log facts copied group
  checkout 1
  assert work.rejected == 0 && !(get 2).active && (get 2).fields.alias.target.id == 9
  let empty = edit 1 2 "Anne"
  var missing = buffer sys.fs.resolver.Fact
  push missing (writebody empty 3 "")
  assert !sys.fs.resolver.receive log facts empty missing
  remove (edit 1 1 "Owner") 3
  checkout 3
  absent 3
  assert (get 2).active
  print "fsresolver: operation fields and dormant copies passed\n"
}
