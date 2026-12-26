-- Reads the local branches that Garden made before a project had branches
-- in one history. Each shares an immutable prefix of the project's journal.
-- Slot zero is the descriptor. Slot one is the first divergent publication.
type Descriptor = rec
  magic u64,
  filesystem arr 16 byte,
  id arr 16 byte,
  base int,
  digest std.fs.Digest

global selected Descriptor

-- Only the local branch entry point can select this view. Installed
-- roots and paired owners retain their original mount messages.
type Boot = rec mount Mount, branch arr 16 byte, mode int

global id arr 16 byte
global mode int

const REOPEN int = 0
const BASE int = 1

fn requested -> bool = mode != REOPEN || !blobs.same id (arr 16 byte)

fn main boot rchan Boot = {
  var b = try recv boot
  id = b.branch
  mode = b.mode
  let m = ref b.mount
  let mounted = if requested () then mount m else std.fs.Invalid
  sessions m mounted
}

fn key id arr 16 byte, slot int -> std.fs.Digest = {
  var bytes = arr 32 byte
  store bytes 0 (load u64 "GRDNBRN1" 0)
  store bytes 8 id
  store bytes 24 slot
  sha256 bytes
}

-- Include receipts and every concurrent tip, even when the selected root
-- and its child bindings are unchanged. No separate blob is read here.
fn prefix count int -> std.fs.Status, std.fs.Digest = {
  use std.fs
  var chain = arr 64 byte
  var digest = arr 32 byte
  for i in 1..count + 1 {
    let k = physicalkey i
    let n = recordread k 0 chain[0..0]
    if n == -66 then return fs.Damaged, digest
    if n < 0 then return status (blobs.failure n), digest
    if n < 24 || n > peer.MAX then return fs.Damaged, digest
    let size, hash = recordhash k 0 n
    if size < 0 then return status (blobs.failure size), digest
    if size != n then return fs.Damaged, digest
    store chain 0 digest
    store chain 32 hash
    digest = sha256 chain
  }
  fs.Ok, digest
}

-- Check the descriptor and all its dependencies before replaying any suffix.
fn prepare m ref Mount -> std.fs.Status = {
  use std.fs
  if m.error != MOUNT_PROJECT || membership.journal.current.pinned || journalbase != 0 then return fs.Denied
  if mode < REOPEN || mode > BASE || blobs.same id (arr 16 byte) || blobs.same filesystem (arr 16 byte) then return fs.Invalid
  var bytes = arr 80 byte
  let n = recordread (key id 0) 0 bytes
  if n == -66 then return fs.Missing
  if n < 0 then return status (blobs.failure n)
  if n != bytes.len then return fs.Damaged
  let d = try decode Descriptor bytes
  if d.magic != load u64 "GRDNBRN1" 0 || !blobs.same d.filesystem filesystem || !blobs.same d.id id || d.base < 0 || d.base > GENERATIONS then return fs.Damaged
  let checked, digest = prefix d.base
  if checked != fs.Ok then return checked
  if !blobs.same d.digest digest then return fs.Damaged
  selected = d
  fs.Ok
}
