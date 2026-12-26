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
type Outcome = enum#u32 Applied#0 | Waiting#1 | Invalid#2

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

-- Slot numbers refer to independently validated statements in stamp order.
-- A base is a set of these exact slots, including the full closed prefix.
-- Rivals lists earlier slots with a competing publication or birth.
type Checked = rec slot int, base slice u64, rivals slice int

fn bitmap count int -> buffer u64 = {
  var bits = buffer u64
  for _ in 0..(count + 63) / 64 { push bits 0 }
  bits
}

fn marked bits slice u64, slot int -> bool = bits[slot / 64] & u64 1 << u64 (slot % 64) != 0
fn mark bits view u64, slot int = { bits[slot / 64] = bits[slot / 64] | u64 1 << u64 (slot % 64) }

fn formed fs int, s ref Save, facts view resolver.Fact -> bool = {
  if s.edit.fs != fs || !std.fs.same s.key.publication (publication.token s.edit.stamp) || s.deps.len != s.edit.context.len || s.start < 0 || s.count <= 0 || s.start > facts.len - s.count then return false
  resolver.wellformed s.edit facts[s.start..s.start + s.count]
}

-- Match the two stamp-ordered histories in one pass. An ancestor's bits
-- must already be present when its dependent is matched. The private
-- resolver base contains exactly one statement per publication and birth.
fn check fs int, slot int, saves view Save, facts view resolver.Fact, checked ref buffer Checked, past int, closed bool -> bool = {
  let s = ref saves[slot]
  let changes = facts[s.start..s.start + s.count]
  var base = bitmap checked.len
  var rivals = buffer int
  var groups = buffer resolver.Group
  var ready = buffer resolver.Admission
  for i in 0..checked.len {
    let earlier = ref checked[i]
    let dep = ref saves[earlier.slot]
    let k = groups.len
    let observed = k < s.deps.len && same dep.key s.deps[k] && resolver.same dep.edit.stamp s.edit.context[k]
    if i < past && !observed then return false
    if conflict s dep facts then {
      if closed || observed then return false
      push rivals i
    }
    if !observed then continue
    for w in 0..earlier.base.len {
      if earlier.base[w] & base[w] != earlier.base[w] then return false
    }
    for j in earlier.rivals { if marked base j then return false }
    mark base i
    push groups (group dep)
    push ready resolver.Ready
  }
  if groups.len != s.deps.len then return false
  var rows = buffer resolver.Row
  var heads = buffer resolver.Head
  var work = resolver.Work { }
  if !resolver.snapshot fs groups facts ready rows heads (ref work) || !resolver.validbase rows changes s.edit then return false
  push checked Checked { slot, base, rivals }
  true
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

-- The close fixes its exact keys even when the corresponding saves are
-- absent. A dependent also fixes each missing member's logical clock.
type Member = rec key Key, slot int, clock u64

fn member claims slice Member, id std.fs.Token -> int = {
  for i in 0..claims.len { if std.fs.same claims[i].key.publication id then return i }
  -1
}

-- A dependency key identifies the exact statement that assigned a field.
-- A missing sibling dependency cannot change those bytes or the alias target.
fn assignments changes view resolver.Fact, dep ref Save, facts view resolver.Fact -> bool = {
  let stamp = dep.edit.stamp
  let source = facts[dep.start..dep.start + dep.count]
  for k in 0..changes.len {
    let f = ref changes[k]
    let v = ref f.fields
    let body = resolver.same v.body.stamp stamp
    let kind = resolver.same v.kind.stamp stamp
    let alias = resolver.same v.alias.stamp stamp
    if !body && !kind && !alias then continue
    let i = resolver.effect source f.id
    if i < 0 then return false
    let a = ref source[i].fields
    if body && !resolver.samevalue v.body a.body || kind && !resolver.samevalue v.kind a.kind || alias && !resolver.samealias v.alias a.alias then return false
  }
  true
}

-- In an incomplete chain, reject contradictions already determined by its
-- known members. A statement with its whole base present goes through check
-- exactly as it does in a completed close.
fn readiness slot int, saves view Save, facts view resolver.Fact, claims view Member, prior int -> Outcome = {
  let s = ref saves[slot]
  for i in 0..claims.len {
    let m = ref claims[i]
    if i < prior && !contains s.deps m.key then return Invalid
    if m.slot >= 0 && m.slot != slot && conflict s (ref saves[m.slot]) facts then return Invalid
  }
  var ready = Applied
  for i in 0..s.deps.len {
    let k = s.deps[i]
    let stamp = s.edit.context[i]
    let j = member claims k.publication
    if j < 0 || !same claims[j].key k || !std.fs.same k.publication (publication.token stamp) then return Invalid
    let m = ref claims[j]
    if m.clock != 0 && m.clock != stamp.clock then return Invalid
    m.clock = stamp.clock
    if m.slot < 0 then ready = Waiting else {
      if !assignments facts[s.start..s.start + s.count] (ref saves[m.slot]) facts then return Invalid
      for ancestor in saves[m.slot].deps { if !contains s.deps ancestor then return Invalid }
    }
  }
  if ready == Waiting && !resolver.validgroup (buffer resolver.Row) facts[s.start..s.start + s.count] s.edit true then return Invalid
  ready
}

-- Every member observes all earlier closes. After collecting clocks from
-- statements and dependents, assign each still-unknown clock its earliest
-- possible value. An empty close adds no ordering constraint.
fn pending closes view Close, claims slice Member -> Outcome = {
  var high = u64 0
  var i = 0
  for c in closes {
    let prior = high
    for _ in c.members {
      if prior == 0xffffffffffffffff then return Invalid
      let known = claims[i].clock
      let clock = if known == 0 then prior + 1 else known
      if clock <= prior then return Invalid
      if clock > high then high = clock
      i = i + 1
    }
  }
  Waiting
}

-- Drop the open edits that conflict and those built on them, then project
-- what is left. These buffers are apart from project's because a callee's
-- data stacks lie above all its caller's, and check is the deeper call.
fn settle fs int, epoch std.fs.Digest, checked view Checked, past int, saves view Save, facts view resolver.Fact, selection ref Selection, rows ref buffer resolver.Row, heads ref buffer resolver.Head -> Outcome = {
  var suspended = bitmap checked.len
  for i in past..checked.len {
    for j in checked[i].rivals {
      mark suspended i
      mark suspended j
    }
  }
  var groups = buffer resolver.Group
  var ready = buffer resolver.Admission
  var admitted = buffer Key
  var open = buffer Key
  for n in 0..checked.len {
    let entry = ref checked[n]
    let s = ref saves[entry.slot]
    if n >= past then {
      push open s.key
      var blocked = marked suspended n
      for w in 0..entry.base.len { if entry.base[w] & suspended[w] != 0 then blocked = true }
      if blocked then continue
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

-- Waiting fences a close whose selected records are still in transit.
-- Waiting and Invalid both leave the caller's last completed view intact.
-- Closed choices are final. Within a close every selected pair
-- must be consistent. Open peers are compared after validation.
fn project fs int, first std.fs.Digest, closes view Close, saves view Save, facts view resolver.Fact, includeopen bool, selection ref Selection, rows ref buffer resolver.Row, heads ref buffer resolver.Head -> Outcome = {
  var epoch = first
  var checked = buffer Checked
  var claims = buffer Member
  var waiting = false
  var past = 0
  for e in 0..closes.len + 1 {
    if e == closes.len && waiting then return pending closes claims
    past = checked.len
    if e == closes.len && !includeopen then break
    let prior = claims.len
    var order = ordered saves epoch closes e
    if e < closes.len then {
      for k in closes[e].members {
        if member claims k.publication >= 0 then return Invalid
        let i = find saves order k
        var clock = u64 0
        if i < 0 then {
          for j in 0..saves.len { if same saves[j].key k then return Invalid }
          waiting = true
        } else {
          if !formed fs (ref saves[i]) facts then return Invalid
          clock = saves[i].edit.stamp.clock
        }
        push claims Member { k, i, clock }
      }
    }
    for i in order {
      if waiting then {
        let state = readiness i saves facts claims prior
        if state == Invalid then return Invalid
        if state == Waiting then continue
      }
      if e == closes.len && !formed fs (ref saves[i]) facts then continue
      let ok = check fs i saves facts checked past (e < closes.len)
      if !ok && e < closes.len then return Invalid
    }
    if e < closes.len then epoch = closes[e].head
  }
  settle fs epoch checked past saves facts selection rows heads
}
