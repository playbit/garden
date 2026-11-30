-- A single archive containing every pre-resolver layout.
fn append generation int, bytes str = {
  assert recordstage bytes.len == 0
  assert recordwrite 0 bytes == 0
  assert recordfinish (sys.fs.key generation) > 0
}

-- A pinned body birth in the old v5 layout, published under scope.
fn main = {
  use sys.fs.blobs sys.fs
  let admin, boot = endpoint fs.Mount
  var m = try recv boot
  if let archive = m.archive then {
    assert recordmount archive == 0
  } else panic "missing fixture archive"
  assert blobs.begin 3 == blobs.Ok
  assert blobs.append "abc" == blobs.Ok
  let sealed = blobs.seal 1 2
  assert sealed.status == blobs.Ok
  var wire = arr 174 byte
  store wire 0 (load u64 "GRDNFIL1" 0)
  store wire 8 (u64 17)
  store wire 16 (u64 42)
  store wire 24 m.filesystem
  store wire 40 (int 313)
  store wire 48 (u64 11)
  store wire 56 (u64 12)
  store wire 64 (u64 1)
  store wire 72 sealed.pin.id
  store wire 104 sealed.pin.descriptor
  for i in 0..6 { wire[168 + i] = "legacy"[i] }
  append 1 wire
  var next = arr 270 byte
  for i in 0..168 { next[i] = wire[i] }
  store next 0 (load u64 "GRDNFIL2" 0)
  store next 16 (u64 102)
  store next 40 (int 315)
  store next 64 (u64 2)
  store next 168 (int 1)
  store next 176 (int 314)
  for i in 0..10 { next[184 + i] = "scope/item"[i] }
  append 2 next[0..194]
  store next 0 (load u64 "GRDNFIL3" 0)
  store next 16 (u64 103)
  store next 64 (u64 3)
  store next 168 (int 314)
  store next 176 (int 0)
  store next 184 (int 314)
  for i in 0..4 { next[192 + i] = "item"[i] }
  append 3 next[0..196]
  store next 0 (load u64 "GRDNFIL4" 0)
  store next 16 (u64 104)
  store next 64 (u64 4)
  store next 72 (int 314)
  store next 80 (int 314)
  store next 88 (int 0)
  next[96] = 98
  append 4 next[0..97]
  for i in 72..168 { next[i] = wire[i] }
  for i in 168..next.len { next[i] = 0 }
  store next 0 (load u64 "GRDNFIL5" 0)
  store next 16 (u64 105)
  store next 64 (u64 5)
  store next 184 (int 314)
  store next 192 (u64 2)
  store next 224 (int 4)
  for i in 0..4 { next[232 + i] = "note"[i] }
  append 5 next[0..236]
  for i in 40..next.len { next[i] = 0 }
  store next 0 (load u64 "GRDNFIL6" 0)
  store next 16 (u64 106)
  store next 40 (u64 11)
  store next 48 (u64 12)
  store next 56 (u64 6)
  store next 64 (int 314)
  store next 72 (int 314)
  store next 80 (int 1)
  store next 88 (int 316)
  store next 104 (int (-1))
  store next 112 (int 316)
  store next 144 sealed.pin.id
  store next 176 sealed.pin.descriptor
  store next 240 (u16 4)
  store next 242 (u16 4)
  for i in 0..8 { next[244 + i] = "copynote"[i] }
  append 6 next[0..252]
  var held = arr 236 byte
  for i in 0..168 { held[i] = wire[i] }
  store held 0 (load u64 "GRDNFSP1" 0)
  store held 16 (u64 107)
  store held 40 (int 317)
  store held 64 (u64 7)
  store held 168 (int 314)
  store held 176 (int 317)
  store held 184 (int 314)
  store held 192 (u64 1)
  for i in 0..4 { held[232 + i] = "held"[i] }
  append 7 held
  fs.run m std.fs.Ok
}
