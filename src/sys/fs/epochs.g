-- Recipient-side admission after authentication. Each statement supplies the
-- expanded edit and its fact range in one filesystem's immutable evidence.
-- Dependencies name the exact statements in edit.context, in stamp order.
type Key = rec publication std.fs.Token, digest std.fs.Digest

type Save = rec
  epoch std.fs.Digest,
  key Key,
  deps slice Key,
  edit resolver.Edit,
  start int,
  count int

-- The verified chain starts at first. Each close names its predecessor's
-- entire membership and the successor head. Signatures and storage live
-- outside this calculation.
type Close = rec head std.fs.Digest, members slice Key

type Selection = rec head std.fs.Digest, admitted slice Key, open slice Key
type Outcome = enum u32 Applied#0 | Waiting#1 | Invalid#2

fn same a Key, b Key -> bool = std.fs.same a.publication b.publication && resolver.equal a.digest b.digest

fn contains keys slice Key, key Key -> bool = {
  for k in keys { if same k key then return true }
  false
}

fn find saves view Save, slots slice int, key Key -> int = {
  for i in slots { if same saves[i].key key then return i }
  -1
}

fn group s ref Save -> resolver.Group = resolver.Group { edit = s.edit, start = s.start, count = s.count }

fn conflict a ref Save, b ref Save, facts view resolver.Fact -> bool = {
  if std.fs.same a.key.publication b.key.publication then return true
  for i in a.start..a.start + a.count {
    if facts[i].op != resolver.Birth then continue
    for j in b.start..b.start + b.count {
      if facts[j].op == resolver.Birth && facts[j].id == facts[i].id then return true
    }
  }
  false
}

-- Validate in the signed base alone. Two variants can even have identical
-- resolver stamps. Only their statement keys distinguish their witnesses.
fn valid fs int, s ref Save, saves view Save, facts view resolver.Fact, checked slice int -> bool = {
  if s.edit.fs != fs || !std.fs.same s.key.publication (publication.token s.edit.stamp) || s.deps.len != s.edit.context.len || s.start < 0 || s.count <= 0 || s.start > facts.len - s.count then return false
  let changes = facts[s.start..s.start + s.count]
  if !resolver.wellformed s.edit changes then return false
  var base = buffer int
  var groups = buffer resolver.Group
  var ready = buffer resolver.Admission
  for k in 0..s.deps.len {
    let i = find saves checked s.deps[k]
    if i < 0 then return false
    let dep = ref saves[i]
    if !resolver.same dep.edit.stamp s.edit.context[k] || conflict s dep facts then return false
    for ancestor in dep.deps { if !contains s.deps ancestor then return false }
    for j in base { if conflict dep (ref saves[j]) facts then return false }
    push base i
    push groups (group dep)
    push ready resolver.Ready
  }
  var rows = buffer resolver.Row
  var heads = buffer resolver.Head
  var work = resolver.Work { }
  resolver.snapshot fs groups facts ready rows heads (ref work) && resolver.validbase rows changes s.edit
}

-- Collect distinct records of this epoch in causal order. Every valid edit
-- has a strictly greater clock than each dependency.
fn ordered saves view Save, epoch std.fs.Digest, closes view Close, e int -> buffer int = {
  var order = buffer int
  for i in 0..saves.len {
    let s = ref saves[i]
    if !resolver.equal s.epoch epoch || e < closes.len && !contains closes[e].members s.key then continue
    if find saves order s.key >= 0 then continue
    push order i
    var j = order.len - 1
    while j > 0 {
      let prev = ref saves[order[j - 1]]
      let later = if resolver.same prev.edit.stamp s.edit.stamp then resolver.names.compare prev.key.digest s.key.digest > 0 else resolver.later prev.edit.stamp s.edit.stamp
      if !later then break
      order[j] = order[j - 1]
      j = j - 1
    }
    order[j] = i
  }
  order
}

-- Waiting fences a close whose selected records are still in transit.
-- Waiting and Invalid both leave the caller's last completed view intact.
-- Closed choices are final. Within a close every selected pair
-- must be consistent. Open peers are compared after validation.
fn project fs int, first std.fs.Digest, closes view Close, saves view Save, facts view resolver.Fact, selection ref Selection, rows ref buffer resolver.Row, heads ref buffer resolver.Head -> Outcome = {
  var epoch = first
  var checked = buffer int
  var past = 0
  for e in 0..closes.len + 1 {
    past = checked.len
    var order = ordered saves epoch closes e
    if e < closes.len then {
      let members = closes[e].members
      for j in 0..members.len {
        for k in 0..j {
          if std.fs.same members[j].publication members[k].publication then return Invalid
        }
      }
      if order.len != members.len then return Waiting
    }
    for i in order {
      let s = ref saves[i]
      var ok = valid fs s saves facts checked
      if ok then {
        let n = if e < closes.len then checked.len else past
        for j in checked[0..n] { if conflict s (ref saves[j]) facts then ok = false }
      }
      if ok then push checked i else if e < closes.len then return Invalid
    }
    if e < closes.len then epoch = closes[e].head
  }
  var groups = buffer resolver.Group
  var ready = buffer resolver.Admission
  var admitted = buffer Key
  var open = buffer Key
  for n in 0..checked.len {
    let i = checked[n]
    let s = ref saves[i]
    if n >= past then {
      push open s.key
      var suspended = false
      for j in checked[past..checked.len] {
        if i != j && conflict s (ref saves[j]) facts then suspended = true
      }
      for dep in s.deps { if !contains admitted dep then suspended = true }
      if suspended then continue
    }
    push admitted s.key
    push groups (group s)
    push ready resolver.Ready
  }
  var work = resolver.Work { }
  if !resolver.snapshot fs groups facts ready rows heads (ref work) then return Invalid
  selection = Selection { epoch, admitted, open }
  Applied
}
