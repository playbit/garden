-- GSUB single and ligature subtables. Inter's Latin GSUB lookups have
-- LookupFlag zero. Ignorables can intervene between matched components.
-- A non-joiner blocks substitution across it.
-- Marks following the last component retain its cluster when the
-- component joins the ligature. The whole grapheme has one cluster.
fn simple d str, lookup int, gs view Positioned, index int, n ref int -> bool = {
  assert opentype.word d (lookup + 2) == 0
  let kind = opentype.word d lookup
  for i in 0..opentype.word d (lookup + 4) {
    let p = opentype.rel d lookup (6 + 2 * i)
    let cov = opentype.coverage d (opentype.rel d p 2) gs[index].id
    if cov < 0 then continue
    if kind == 1 then {
      let fmt = opentype.word d p
      assert fmt == 1 || fmt == 2
      gs[index].id = if fmt == 1 then (gs[index].id + opentype.word d (p + 4)) % 65536 else opentype.word d (p + 6 + 2 * cov)
      return true
    }
    assert kind == 4 && opentype.word d p == 1
    let set = opentype.rel d p (6 + 2 * cov)
    for j in 0..opentype.word d set {
      let lig = opentype.item d set j
      let count = opentype.word d (lig + 2)
      var last = index
      var matches = true
      for k in 1..count {
        last = last + 1
        while last < copy n && gs[last].invisible != 0 && gs[last].invisible != 0x200C {
          last = last + 1
        }
        if last >= copy n || gs[last].invisible != 0 || gs[last].id != opentype.word d (lig + 2 + 2 * k) then {
          matches = false
          break
        }
      }
      if !matches then continue
      let cluster = gs[last].cluster
      var following = last + 1
      while following < copy n && gs[following].cluster == cluster {
        gs[following].cluster = gs[index].cluster
        following = following + 1
      }
      gs[index].id = opentype.word d lig
      var write = index + 1
      for k in index + 1..last {
        if gs[k].invisible == 0 then continue
        gs[write] = gs[k]
        gs[write].cluster = gs[index].cluster
        write = write + 1
      }
      for k in last + 1..copy n {
        gs[write] = gs[k]
        write = write + 1
      }
      n = write
      return true
    }
  }
  false
}

-- Match the three ChainedSequenceContext sequences. The backtrack array
-- is nearest-first. Format 2's first input class selected the rule set.
fn sequence d str, q ref int, gs slice Positioned, cursor ref int, step int, skip int, p int, classes int, input bool -> bool = {
  let count = opentype.word d (copy q)
  q = copy q + 2
  for k in skip..count {
    var j = copy cursor
    while j >= 0 && j < gs.len && gs[j].invisible != 0 {
      if input && gs[j].invisible == 0x200C then return false
      j = j + step
    }
    cursor = j + step
    if j < 0 || j >= gs.len then return false
    let value = opentype.word d (copy q)
    q = copy q + 2
    if classes >= 0 then {
      if opentype.classof d classes gs[j].id != value then return false
    } else if opentype.coverage d (p + value) gs[j].id < 0 then return false
  }
  true
}

-- All nested lookups in this face act on the first input.
fn records d str, q int, index int, gs view Positioned, n ref int, list int = {
  for j in 0..opentype.word d q {
    let a = q + 2 + 4 * j
    assert opentype.word d a == 0
    let lookup = opentype.item d list (opentype.word d (a + 2))
    let applied = simple d lookup gs index n
  }
}

fn context d str, p int, gs view Positioned, index int, n ref int, list int -> bool = {
  let fmt = opentype.word d p
  if fmt == 3 then {
    var q = p + 2
    var back = index - 1
    var forward = index
    if !sequence d (ref q) gs[0..copy n] (ref back) (-1) 0 p (-1) false then return false
    if !sequence d (ref q) gs[0..copy n] (ref forward) 1 0 p (-1) true then return false
    if !sequence d (ref q) gs[0..copy n] (ref forward) 1 0 p (-1) false then return false
    records d q index gs n list
    return true
  }
  assert fmt == 2
  if opentype.coverage d (opentype.rel d p 2) gs[index].id < 0 then return false
  let input = opentype.rel d p 6
  let cls = opentype.classof d input gs[index].id
  if cls >= opentype.word d (p + 10) then return false
  let offset = opentype.word d (p + 12 + 2 * cls)
  if offset == 0 then return false
  let set = p + offset
  for i in 0..opentype.word d set {
    var q = opentype.item d set i
    var back = index - 1
    var forward = index + 1
    if !sequence d (ref q) gs[0..copy n] (ref back) (-1) 0 p (opentype.rel d p 4) false then continue
    if !sequence d (ref q) gs[0..copy n] (ref forward) 1 1 p input true then continue
    if !sequence d (ref q) gs[0..copy n] (ref forward) 1 0 p (opentype.rel d p 8) false then continue
    records d q index gs n list
    return true
  }
  false
}

fn apply d str, plan ref opentype.Plan, gs view Positioned -> int = {
  var n = gs.len
  for lookup in plan.lookups {
    assert opentype.word d (lookup + 2) == 0
    var index = 0
    while index < n {
      if gs[index].invisible != 0 then {
        index = index + 1
        continue
      }
      if opentype.word d lookup == 6 then {
        for i in 0..opentype.word d (lookup + 4) {
          if context d (opentype.rel d lookup (6 + 2 * i)) gs index (ref n) plan.list then break
        }
      } else {
        let applied = simple d lookup gs index (ref n)
      }
      index = index + 1
    }
  }
  n
}
