-- Two multimaps: the files with a body of their own by blob, and the aliases by
-- target. Stable node slots identify the rows of both. A bucket holds slot+1
-- links in ascending slot order. Each comparison uses the whole key.
const BODIES int = 0

const ALIASES int = 1

-- A file joins the end of its chain, which has an entry for each open version.
const BUCKETS int = 1024

type Row = rec key opt std.fs.Digest, next int
type Firsts = arr BUCKETS int

global first arr 2 Firsts

-- A node after the last row has no key.
global rows buffer arr 2 Row

-- A reference occupies 24 bytes. Its filesystem is part of the key even
-- if another mounted filesystem allocates the same numeric File ID.
fn refkey file std.fs.FileRef -> std.fs.Digest = {
  var key = arr 32 byte
  store key 0 file.file
  store key 8 file.filesystem
  key
}

fn bucket key std.fs.Digest -> int = int (load u16 key 0 ^ load u16 key 8) % BUCKETS

fn set map int, node int, key opt std.fs.Digest = {
  let none = arr 2 Row
  if let _ = key then while rows.len <= node { push rows none }
  if node >= rows.len then return
  let row = ref rows[node][map]
  if let old = row.key then {
    if let replacement = key then if blobs.same old replacement then return
    let b = bucket old
    var link = first[map][b]
    var previous = 0
    while link != node + 1 {
      assert link != 0
      previous = link
      link = rows[link - 1][map].next
    }
    if previous == 0 then first[map][b] = row.next else rows[previous - 1][map].next = row.next
    row.key = None
    row.next = 0
  }
  if let replacement = key then {
    let b = bucket replacement
    var link = first[map][b]
    var previous = 0
    while link != 0 && link < node + 1 {
      previous = link
      link = rows[link - 1][map].next
    }
    row.next = link
    row.key = Some replacement
    if previous == 0 then first[map][b] = node + 1 else rows[previous - 1][map].next = node + 1
  }
}

-- A requested alias remains in the inverse map even while its own physical
-- children make it inactive. Its own blob is visible in that case alone.
fn keys node int -> opt std.fs.Digest, opt std.fs.Digest = {
  if tree.nodes[node].id == 0 || tree.live node != std.fs.Ok then return None, None
  let info = tree.infoat node history.len
  let body = if std.fs.hasblob info then Some info.blob else None
  if let file = info.alias then {
    let target = Some (refkey file)
    if tree.visible tree.nodes[node].child history.len == 0 then return None, target
    return body, target
  }
  return body, None
}

-- Rebuild in slot order directly from the visible forward records. Consume
-- each expected row from its bucket, checking its full key and slot. The
-- final empty cursors also rule out extras. No second full map is needed.
fn matches map int, cursor ref Firsts, node int, key opt std.fs.Digest -> bool = {
  if node >= rows.len then return if let _ = key then false else true
  let row = ref rows[node][map]
  if let expected = key then {
    let b = bucket expected
    if cursor[b] != node + 1 then return false
    if let actual = row.key then {
      if !blobs.same expected actual then return false
    } else return false
    cursor[b] = row.next
  } else if let _ = row.key then return false
  true
}

fn check -> bool = {
  var direct = first[BODIES]
  var targets = first[ALIASES]
  for node in 0..tree.nodes.len {
    let body, target = keys node
    if !matches BODIES (ref direct) node body || !matches ALIASES (ref targets) node target then return false
  }
  for i in 0..BUCKETS { if direct[i] != 0 || targets[i] != 0 then return false }
  true
}

-- The files that one query can find.
const HITS int = 4096

-- Save the binding selected at query time, so NEXT keeps the entry's name
-- and identity when a later publication moves it or installs another alias.
global snapshots arr HANDLES buffer HITS int

-- Find the files with this body, then the aliases of each in turn. False
-- means that there are more than fit.
fn collect handle int, scope int, blob std.fs.Digest -> bool = {
  let hits = ref snapshots[handle]
  trim hits
  var seen = arr tree.WORDS u64
  var after = 0
  var key = blob
  var map = BODIES
  loop {
    var link = first[map][bucket key]
    while link != 0 {
      let node = link - 1
      let row = ref rows[node][map]
      link = row.next
      let mask = u64 1 << u64 (node % 64)
      if seen[node / 64] & mask != 0 then continue
      if let actual = row.key then {
        if !blobs.same actual key || tree.access scope node != std.fs.Ok then continue
        if map == ALIASES && tree.visible tree.nodes[node].child history.len != 0 then continue
        if hits.len == HITS then return false
        push hits tree.nodes[node].binding
        seen[node / 64] = seen[node / 64] | mask
      }
    }
    if after == hits.len then break
    let target = tree.bindings[hits[after]].node
    key = refkey std.fs.FileRef { filesystem, tree.nodes[target].id }
    after = after + 1
    map = ALIASES
  }
  true
}
