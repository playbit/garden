-- Only this driver has a host peer. Each group starts fresh cells.
fn launch service opt wchan trial.Request -> cell, wchan trial.Request = {
  let tx, jobs = channel trial.Request
  let ready, started = channel int
  let child = try spawn prog trial.main trial.Boot { jobs, ready, service }
  assert try recv started == cpuHz ()
  return child, tx
}

fn report tx wchan arr byte, result trial.Result = {
  let data = map slice byte result.memory
  var header = arr 32 byte
  store header 0 (u32 result.status)
  store header 4 (u32 result.size)
  store header 8 result.ticks
  store header 16 result.begin
  store header 24 result.end
  try send tx (copy header[0..header.len])
  compiler.sendbytes tx data[0..result.size]
}

fn run stream ref direct_link.Input, tx wchan arr byte, a wchan trial.Request, b wchan trial.Request, count int, start int = {
  var header = arr 16 byte
  store header 0 (cpuHz ())
  store header 8 (cpuTicks () - start)
  try send tx (copy header[0..header.len])
  loop {
    direct_link.read stream header[0..4]
    let size = int (load u32 header 0)
    if size == 0 then return
    assert size <= 8193
    var bytes = arr 8192 byte
    direct_link.read stream bytes[0..size - 1]
    let input = trial.freeze bytes[0..size - 1]
    let first, r1 = channel trial.Result
    let second, r2 = channel trial.Result
    -- Short rendezvous outside both intervals. Record actual overlap.
    let when = if count == 2 then cpuTicks () + cpuHz () / 2000 else 0
    try send a trial.Request { clone input, size - 1, when, first }
    if count == 2 then try send b trial.Request { input, size - 1, when, second }
    report (clone tx) (try recv r1)
    if count == 2 then report (clone tx) (try recv r2)
  }
}

fn pair service opt wchan trial.Request -> cell, wchan trial.Request, cell, wchan trial.Request = {
  if let checker = service then {
    let child, a = launch (Some (clone checker))
    let next, b = launch (Some checker)
    return child, a, next, b
  }
  let child, a = launch None
  let next, b = launch None
  return child, a, next, b
}

fn clients stream ref direct_link.Input, tx wchan arr byte, count int, service opt wchan trial.Request, start int = {
  if count == 1 then {
    let child, a = launch service
    run stream tx (clone a) a 1 start
    assert try await child == 0
  } else {
    assert count == 2
    let child, a, next, b = pair service
    run stream tx a b 2 start
    assert try await child == 0
    assert try await next == 0
  }
}

fn main port cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte port
  var stream = direct_link.Input { rx = rx }
  try send tx (copy "R")
  var header = arr 4 byte
  loop {
    direct_link.read stream header
    let count = int (load u32 header 0)
    if count == 0 then break
    let start = cpuTicks ()
    clients stream (clone tx) count None start
    try send tx (copy "D")
  }
  print "compiler: done\n"
}
