-- How long a project with SAVES earlier saves takes to open. The first boot
-- makes the saves. The service answers a session only once it has mounted.
--   python3 -B tests/record-lookup.py
const SAVES int = 500

fn us ticks int -> int = ticks * 1000000 / cpuHz ()

fn name i int -> buffer byte = {
  var out = buffer byte
  push out 102
  push out (byte (48 + i / 10))
  push out (byte (48 + i % 10))
  out
}

fn main tx wchan std.fs.Attach = {
  let start = cpuTicks ()
  var root = std.fs.Root { tx }
  var s = fs_client.connected (ref root)
  let mounted = us (cpuTicks () - start)
  if (std.fs.recover (ref s) (fs_client.id 1)).status == std.fs.Ok then {
    assert (std.fs.recover (ref s) (fs_client.id (u64 SAVES))).status == std.fs.Ok
    print "record_project: opened " SAVES " saves in " mounted " us\n"
    return
  }
  let first = cpuTicks ()
  for i in 0..SAVES { fs_client.save (ref s) (name (i % 32)) "sixty-four bytes of a file, the same ones for each of the saves." (u64 (i + 1)) }
  print "record_project: made " SAVES " saves, " (us (cpuTicks () - first) / SAVES) " us each\n"
}
