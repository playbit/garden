-- What sleeping waits cost a writer, and how long a wake takes. Blocks of
-- saves alternate, in turned order, between no waiting session and every other one asleep on
-- a file that is not saved. Each save then compares as many revisions more.
-- It ends with every wait asleep. Bedrock then stops the instance as
-- deadlocked, which it does only when no cell has a message or timer due.
--   python3 -B tests/fs-wait.py --measure

const SAMPLES int = 64
const BLOCKS int = 7
const WAKES int = BLOCKS * fs_wait.OTHERS

fn us ticks int -> int = ticks * 1000000 / cpuHz ()

fn sorted v view int = {
  for i in 1..v.len {
    var j = i
    while j > 0 && v[j - 1] > v[j] {
      let t = v[j]
      v[j] = v[j - 1]
      v[j - 1] = t
      j = j - 1
    }
  }
}

fn report label str, v view int = {
  sorted v
  print "fs_wait_bench: " label " " (us v[v.len / 2]) " us (" (us v[v.len / 10]) " to " (us v[v.len * 9 / 10]) ")\n"
}

fn waiting grant std.fs.Session, info std.fs.FileInfo, woke wchan int -> std.fs.Status = {
  var s = grant
  let status = std.fs.wait s (fs_aliases.reference info) info.revision
  let _ = send woke (cpuTicks ())
  status
}

fn main tx wchan std.fs.Attach = {
  use std.fs
  var root = fs.Root { tx }
  var s = fs_client.connected (ref root)
  var quiet = fs_client.save (ref s) "quiet" "quiet" 1
  fs_client.save (ref s) "busy" "busy" 2
  var serial = u64 3
  var wakes = arr WAKES int
  for block in 0..BLOCKS {
    var alone = arr SAMPLES int
    var beside = arr SAMPLES int
    var tasks = arr fs_wait.OTHERS opt task fs.Status
    let woke, times = channel int fs_wait.OTHERS
    for side in 0..2 {
      let asleep = (side + block) % 2 == 1
      if asleep then {
        for i in 0..tasks.len {
          tasks[i] = Some (spawn coro waiting (fs_wait.reading (ref root) quiet.file) quiet (clone woke))
        }
        yield ()
      }
      for i in 0..SAMPLES {
        let f = fs_client.opened (ref s) "busy" fs.WRITE (fs.any ())
        fs_client.put (ref s) f 0 "busy"
        let start = cpuTicks ()
        fs_client.closeok (ref s) f 0 serial
        let took = cpuTicks () - start
        serial = serial + 1
        if asleep then beside[i] = took else alone[i] = took
      }
      if !asleep then continue
      let f = fs_client.opened (ref s) "quiet" fs.WRITE (fs.any ())
      fs_client.put (ref s) f 0 "quiet"
      quiet = fs_client.closeok (ref s) f 0 serial
      let start = cpuTicks ()
      serial = serial + 1
      for i in 0..tasks.len {
        wakes[block * fs_wait.OTHERS + i] = try recv times - start
        if let task = tasks[i] then { assert try await task == fs.Ok }
      }
    }
    report "close with no waiter" alone[0..alone.len]
    report "close beside every other session asleep" beside[0..beside.len]
  }
  report "writer's reply to a woken reader" wakes[0..wakes.len]
  var sleepers = arr fs_wait.OTHERS opt task fs.Status
  let woke, _ = channel int fs_wait.OTHERS
  for i in 0..sleepers.len {
    sleepers[i] = Some (spawn coro waiting (fs_wait.reading (ref root) quiet.file) quiet (clone woke))
  }
  yield ()
  print "fs_wait_bench: " sleepers.len " waits asleep\n"
  if let task = sleepers[0] then { let _ = try await task }
}
