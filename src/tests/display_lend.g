-- ./run.sh incognito=1 first=0 frames=3 _build/tests/display_lend.g.bin
-- run: display_lend: ok
-- The first cell owns the Display. The second of three owners faults
-- with both mappings live. The next owner continues the same scene.

type Grant = rec display opt cap Display, scene cap Memory

-- Draw one more bar on each start. The scene lives in the lent page.
fn paint pixels view byte, mode std.scene.host.Mode, bars int = {
  let w = int mode.w
  let h = int mode.h
  for y in 0..h {
    for x in 0..w {
      let col = x * 5 / w
      let lit = col >= 1 && col <= bars && x * 5 % w < w * 3 / 4 && y >= h / 3 && y < h * 2 / 3
      let i = y * int mode.pitch + x * 4
      pixels[i] = if lit then 189 else 46
      pixels[i + 1] = if lit then 220 else 32
      pixels[i + 2] = if lit then 87 else 22
      pixels[i + 3] = 255
    }
  }
}

fn owner inbox rchan Grant, report wchan int, gate rchan int, probe wchan cap Display = {
  var grant = try recv inbox
  let device = grant.display
  let d = try device
  assert !send probe (lend d)
  await d
  {
    let scene = try map u32 grant.scene
    let mode = try std.display.info std.scene.host.Mode d
    assert mode.frame == u64 scene[0]
    let slot = int scene[0] % 2
    scene[0] = scene[0] + 1
    let pixels = try std.display.map d slot
    paint pixels mode (int scene[0])
    let frames = std.display.frames std.scene.host.Shown
    let frame = try std.display.present d slot
    assert (try recv frames).frame == u64 frame
    try send report frame
    if frame == 2 then panic "display_lend: deliberate fault\n"
  }
  drop d
  drop grant
  assert try recv gate == 1
}

fn supervise d cap Display = {
  let scene = try memcreate 4096
  let refused, closed = channel Grant
  drop closed
  assert !send refused Grant { Some (lend d), lend scene }
  await d
  await scene
  for frame in 1..4 {
    let tx, rx = channel Grant
    let report, shown = channel int
    let release, gate = channel int
    let probe, back = channel cap Display 1
    let child = try spawn cell owner rx report gate probe
    try send tx Grant { Some (lend d), lend scene }
    assert try recv shown == frame
    if frame == 2 then {
      assert try await child == std.cell.FAULTED
      await scene
      await d
    } else {
      await d
      await scene
      try send release 1
      assert try await child == 0
    }
    if let _ = recv back then panic "borrower forwarded Display"
    assert (try std.display.info std.scene.host.Mode d).frame == u64 frame
    assert (try map u32 scene)[0] == u32 frame
  }
}

-- Cancel an unaccepted two-loan rendezvous, then reuse both handles.
fn pending d cap Display, tx wchan Grant, back wchan cap Display = {
  let scene = try memcreate 4096
  assert !send tx Grant { Some (lend d), lend scene }
  await scene
  await d
  assert (try map scene).len == 4096
  try send back d
}

fn main boot rchan std.scene.host.Boot = {
  var grant = try recv boot
  assert grant.kind == u32 sys.BootDisplay
  let device = grant.display
  let tx, rx = channel Grant
  let back, returned = channel cap Display 1
  let offer = spawn coro pending (try device) tx back
  yield ()
  drop offer
  if let _ = recv rx then panic "withdrawn Display reached a borrower"
  supervise (try recv returned)
  print "display_lend: ok\n"
}
