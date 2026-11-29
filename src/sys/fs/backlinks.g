-- Stable node slots identify rows in both local multimaps. A bucket holds
-- slot+1 links in ascending slot order. Each comparison uses the whole key.
const BUCKETS int = 256

type Row = rec key opt std.fs.Digest, next int
type Index = rec first arr BUCKETS int, rows arr tree.NODES Row

global bodies Index
global inverse Index

-- A reference occupies 24 bytes. Its filesystem is part of the key even
-- if another mounted filesystem allocates the same numeric File ID.
fn refkey file std.fs.FileRef -> std.fs.Digest = {
  var key = arr 32 byte
  store key 0 file.file
  store key 8 file.filesystem
  key
}

fn bucket key std.fs.Digest -> int = int (key[0] ^ key[8])

fn set index ref Index, node int, key opt std.fs.Digest = {
  let row = ref index.rows[node]
  if let old = row.key then {
    if let replacement = key then if blobs.same old replacement then return
    let b = bucket old
    var link = index.first[b]
    var previous = 0
    while link != node + 1 {
      assert link != 0
      previous = link
      link = index.rows[link - 1].next
    }
    if previous == 0 then index.first[b] = row.next else index.rows[previous - 1].next = row.next
    row.key = None
    row.next = 0
  }
  if let replacement = key then {
    let b = bucket replacement
    var link = index.first[b]
    var previous = 0
    while link != 0 && link < node + 1 {
      previous = link
      link = index.rows[link - 1].next
    }
    row.next = link
    row.key = Some replacement
    if previous == 0 then index.first[b] = node + 1 else index.rows[previous - 1].next = node + 1
  }
}

-- A requested alias remains in the inverse map even while its own physical
-- children make it inactive. Its own blob is visible in that case alone.
fn keys node int -> opt std.fs.Digest, opt std.fs.Digest = {
  if tree.access 0 node != std.fs.Ok then return None, None
  let info = tree.infoat node history.len
  let body = if std.fs.hasblob info then Some info.blob else None
  if let file = info.alias then {
    let target = Some (refkey file)
    if tree.visible tree.nodes[node].child history.len == 0 then return None, target
    return body, target
  }
  return body, None
}

fn refresh node int = {
  let body, target = keys node
  set (ref bodies) node body
  set (ref inverse) node target
}

-- A recursive deletion retires one binding for the whole physical subtree.
-- Drop its represented members while the observed parent paths are live.
fn forget root int = {
  for node in 0..tree.nodes.len {
    if tree.access root node != std.fs.Ok then continue
    set (ref bodies) node None
    set (ref inverse) node None
  }
}

-- Rebuild in slot order directly from the visible forward records. Consume
-- each expected row from its bucket, checking its full key and slot. The
-- final empty cursors also rule out extras. No second full map is needed.
fn matches index ref Index, cursor ref arr BUCKETS int, node int, key opt std.fs.Digest -> bool = {
  let row = ref index.rows[node]
  if let expected = key then {
    let b = bucket expected
    if cursor[b] != node + 1 then return false
    if let actual = row.key then {
      if !blobs.same expected actual then return false
    } else return false
    cursor[b] = row.next
  } else if let extra = row.key then return false
  true
}

fn check -> bool = {
  var direct = bodies.first
  var targets = inverse.first
  for node in 0..tree.nodes.len {
    let body, target = keys node
    if !matches (ref bodies) (ref direct) node body || !matches (ref inverse) (ref targets) node target then return false
  }
  for i in 0..BUCKETS { if direct[i] != 0 || targets[i] != 0 then return false }
  true
}

-- Save the binding selected at query time, so NEXT keeps the entry's name
-- and identity when a later publication moves it or installs another alias.
global snapshots arr HANDLES buffer tree.NODES int

fn collect handle int, scope int, blob std.fs.Digest = {
  let hits = ref snapshots[handle]
  trim hits
  var seen = arr tree.NODES bool
  var after = 0
  var key = blob
  var direct = true
  loop {
    let index = if direct then ref bodies else ref inverse
    var link = index.first[bucket key]
    while link != 0 {
      let node = link - 1
      let row = ref index.rows[node]
      link = row.next
      if seen[node] then continue
      if let actual = row.key then {
        if !blobs.same actual key || tree.access scope node != std.fs.Ok then continue
        if !direct && tree.visible tree.nodes[node].child history.len != 0 then continue
        push hits tree.nodes[node].binding
        seen[node] = true
      }
    }
    if after == hits.len then break
    let target = tree.bindings[hits[after]].node
    key = refkey std.fs.FileRef { filesystem, tree.nodes[target].id }
    after = after + 1
    direct = false
  }
}
