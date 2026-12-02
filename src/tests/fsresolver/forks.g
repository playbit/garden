-- Authored records stay separate even when two statements use the same
-- resolver stamp. The paired log's receive operation would refuse the second.
fn record e sys.fs.resolver.Edit, fact sys.fs.resolver.Fact, statement str, deps epochs.Keys -> epochs.Input = {
  let slot = log.len
  push log sys.fs.resolver.Group { edit = e, start = facts.len, count = 1 }
  push facts fact
  epochs.saved slot (epochs.genesis ()) statement deps
}

type Branch = rec
  inputs arr 3 epochs.Input,
  keys epochs.Keys,
  file int,
  alias int

fn branch samepublication bool, second bool -> Branch = {
  use sys.fs.resolver
  var b = Branch { }
  b.file = if samepublication && second then 3 else 2
  b.alias = if second then 5 else 4
  let slot = log.len
  let name = if second then "right" else "left"
  let body = if second then "right save" else "left save"
  let link = if second then "right link" else "left link"
  var root = edit 0 10 "Writer"
  if second && !samepublication then root.stamp.seq = 2
  b.inputs[0] = record root (birth root b.file 1 name (epochs.descriptor name)) name b.keys
  push b.keys (epochs.key slot name)
  let mask = u64 1 << u64 slot
  let child = edit mask (if second then u64 21 else u64 20) "Editor"
  let fields = resolver.Fields { body = resolver.Value { child.stamp, epochs.descriptor body } }
  b.inputs[1] = record child resolver.Fact { op = resolver.Change, id = b.file, fields = fields } body b.keys
  push b.keys (epochs.key (slot + 1) body)
  let grand = edit (mask | mask << 1) (if second then u64 31 else u64 30) "Linker"
  var alias = birth grand b.alias 1 link ""
  alias.fields = resolver.Fields { alias = resolver.Alias { grand.stamp, file b.file } }
  b.inputs[2] = record grand alias link b.keys
  push b.keys (epochs.key (slot + 2) link)
  b
}

fn visible b ref Branch, right bool = {
  use sys.fs.resolver
  let name = if right then "right" else "left"
  let body = if right then "right save" else "left save"
  let link = if right then "right link" else "left link"
  assert rows.len == 4 && heads.len == 2 && epochs.bindings.len == 3
  expect 9 1 "unrelated" (epochs.descriptor "kept")
  expect b.file 1 name (epochs.descriptor body)
  expect b.alias 1 link ""
  assert (get b.alias).active && resolver.samefile (get b.alias).fields.alias.target (file b.file)
  assert heads[0].id == b.file && resolver.samevalue heads[0].body (get b.file).fields.body
  assert std.fs.same (sys.fs.publication.token heads[0].body.stamp) b.keys[1].publication
  assert heads[1].id == 9 && resolver.samevalue heads[1].body (get 9).fields.body
  let hits = epochs.refs body
  assert hits.len == 2 && resolver.index.contains hits (file b.file) && resolver.index.contains hits (file b.alias)
  assert (epochs.refs (if right then "left save" else "right save")).len == 0
  invariants rows
}

fn rejected r ref epochs.Replica, close epochs.Close = {
  use sys.fs
  var before = fs.epochs.Selection { }
  assert epochs.attempt r before == fs.epochs.Applied
  let selected = before
  var tree = rows
  var bodies = heads
  var proposal = copy r
  epochs.receive proposal epochs.Closed { close }
  assert epochs.attempt proposal before == fs.epochs.Invalid
  assert fs.resolver.equal selected.head before.head && epochs.sameset selected.admitted before.admitted && epochs.sameset selected.open before.open
  agree tree bodies
}

-- A, its save, its alias, then the other branch in reverse. Swapping
-- the branches reverses this six-record history, including causal gaps.
fn order a ref Branch, b ref Branch, right bool, kept epochs.Input, invalid epochs.Input, keptkey sys.fs.epochs.Key -> epochs.Replica = {
  var r = epochs.Replica { }
  epochs.receive r kept
  if right then epochs.receive r invalid
  for s in a.inputs { epochs.receive r s }
  if !right then epochs.receive r invalid
  epochs.receive r a.inputs[0]
  epochs.receive r a.inputs[1]
  epochs.receive r b.inputs[2]
  epochs.receive r b.inputs[1]
  var expected = a.keys
  push expected keptkey
  let one = epochs.project r
  assert epochs.sameset expected one.admitted && epochs.sameset expected one.revisions[0].open
  visible a right
  epochs.receive r b.inputs[0]
  epochs.receive r b.inputs[0]
  let neither = epochs.project r
  for k in b.keys { push expected k }
  assert neither.admitted.len == 1 && epochs.samekey neither.admitted[0] keptkey
  assert epochs.sameset expected neither.revisions[0].open
  assert rows.len == 2 && heads.len == 1 && epochs.bindings.len == 1
  expect 9 1 "unrelated" (epochs.descriptor "kept")
  assert heads[0].id == 9 && sys.fs.resolver.samevalue heads[0].body (get 9).fields.body
  assert (epochs.refs "kept").len == 1 && (epochs.refs "right save").len == 0 && (epochs.refs "left save").len == 0
  rejected r epochs.Close { sha256 "both branches", expected }
  var unbased = b.keys
  unbased[0] = a.keys[0]
  rejected r epochs.Close { sha256 "save with the other root", unbased }
  r
}

-- A successor must name the complete close. All three proposals have a
-- structurally valid independent birth; only the last uses its exact base.
fn successorbase r ref epochs.Replica, chosen ref Branch, other ref Branch, second bool, head std.fs.Digest, kept sys.fs.epochs.Key = {
  var deps = buffer 12 sys.fs.epochs.Key
  push deps chosen.keys[0]
  let start = if second then 3 else 0
  let short = edit (u64 1 << u64 start) 50 "Editor"
  let slot = log.len
  push log sys.fs.resolver.Group { edit = short, start = facts.len, count = 1 }
  push facts (birth short 10 1 "extra" (epochs.descriptor "extra"))
  var partial = copy r
  epochs.receive partial (epochs.saved slot head "incomplete close base" deps)
  epochs.equivalent r partial
  let e = edit (u64 7 << u64 start | u64 64) 50 "Editor"
  let full = log.len
  push log sys.fs.resolver.Group { edit = e, start = facts.len, count = 1 }
  push facts (birth e 10 1 "extra" (epochs.descriptor "extra"))
  push deps kept
  push deps chosen.keys[1]
  push deps chosen.keys[2]
  deps[0] = other.keys[0]
  epochs.receive partial (epochs.saved full head "excluded variant" deps)
  epochs.equivalent r partial
  deps[0] = chosen.keys[0]
  epochs.receive partial (epochs.saved full head "complete close base" deps)
  let extended = epochs.project partial
  assert extended.admitted.len == 5 && extended.revisions[0].open.len == 1 && epochs.samekey extended.revisions[0].open[0] (epochs.key full "complete close base")
  expect 10 1 "extra" (epochs.descriptor "extra")
}

-- Correctly formed and authenticated, but the parent is absent in its
-- author's base. This competitor shares the left publication and birth.
-- Reconstruct from the close first. It cannot publish a prefix.
fn cases samepublication bool = {
  reset ()
  var left = branch samepublication false
  var right = branch samepublication true
  let independent = edit 0 40 "Owner"
  var empty = buffer 12 sys.fs.epochs.Key
  let kept = record independent (birth independent 9 1 "unrelated" (epochs.descriptor "kept")) "independent" empty
  let keptkey = epochs.key 6 "independent"
  let bad = edit 0 10 "Writer"
  let invalid = record bad (birth bad left.file 99 "bad" (epochs.descriptor "bad")) "invalid" empty
  var forward = order left right false kept invalid keptkey
  var backward = order right left true kept invalid keptkey
  epochs.equivalent forward backward
  for choose in 0..2 {
    var b = if choose == 1 then right else left
    var members = b.keys
    push members keptkey
    let successor = sha256 (if choose == 1 then "close right" else "close left")
    let c = epochs.Closed { epochs.Close { successor, members } }
    var first = forward
    var second = backward
    epochs.receive first c
    epochs.receive second c
    let closed = epochs.project first
    assert epochs.sameset members closed.admitted && closed.revisions[0].open.len == 0
    visible b (choose == 1)
    epochs.equivalent first second
    var replay = epochs.Replica { }
    epochs.receive replay c
    epochs.receive replay kept
    epochs.receive replay b.inputs[2]
    epochs.receive replay b.inputs[0]
    var selected = sys.fs.epochs.Selection { }
    assert epochs.attempt replay selected == sys.fs.epochs.Waiting
    epochs.receive replay b.inputs[1]
    epochs.equivalent first replay
    for s in left.inputs { epochs.receive replay s }
    for s in right.inputs { epochs.receive replay s }
    epochs.receive replay invalid
    epochs.receive replay c
    epochs.equivalent first replay
    if samepublication then {
      var other = if choose == 1 then left else right
      successorbase replay b other (choose == 1) successor keptkey
    }
  }
  print "fsresolver: competing " (if samepublication then "publication digests" else "births at distinct sequences") ", close and replay passed\n"
}
