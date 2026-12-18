-- A definition is a nominal identity. Two records with the same fields
-- can have different names, or the same name in two different snapshots.
type Edge = rec source u32, target u32, previous u32

type Bindings = rec table cap Memory, slots view u32 in table, edges buffer Edge

fn create count int -> Bindings = {
  let table = try memcreate ((count * 8 + 4095) / 4096 * 4096)
  let slots = try map u32 table
  Bindings { table = table, slots = slots }
}

-- Slot values and reverse links are one-based. Definition indices,
-- including the root, are zero-based as in the reader.
fn slot b ref Bindings, s ref snapshot.Snapshot, data str, name str -> int = {
  let hash = sha256 name
  var i = int (load u32 hash 0) % b.slots.len
  for _ in 0..b.slots.len {
    let id = b.slots[i]
    if id == 0 then return i
    let d = s.definitions[int id - 1]
    if lex.same data[d.name..d.end] name then return i
    i = (i + 1) % b.slots.len
  }
  panic "full source name table"
}

fn identities b ref Bindings, s ref snapshot.Snapshot, data str -> str = {
  for i in 0..s.definitions.len {
    let d = s.definitions[i]
    let pos = slot b s data data[d.name..d.end]
    if b.slots[pos] != 0 then return "duplicate source declaration"
    b.slots[pos] = u32 (i + 1)
    let group = s.objects[d.group]
    if load u32 data (group.start + 1) == 1 then s.definitions[i].hash = group.hash else {
      var member = arr 37 byte
      member[0] = snapshot.MEMBER
      for j in 0..32 { member[1 + j] = group.hash[j] }
      store member 33 (u32 d.index)
      s.definitions[i].hash = sha256 member
    }
  }
  ""
}

fn edges b ref Bindings, s ref snapshot.Snapshot, data str -> str = {
  for i in 0..s.definitions.len {
    let d = s.definitions[i]
    var pos = d.first
    s.definitions[i].edge = u32 b.edges.len
    for _ in 0..d.count {
      let start = pos
      while data[pos] != 0 { pos = pos + 1 }
      let id = b.slots[slot b s data data[start..pos]]
      if id == 0 then return "missing source declaration"
      let j = int id - 1
      let target = s.definitions[j]
      let hash = data[pos + 1..pos + 33]
      var previous = u32 0
      if d.group == target.group then {
        if !lex.same hash (arr 32 byte) then return "expected an internal source reference"
        previous = target.reverse
        s.definitions[j].reverse = u32 (b.edges.len + 1)
      } else if !lex.same hash target.hash then return "wrong source revision"
      push b.edges Edge { u32 i, u32 j, previous }
      pos = pos + 33
    }
  }
  ""
}

-- A group must be exactly one strongly connected component. Start
-- at each group's first member. Every member must be reachable from
-- it and be able to reach it, following only in-group references.
fn connected b ref Bindings, s ref snapshot.Snapshot, reverse bool -> bool = {
  var queue = buffer u32
  for i in 0..s.definitions.len {
    let first = s.definitions[i].index == 0
    s.definitions[i].seen = first
    if first then push queue (u32 i)
  }
  var pos = 0
  while pos < queue.len {
    let d = s.definitions[int queue[pos]]
    if reverse then {
      var index = d.reverse
      while index != 0 {
        let edge = b.edges[int index - 1]
        if !s.definitions[int edge.source].seen then {
          s.definitions[int edge.source].seen = true
          push queue edge.source
        }
        index = edge.previous
      }
    } else {
      for j in 0..d.count {
        let id = b.edges[int d.edge + j].target
        if s.definitions[int id].group == d.group && !s.definitions[int id].seen then {
          s.definitions[int id].seen = true
          push queue id
        }
      }
    }
    pos = pos + 1
  }
  queue.len == s.definitions.len
}

fn read b ref Bindings, s ref snapshot.Snapshot, data str -> str = {
  let names_error = identities b s data
  if names_error.len > 0 then return names_error
  let edge_error = edges b s data
  if edge_error.len > 0 then return edge_error
  if !connected b s false || !connected b s true then return "disconnected source group"
  ""
}
