-- Bedrock selected and verified this source slot, including the build
-- binding. Its first pair names the root. Later pairs are G programs or
-- exact C content dependencies admitted at stage time.
type Program = rec code arr 32 byte, digest arr 32 byte

type Closure = rec count int, programs arr 16 Program, selection arr 32 byte

fn selected slots ref cap Space, index u32 -> opt Closure = {
  var header = arr 1280 byte
  if index >= 3 || std.space.read slots (int index) header != 3 then return None
  if load u32 header 8 != 3 || load u32 header 12 != 1 then return None
  let count = int (load u32 header 136)
  if count == 0 || count > 16 then return None
  let programs = try decode arr 16 Program header[256..1280]
  Some Closure { count, programs, sha256 header }
}

type Image = rec memory cap Memory, size int, boot arr 32 byte

-- Match struct sys_program in cell/sys.h. Read at the exact end of the
-- hashed image, before the padding of the final Memory page.
type Trailer = rec
  magic arr 8 byte,
  code arr 32 byte,
  boot arr 32 byte,
  named u16,
  direction u16,
  word arr 64 byte

fn equal a arr 32 byte, b arr 32 byte -> bool = {
  for i in 0..32 { if a[i] != b[i] then return false }
  true
}

-- The starter knows the root's boot type. For a child the catalog
-- records the checked trailer's type and spawn prog supplies its own.
-- A value, no argument or a subset of the two Channel directions.
fn read program Program, expected opt arr 32 byte -> opt Image = {
  let size, result = std.binary_cache.read program.digest
  var bytes = arr 140 byte
  if let memory = result then {
    if size < bytes.len || !memread memory (size - bytes.len) bytes then return None
    let trailer = try decode Trailer bytes
    for i in 0..8 { if trailer.magic[i] != "GRNPRG4\0"[i] then return None }
    if !equal trailer.code program.code then return None
    if let boot = expected then { if !equal trailer.boot boot then return None }
    if trailer.named > 1 || trailer.word[63] != 0 then return None
    if trailer.direction != 1 && trailer.direction & 0xfff3 != 0 then return None
    return Some Image { memory, size, trailer.boot }
  }
  return None
}

type Catalog = rec memory opt cap Memory, size int
type Root = rec image Image, assets opt cap Memory

-- A failed installation ends this boot. Catalog holds last for the VM.
-- Publish the root last, while the starter still has the sole handle.
-- Only verify a content leaf. It has no G interface and conveys
-- no right to start a service or open its data.
fn install authority ref cap Instance, closure ref Closure, boot arr 32 byte, supplied Catalog -> opt Root = {
  var catalog = supplied
  var empty = Catalog { }
  for i in 0..closure.count {
    let pos = closure.count - 1 - i
    let p = closure.programs[pos]
    if equal p.code p.digest then {
      if pos == 0 then return None
      let _, leaf = std.binary_cache.read p.digest
      if let h = leaf then drop h else return None
      continue
    }
    var image = try read p (if pos == 0 then Some boot else None)
    let count = std.binary_cache.assets image.memory image.size catalog.memory catalog.size
    if count < 0 then return None
    let slot = std.instance.publish authority image.memory image.size p.code image.boot p.digest (if count == 0 then ref empty.memory else ref catalog.memory)
    if slot < 0 then return None
    if pos == 0 then {
      if count == 0 then catalog.memory = None
      return Some Root { image, catalog.memory }
    }
  }
  None
}

type Grants T = rec heap opt cap Space, data opt cap Space, argument opt T

-- On refusal the unmoved Spaces and argument die here. The caller keeps
-- the frozen root image for retry and owns the Cell on success.
fn start authority ref cap Instance, root ref Root, budget int, argument T -> int, opt cell = {
  let opened, heap, data = std.instance.spaces authority "#system"
  if opened < 0 then return opened, None
  var grants = Grants { heap, data, Some argument }
  let index, _, owner = std.instance.start authority "#system" root.image.memory root.image.size root.assets budget grants.heap grants.data grants.argument
  index, owner
}

-- The structural boot type checked by apps/source.c. The headless root
-- receives no device, management or boot Space grants.
type Startup = rec ready wchan int

const STARTUP str = "93303a25b72a00acc07ceffeed9a80c633a41b9c17c6ec695750f38b087bd178"

fn startup -> arr 32 byte = {
  var hash = arr 32 byte
  for i in 0..32 {
    hash[i] = std.quic.x509.digit STARTUP[i * 2] << 4 | std.quic.x509.digit STARTUP[i * 2 + 1]
  }
  hash
}

const BLOCK int = 2097152

global pair arr 4194304 byte

-- The first cell keeps the sole boot writer. Compare the running
-- binding with current again before changing either slot. On refusal
-- exit with the writer so any uncommitted changes die with it.
fn confirm slots ref cap Space, running arr 32 byte -> bool = {
  if std.space.read slots 0 pair[0..BLOCK] != 3 then return false
  if !equal running (sha256 pair[0..1280]) then return false
  store pair 16 (u32 0)
  std.blit pair[BLOCK..pair.len] pair[0..BLOCK]
  std.space.write slots 0 pair >= 0
}

-- Completion can arrive before a queued reply. Poll once more after
-- teardown, without waiting for a writer handed to another cell.
fn supervise slots ref cap Space, promote bool, running arr 32 byte, replies rchan int, system cell = {
  var ended = false
  var status = 0
  let reply = select {
    recv replies message => message
    await system code => {
      ended = true
      status = try code
      select {
        recv replies message => message
        default => None
      }
    }
  }
  if let ready = reply then {
    if ready != 1 then exit 1
  } else {
    print "bootstrap: no readiness\n"
    exit 1
  }
  if promote then {
    if !confirm slots running then {
      print "bootstrap: confirmation failed\n"
      exit 1
    }
    print "bootstrap: current copied to good\n"
  }
  print "bootstrap: G root ready\n"
  if !ended then status = try await system
  if status != 0 then exit 1
}

fn main events rchan std.instance.Boot = {
  var catalog = Catalog { }
  var grants = std.instance.Boot { }
  var words = std.instance.Boot { }
  for _ in 0..16 {
    var grant = try recv events
    if grant.kind == 23 then catalog = Catalog { grant.memory, grant.code } else if grant.kind == 7 then grants = grant else if grant.kind == 11 then {
      words = grant
      break
    }
  }
  assert words.flags & 1 != 0 && words.code == 0
  if words.flags & 8 != 0 then panic "bootstrap: no retained build"
  var slots = if let h = words.space then h else panic "missing boot Space"
  var authority = if let h = grants.instance then h else panic "missing Instance"
  var closure = try selected slots words.index
  var root = try install authority closure (startup ()) catalog
  drop events
  let ready, replies = channel int 1
  let _, owner = start authority root (64 * 1024 * 1024) Startup { ready }
  drop root
  supervise slots (words.index == 0 && words.flags & 4 != 0) closure.selection replies (try owner)
}
