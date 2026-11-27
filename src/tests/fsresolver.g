-- The source log contains complete authored groups. Each replica below
-- receives independent copies, including the first receipt of a dependent
-- group before its prerequisites. Nothing projected is appended to this log.
global log buffer sys.fs.resolver.Group

global facts buffer sys.fs.resolver.Fact
global rows buffer sys.fs.resolver.Row
global heads buffer sys.fs.resolver.Head
global work sys.fs.resolver.Work

fn reset = {
  log = buffer sys.fs.resolver.Group
  facts = buffer sys.fs.resolver.Fact
  rows = buffer sys.fs.resolver.Row
  heads = buffer sys.fs.resolver.Head
}

fn file id int -> sys.fs.resolver.File = sys.fs.resolver.File { 1, id }
fn all -> u64 = (u64 1 << u64 log.len) - 1
fn selected mask u64, i int -> bool = mask & u64 1 << u64 i != 0

fn edit mask u64, replica u64, label str -> sys.fs.resolver.Edit = {
  var ctx = buffer sys.fs.resolver.Stamp
  var seq = u64 1
  var clock = u64 1
  for i in 0..log.len {
    if !selected mask i then continue
    let d = log[i].edit.stamp
    if d.replica == replica && d.seq >= seq then seq = d.seq + 1
    if d.clock >= clock then clock = d.clock + 1
    push ctx d
    var j = ctx.len - 1
    while j > 0 && sys.fs.resolver.later ctx[j - 1] d {
      ctx[j] = ctx[j - 1]
      j = j - 1
    }
    ctx[j] = d
  }
  sys.fs.resolver.Edit { sys.fs.resolver.Stamp { clock, replica, seq }, 1, replica, label, ctx }
}

fn birth e sys.fs.resolver.Edit, id int, parent int, name str, body str -> sys.fs.resolver.Fact = sys.fs.resolver.Fact { op = sys.fs.resolver.Birth, id = id, fields = sys.fs.resolver.Fields { body = sys.fs.resolver.Value { e.stamp, body } }, parent = parent, name = name, rank = 1, origin = e.stamp }

fn submit e sys.fs.resolver.Edit, f sys.fs.resolver.Fact = {
  var group = buffer sys.fs.resolver.Fact
  push group f
  assert sys.fs.resolver.receive log facts e group
}

fn deliver i int, groups ref buffer sys.fs.resolver.Group, effects ref buffer sys.fs.resolver.Fact = {
  let g = log[i]
  var changes = buffer sys.fs.resolver.Fact
  for k in g.start..g.start + g.count { push changes facts[k] }
  assert sys.fs.resolver.receive groups effects g.edit changes
}

fn checkout mask u64 = {
  var groups = buffer sys.fs.resolver.Group
  var changes = buffer sys.fs.resolver.Fact
  for i in 0..log.len { if selected mask i then deliver i groups changes }
  assert sys.fs.resolver.project 1 groups changes rows heads work
}

fn get id int -> sys.fs.resolver.Row = {
  let j = sys.fs.resolver.rowof rows (file id)
  assert j >= 0
  rows[j]
}

fn absent id int = { assert sys.fs.resolver.rowof rows (file id) < 0 }

fn expect id int, parent int, name str, blob str = {
  let r = get id
  assert r.parent == parent && sys.fs.resolver.equal r.name name && sys.fs.resolver.equal r.fields.body.bytes blob
}

fn writebody e sys.fs.resolver.Edit, id int, blob str -> sys.fs.resolver.Fact = {
  var state = (get id).fields
  state.body = sys.fs.resolver.Value { e.stamp, blob }
  sys.fs.resolver.Fact { op = sys.fs.resolver.Change, id = id, fields = state }
}

fn setkind e sys.fs.resolver.Edit, id int, kind str -> opt sys.fs.resolver.Fact = {
  let r = get id
  sys.fs.resolver.edit.metadata r e.stamp kind r.fields.alias.target
}

fn setalias e sys.fs.resolver.Edit, id int, fs int, target int -> opt sys.fs.resolver.Fact = {
  let r = get id
  sys.fs.resolver.edit.metadata r e.stamp r.fields.kind.bytes sys.fs.resolver.File { fs, target }
}

fn move e sys.fs.resolver.Edit, id int, parent int, name str = {
  var changes = sys.fs.resolver.edit.move rows (file id) (file parent) name e.stamp
  assert sys.fs.resolver.receive log facts e changes
}

fn remove e sys.fs.resolver.Edit, id int = {
  var changes = sys.fs.resolver.edit.deletion rows (file id)
  assert sys.fs.resolver.receive log facts e changes
}

-- Check the forward view independently of the indexes and for every
-- delivery prefix. Following aliases here is a separate, forward-only oracle.
fn invariants tree view sys.fs.resolver.Row = {
  let bindings = sys.fs.resolver.index.rebuild tree
  var scopes = arr 1 sys.fs.resolver.File
  scopes[0] = file 1
  for r in tree {
    assert sys.fs.resolver.index.below tree r.file (file 1)
    if r.parent > 0 then assert sys.fs.resolver.index.lookup tree (file r.parent) r.name == r.file.id
    var listed = sys.fs.resolver.index.listing tree r.file
    var count = 0
    for child in tree { if child.parent == r.file.id then count = count + 1 }
    assert listed.len == count && r.children == (count > 0)
    for i in 0..listed.len {
      assert sys.fs.resolver.index.lookup tree r.file listed[i].name == listed[i].file.id
      if i > 0 then assert sys.fs.resolver.names.compare listed[i - 1].name listed[i].name < 0
    }
    if r.fields.body.bytes.len == 0 then continue
    var index = bindings
    var hits = sys.fs.resolver.index.refs tree index scopes r.fields.body.bytes
    for entry in tree {
      var i = sys.fs.resolver.rowof tree entry.file
      var found = false
      for hop in 0..tree.len {
        if i < 0 then break
        if !tree[i].active then {
          found = sys.fs.resolver.equal tree[i].fields.body.bytes r.fields.body.bytes
          break
        }
        i = sys.fs.resolver.rowof tree tree[i].fields.alias.target
      }
      assert sys.fs.resolver.index.contains hits entry.file == found
    }
  }
}

fn agree tree view sys.fs.resolver.Row, revisions view sys.fs.resolver.Head = {
  assert rows.len == tree.len && heads.len == revisions.len
  for i in 0..rows.len {
    let a = rows[i]
    let b = tree[i]
    assert sys.fs.resolver.samefile a.file b.file && a.parent == b.parent && sys.fs.resolver.equal a.name b.name && sys.fs.resolver.samefields a.fields b.fields && a.children == b.children && a.active == b.active && sys.fs.resolver.equal a.requested b.requested && a.fallback == b.fallback && a.maxrank == b.maxrank && sys.fs.resolver.same a.origin b.origin
  }
  for h in heads {
    var found = false
    for other in revisions {
      if h.id == other.id && sys.fs.resolver.same h.body.stamp other.body.stamp && sys.fs.resolver.equal h.body.bytes other.body.bytes then found = true
    }
    assert found
  }
}

-- Factoradic enumeration needs no recursion. Rebuild after every first receipt,
-- then verify its duplicate adds no history. The exhaustive fixtures use at most four groups.
fn permutations -> int = {
  checkout (all ())
  var total = 1
  for n in 1..log.len + 1 { total = total * n }
  for run in 0..total {
    var groups = buffer sys.fs.resolver.Group
    var changes = buffer sys.fs.resolver.Fact
    var result = buffer sys.fs.resolver.Row
    var revisions = buffer sys.fs.resolver.Head
    var counters = sys.fs.resolver.Work { }
    var bag = buffer int
    for i in 0..log.len { push bag i }
    var code = run
    for remaining in 0..log.len {
      let n = log.len - remaining
      let j = code % n
      code = code / n
      let i = bag[j]
      bag[j] = bag[n - 1]
      deliver i groups changes
      assert sys.fs.resolver.project 1 groups changes result revisions counters
      invariants result
      let size = changes.len
      deliver i groups changes
      assert size == changes.len && groups.len == remaining + 1
    }
    agree result revisions
    assert changes.len == facts.len && groups.len == log.len
  }
  total
}

fn main = {
  deletion.cases ()
  placement.cases ()
  aliases.cases ()
  admission.cases ()
  admission.operations ()
  histories.generated ()
  histories.measure false
  histories.measure true
  print "fsresolver: passed\n"
}
