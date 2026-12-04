-- The relay sees a version, a random object salt and a length. The caller's
-- filesystem, epoch and private record kind enter the authenticated context.
type Kind = enum#byte Transition#1 | Roster#2 | Group#3

const CHUNK int = 32768
const MAX int = STATEMENT + SIG + GROUP_BODY_MAX
const HEADER int = 44
const WIRE_MAX int = MAX + HEADER + 16 * ((MAX + CHUNK - 1) / CHUNK)

fn usage kind Kind -> std.vault.FsUse = if kind == Group then std.vault.GroupKey else std.vault.PolicyKey

fn frame working str, fsid arr 16 byte, epoch std.fs.Digest, kind Kind, header str, input str, opening bool, out ref buffer byte -> bool = {
  use std.quic.crypto
  if header.len != HEADER || working.len != 32 || !blobs.same header[0..8] "GRDNBOX1" then return false
  let size = int (load u32 header 40)
  if size <= 0 || size > MAX then return false
  let count = (size + CHUNK - 1) / CHUNK
  if input.len != (if opening then size + 16 * count else size) then return false
  var context = buffer byte
  append context "garden.fs.object.v1"
  append context fsid
  append context epoch
  append context (encode kind)
  append context header
  let rounds = std.ap.crypto.schedule (crypto.hmac working context)
  let iv = arr 12 byte
  var result = buffer byte
  if !opening then append result header
  for i in 0..count {
    let start = i * CHUNK
    let length = if size - start > CHUNK then CHUNK else size - start
    var part = buffer byte
    if opening then {
      let offset = start + 16 * i
      append part input[offset..offset + length + 16]
      if !crypto.gcmopen rounds iv (u64 i) context part then return false
      append result part[0..length]
    } else {
      append part input[start..start + length]
      append part (arr 16 byte)
      if !crypto.gcmseal rounds iv (u64 i) context part then return false
      append result part
    }
  }
  out = result
  true
}

fn seal vault ref std.vault.Link, epochname str, fsid arr 16 byte, epoch std.fs.Digest, kind Kind, plain str, ciphertext ref buffer byte -> std.vault.Status = {
  if plain.len < 1 || plain.len > MAX then return std.vault.Invalid
  let status, working = std.vault.fsworking vault epochname (usage kind)
  if status != std.vault.Ok then return status
  sealkey working fsid epoch kind plain ciphertext
}

fn sealkey working std.fs.Digest, fsid arr 16 byte, epoch std.fs.Digest, kind Kind, plain str, ciphertext ref buffer byte -> std.vault.Status = {
  if plain.len < 1 || plain.len > MAX then return std.vault.Invalid
  var header = arr HEADER byte
  store header 0 (load u64 "GRDNBOX1" 0)
  if !randombytes header[8..40] then return std.vault.Invalid
  store header 40 (u32 plain.len)
  if frame working fsid epoch kind header plain false ciphertext then std.vault.Ok else std.vault.Invalid
}

fn open vault ref std.vault.Link, epochname str, fsid arr 16 byte, epoch std.fs.Digest, kind Kind, ciphertext str, plain ref buffer byte -> std.vault.Status = {
  if ciphertext.len < HEADER + 17 || ciphertext.len > WIRE_MAX || !blobs.same ciphertext[0..8] "GRDNBOX1" then return std.vault.Invalid
  let status, working = std.vault.fsworking vault epochname (usage kind)
  if status != std.vault.Ok then return status
  if frame working fsid epoch kind ciphertext[0..HEADER] ciphertext[HEADER..ciphertext.len] true plain then std.vault.Ok else std.vault.Invalid
}
