-- The other side of tests/source-resource.py's interrupted editor save.
-- The writer sends SYNC_SAVE then drops its endpoints without reading CLOSE.
const GREEN str = "@fragment fn fs(@builtin(position) p:vec4f)->@location(0) vec4f{return vec4f(0,fract(p.y/64),0,1);}\n"

fn publish root ref std.fs.Root = {
  use std.fs
  var writer = fsclient.connected root
  let f = fsclient.opened (ref writer) "day.wgsl" fs.WRITE (fs.any ())
  fsclient.put (ref writer) f 0 GREEN
  let held = writer.tx
  let tx = try held
  try send tx fs.Request { op = fs.CLOSE, file = f, mode = fs.SYNC_SAVE, request = fsclient.id 101 }
}

-- Source has durably finished B and explicitly abandoned a later save.
fn main = {
  use std.fs sys.fs.blobs
  let tx, unused = endpoint fs.Attach
  var root = fs.Root { tx }
  var session = fsclient.connected (ref root)
  let s = ref session
  let req = fsclient.id 101
  if (fs.recover s req).status == fs.Missing then {
    let old = fsmoves.reader s "day.wgsl"
    let stale = fsclient.opened s "day.wgsl" fs.WRITE old.info.revision
    fsclient.put s stale 0 "// failed\n"
    let meta = fsclient.opened s "day.wgsl" fs.EDIT_INFO old.info.revision
    assert (fs.setinfo s meta (fsaliases.kind "shader")).status == fs.Ok
    let changed = fsclient.closeok s meta fs.SYNC 99
    assert fsmoves.samebody changed old.info
    assert (fs.close s stale fs.SYNC_SAVE (fsclient.id 100)).status == fs.Conflict
    assert (fs.recover s (fsclient.id 100)).status == fs.Missing
    assert fsmoves.samebody (fsmoves.reader s "day.wgsl").info old.info
    publish (ref root)
    var receipt = fs.recover s req
    while receipt.status == fs.Missing { receipt = fs.recover s req }
    let day = fsmoves.reader s "day.wgsl"
    assert receipt.status == fs.Ok && fsmoves.samebody receipt.info day.info
    assert load int receipt.info.descriptor 8 == GREEN.len
    assert blobs.same receipt.info.descriptor[32..64] (sha256 GREEN)
    let later = fsclient.save s "day.wgsl" "// newer body" 98
    assert later.file == day.info.file && !blobs.same later.blob day.info.blob
    let parent = fs.lookup s 1
    assert (fs.move s day parent "renamed" 0 (fsclient.id 102)).status == fs.Ok
    let renamed = fsmoves.reader s "renamed"
    assert renamed.info.file == receipt.info.file
    assert (fs.delete s renamed.file (fsclient.id 103)).status == fs.Ok
    let replacement = fsclient.save s "day.wgsl" "// replacement\n" 104
    assert replacement.file != receipt.info.file
    assert fsmoves.samebody (fs.recover s req).info receipt.info
    let night = fsmoves.reader s "night.wgsl"
    assert (fs.move s night parent "moved-night.wgsl" 0 (fsclient.id 130)).status == fs.Ok
    let reused = fsclient.save s "night.wgsl" "// other file" 131
    assert reused.file != night.info.file
    let unretained = fsclient.save s "aaa.wgsl" "not retained" 96
    let shared = fsclient.save s "alias-target" "before" 115
    let one = fsaliases.metadata s "alias-one" (fs.WRITE + fs.EXCLUSIVE) (fsaliases.target shared) 116
    let two = fsaliases.metadata s "alias-two" (fs.WRITE + fs.EXCLUSIVE) (fsaliases.target shared) 117
    print "fs: close reply discarded, name reused\n"
  } else {
    let unretained = fs.recover s (fsclient.id 96)
    assert unretained.status == fs.Ok
    let file = fsmoves.reader s "aaa.wgsl"
    assert (fs.delete s file.file (fsclient.id 113)).status == fs.Ok
    var probe = fs.Request { op = fs.RETAINED_MAP, offset = unretained.info.file, filesystem = unretained.info.filesystem }
    for i in 0..32 { probe.data[i] = unretained.info.blob[i] }
    var missing = fs.call s probe
    assert missing.status == fs.Missing
    let b = fs.recover s req
    assert b.status == fs.Ok
    var released = fs.call s fs.Request { op = fs.VERIFY_SAVE, request = req }
    assert released.status == fs.Missing
    let pending = fsclient.id 111
    let abandoned = fs.recover s pending
    assert abandoned.status == fs.Ok
    var gone = fs.call s fs.Request { op = fs.VERIFY_SAVE, request = pending }
    assert gone.status == fs.Missing
    var mapping = fs.Request { op = fs.RETAINED_MAP, offset = abandoned.info.file, filesystem = abandoned.info.filesystem }
    for i in 0..32 { mapping.data[i] = abandoned.info.blob[i] }
    var absent = fs.call s mapping
    assert absent.status == fs.Missing
    var selected = fs.Request { op = fs.RETAINED_MAP, offset = b.info.file, filesystem = b.info.filesystem }
    for i in 0..32 { selected.data[i] = b.info.blob[i] }
    var reply = fs.call s selected
    assert reply.status == fs.Ok
    let held = reply.memory
    let mem = try held
    let bytes = try map mem
    assert blobs.same bytes[0..GREEN.len] GREEN
    fsclient.body s "alias-target" "shared bytes"
    fsclient.body s "moved-night.wgsl" "// abandoned\n"
    fsclient.body s "night.wgsl" "// other file"
    print "fs: released request pins, retained committed bytes\n"
  }
}
