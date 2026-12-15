-- Bedrock selected and verified this source slot, including the build
-- binding. Its first pair names the root. Later pairs are G programs or
-- exact C content dependencies admitted at stage time.
type Program = rec code arr 32 byte, digest arr 32 byte

type Closure = rec count int, programs arr 16 Program

fn selected slots ref cap Space, index u32 -> opt Closure = {
  var header = arr 1280 byte
  if index >= 3 || std.space.read slots (int index) header != 3 then return None
  if load u32 header 8 != 3 || load u32 header 12 != 1 then return None
  let count = int (load u32 header 136)
  if count == 0 || count > 16 then return None
  let programs = try decode arr 16 Program header[256..1280]
  Some Closure { count, programs }
}

type Image = rec memory cap Memory, size int, boot arr 32 byte

-- Match struct sys_program in cell/sys.h. Read at the exact end of the
-- hashed image, before the padding of the final Memory page.
type Trailer = rec
  magic arr 8 byte,
  code arr 32 byte,
  boot arr 32 byte,
  named u32,
  word arr 64 byte

fn equal a arr 32 byte, b arr 32 byte -> bool = {
  for i in 0..32 { if a[i] != b[i] then return false }
  true
}

-- The starter knows the root's boot type. For a child the catalog
-- records the checked trailer's type and spawn prog supplies its own.
fn read program Program, expected opt arr 32 byte -> opt Image = {
  let size, result = std.binary_cache.read program.digest
  var bytes = arr 140 byte
  if let memory = result then {
    if size < bytes.len || !memread memory (size - bytes.len) bytes then return None
    let trailer = try decode Trailer bytes
    for i in 0..8 { if trailer.magic[i] != "GRNPRG1\0"[i] then return None }
    if !equal trailer.code program.code then return None
    if let boot = expected then { if !equal trailer.boot boot then return None }
    if trailer.named > 1 || trailer.word[63] != 0 then return None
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

type Grants = rec heap opt cap Space, data opt cap Space, boot opt rchan int

-- On refusal the unmoved Spaces and reader die here. The caller keeps
-- the frozen root image for retry and owns the Cell on success.
fn start authority ref cap Instance, root ref Root, budget int, reader rchan int -> int, opt cell = {
  let opened, heap, data = std.instance.spaces authority "#system"
  if opened < 0 then return opened, None
  var grants = Grants { heap, data, Some reader }
  let index, _, owner = std.instance.start authority "#system" root.image.memory root.image.size root.assets budget grants.heap grants.data grants.boot
  index, owner
}
