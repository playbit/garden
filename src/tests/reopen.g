-- python3 tests/reopen.py. Only this test's G first cell receives
-- Instance WRITE. Neither display knows how to open an application.
type Image = rec binary cap Memory, size int

type Catalog = rec memory opt cap Memory, size int
type Machine = rec authority cap Instance, catalog Catalog, gpu wchan sys.gpu.Ask

fn image events rchan std.instance.Boot -> Image = {
  var b = try recv events
  assert b.kind == u32 sys.BootBinary
  let binary = b.memory
  Image { try binary, b.code }
}

fn start m ref Machine, program ref Image, label str, budget int, input T -> int, opt cell = {
  let opened, heap, data = std.instance.spaces m.authority label
  assert opened == 0
  var grants = sys.bootstrap.Grants { heap, data, Some input }
  var empty = Catalog { }
  let slots = std.binary_cache.assets program.binary program.size m.catalog.memory m.catalog.size
  assert slots >= 0
  let index, incarnation, child = std.instance.start m.authority label program.binary program.size (if slots == 0 then ref empty.memory else ref m.catalog.memory) budget grants.heap grants.data grants.argument
  if index >= 0 then {
    var info = arr 256 byte
    assert std.instance.inspect m.authority std.instance.CELLS (u64 index) 0 info == 1
    assert load u32 info 0 == u32 index && load u64 info 32 == incarnation
    assert load u32 info 232 == u32 index && load u64 info 248 == u64 budget
  }
  index, child
}

fn stream m ref Machine -> std.wgpu.Grant = {
  let reply, answer = channel std.wgpu.Grant 1
  try sendraw m.gpu (std.wgpu.mintnote 0) reply
  let g = try recv answer
  assert g.reason == 0
  g
}

const MIB int = 1048576

fn main events rchan std.instance.Boot = {
  use sys.gpu
  var screen = try recv events
  let output = screen.display
  for _ in 0..2 {
    let i = try recv events
    assert i.kind == u32 sys.BootInput
  }
  var assets = try recv events
  assert assets.kind == 23
  var system = try recv events
  let authority = system.instance
  var ring = try recv events
  var port = try recv events
  assert ring.kind == u32 sys.BootGpuRing && port.kind == u32 sys.BootGpu
  let words = try recv events
  assert words.kind == u32 sys.BootWords
  var compositor = image (clone events)
  var workerprogram = image (clone events)
  var padprogram = image (clone events)
  let admin, boots = channel gpu.Boot
  let _ = try spawn prog gpu.main boots
  try send admin gpu.Boot { kind = ring.kind, ring = ring.memory }
  try send admin gpu.Boot { kind = port.kind, flags = 1, port = port.port }
  let requests, input = channel gpu.Ask
  let replies, _ = channel std.wgpu.Note
  try send admin gpu.Boot { kind = u32 sys.BootClient, tx = Some replies, rx = Some input }
  var m = Machine { try authority, Catalog { assets.memory, assets.code }, requests }
  session (ref m) (try output) (ref compositor) (ref workerprogram) (ref padprogram)
}

-- Every attempt has new scene connections. An ended writer can reopen
-- the same label, while a second live writer cannot.
fn openpad m ref Machine, program ref Image, screen wchan std.scene.host.Boot, visit int -> cell = {
  use std.scene.host sketch_demo.viewer
  let down, inbox = channel std.scene.Msg 16
  let out, up = channel host.Up 16
  let report, seen = channel int 1
  let k, child = start m program "notebook" (64 * MIB) pad.Start { viewer.Window { out, inbox }, report }
  assert k >= 0
  try send screen host.Boot { kind = u32 sys.BootClient, cell = u32 k, send = Some down, recv = Some up }
  assert try recv seen == visit
  let _, another = channel std.scene.Msg 16
  let other, _ = channel host.Up 16
  let reply, _ = channel int 1
  let busy, _ = start m program "notebook" (64 * MIB) pad.Start { viewer.Window { other, another }, reply }
  assert busy == -7
  print "reopen: notebook visit " visit ", refused second writer\n"
  try child
}

global previous int

fn counter requests rchan wchan int = {
  var count = 0
  var next = monotime ()
  loop {
    select {
      until next => {
        count = count + 1
        next = monotime () + 2ms
      }
      recv requests reply => try send (try reply) count
    }
  }
}

fn check tick wchan wchan int, p ref std.clipboard.Link = {
  use std.clipboard
  let reply, answer = channel int
  try send tick (clone reply)
  let first = try recv answer
  assert clipboard.paste p 2 0
  let h = clipboard.header (try recv p.inbox)
  assert h.op == clipboard.BEGIN && h.offer != 0
  assert (clipboard.header (try recv p.inbox)).op == clipboard.FORMAT
  assert (clipboard.header (try recv p.inbox)).op == clipboard.PUBLISH
  assert clipboard.emit p { op = clipboard.READ, request = 3, offer = h.offer } ""
  let data = try recv p.inbox
  assert data[0] == clipboard.DATA && std.ap.equal data[clipboard.HEADER..data.len] "shared paper"
  assert (clipboard.header (try recv p.inbox)).op == clipboard.END_DATA
  std.time.sleep 3ms
  try send tick reply
  let last = try recv answer
  assert last > first && first >= previous
  previous = last
  print "reopen: clipboard intact, counter " first " to " last "\n"
}

-- Only Alice and the notebook open on this display. The test
-- queues an ordinary Close action before the second recovery.
-- A held move cannot drag Alice's old pen. Bob's pen is
-- still down. Its next segment reaches both views live.
fn session m ref Machine, output cap Display, compositor ref Image, workerprogram ref Image, padprogram ref Image = {
  use std.scene.host sketch_demo.viewer sys.desktop.root std.gateway
  var book, service = sketch.drawing.start ()
  let tick, requests = channel wchan int
  let _ = try spawn cell counter requests
  let publish, input = channel arr byte 8
  let answer, responses = channel arr byte 8
  let _ = try spawn prog clip.main std.clipboard.Link { answer, input }
  var clipboard = std.clipboard.Link { publish, responses }
  assert std.clipboard.publishtext clipboard 1 "shared paper"
  let done = try recv clipboard.inbox
  assert done[0] == std.clipboard.DONE && done[std.clipboard.HEADER] == std.clipboard.OK
  check (clone tick) clipboard
  var bob, down, up = paper.open (ref book) true
  let launch, startworker = channel host.Boot
  let k, worker = start m workerprogram "bob" (384 * MIB) startworker
  assert k >= 0
  let shows = try memcreate (512 * 512 * 4)
  let reads = clone shows
  let pixels = try map reads
  var streamb = stream m
  try send launch host.Boot { send = Some down, recv = Some up, memory = Some shows, gpusend = streamb.tx, gpurecv = streamb.rx }
  let blank = paper.shown (ref bob) 0 false
  let scene = try memcreate host.TREE_SIZE
  var visit = 0
  let close, actions = channel viewer.Action 1
  var wanted = true
  var latest = blank
  let supply, pending = channel wchan gateway.Boot 1
  root.supervise output scene { _ _ =>
    let give, loans = channel sys.home.Loans
    let tx, rx = channel gateway.Boot
    try send supply tx
    let prep, grants = channel sys.home.Attempt 1
    try send prep sys.home.Attempt { loans, Some rx }
    let slot, owner = start m compositor "display" (384 * MIB) grants
    assert slot >= 0
    root.Started { owner, Some give }
  } { owner first =>
    visit = visit + 1
    let tx = try recv pending
    let control, boot = channel host.Boot 16
    let ready, shown = channel host.Boot 1
    try send tx gateway.Boot { control = Some boot, ready = Some ready }
    var gpu = stream m
    try send control host.Boot { kind = u32 sys.BootGpuCell, gpusend = gpu.tx, gpurecv = gpu.rx }
    select {
      recv actions command => {
        assert try command == viewer.Close
        wanted = false
      }
      default => { }
    }
    let alice = reopen book (clone control) wanted (if first then 0 else 4) latest
    let notebook = openpad m padprogram (clone control) visit
    let _ = try recv shown
    check (clone tick) clipboard
    if let v = alice then {
      var a = v
      if first then {
        let name = paper.stroke (ref a) 64 128 2
        let _ = paper.shown (ref bob) 1 false
        assert std.scene.samename name (paper.shown (ref bob) 2 false)
      } else {
        print "reopen: Alice presented the whole drawing with a fresh pen\n"
        paper.move (ref a) 300 128
        paper.move (ref bob) 392 256
        let name = paper.shown (ref bob) 5 true
        assert std.scene.samename name (paper.shown (ref a) 5 false)
      }
      try send tx gateway.Boot { code = 1 }
      assert try await owner == std.cell.FAULTED
      assert try await a.child == 0
      assert try await notebook == 0
      check (clone tick) clipboard
      let before = sha256 pixels
      latest = paper.stroke (ref bob) 192 (f32 visit * 128 + 128) (if first then 4 else 7)
      let after = sha256 pixels
      assert !std.scene.samename before after
      let hex = wgpu_test.hex after
      print "reopen: Bob presented during outage " visit " " hex[0..64] "\n"
      if !first then try send close viewer.Close
      std.cell.FAULTED
    } else {
      assert visit == 3
      try send tx gateway.Boot { }
      assert try await owner == 0
      assert try await notebook == 0
      0
    }
  }
  assert visit == 3
  select {
    await worker _ => panic "Bob's screen ended"
    await bob.child _ => panic "Bob's view ended"
    await service _ => panic "the drawing ended"
    default => { }
  }
  print "reopen: ok\n"
}

fn reopen book ref sketch.drawing.Book, control wchan std.scene.host.Boot, wanted bool, lines int, latest arr 32 byte -> opt paper.View = {
  if !wanted then return None
  var view, left, right = paper.open book false
  try send control std.scene.host.Boot { kind = u32 sys.BootClient, cell = 0x80000000, send = Some left, recv = Some right }
  let name = paper.shown (ref view) lines false
  assert std.scene.samename name latest
  Some view
}
