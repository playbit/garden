-- A source slot carries the code hash and the digest of its staged executable.
-- The starter supplies the structural hash of the endpoint it intends to use.
type Program = rec code arr 32 byte, digest arr 32 byte

-- Bedrock has checked the binding and both inline images. Only the
-- first cell holds the boot Space. Read through programs[0] of the
-- selected sys_boot_slot. Copy only the prefix from the snapshot.
fn root slots ref cap Space, index u32 -> opt Program = {
  var header = arr 320 byte
  if index >= 3 || std.space.read slots (int index) header != 3 then return None
  if load u32 header 8 != 3 || load u32 header 12 != 1 then return None
  let count = load u32 header 136
  if count == 0 || count > 16 then return None
  decode Program header[256..320]
}

type Image = rec memory cap Memory, size int

-- Match struct sys_program in cell/sys.h. Read at the exact end of the
-- hashed image, before the padding of the final Memory page.
type Trailer = rec
  magic arr 8 byte,
  code arr 32 byte,
  boot arr 32 byte,
  named u32,
  word arr 64 byte

fn read program Program, boot arr 32 byte -> opt Image = {
  let size, result = std.binary_cache.read program.digest
  var bytes = arr 140 byte
  if let memory = result then {
    if size < bytes.len || !memread memory (size - bytes.len) bytes then return None
    let trailer = try decode Trailer bytes
    for i in 0..8 { if trailer.magic[i] != "GRNPRG1\0"[i] then return None }
    for i in 0..32 {
      if trailer.code[i] != program.code[i] || trailer.boot[i] != boot[i] then return None
    }
    if trailer.named > 1 || trailer.word[63] != 0 then return None
    return Some Image { memory, size }
  }
  return None
}
