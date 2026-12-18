-- Bedrock has checked the two inline owners. Open the same immutable
-- selection as C init and keep this exact header for confirmation.
type Startup = rec ready wchan int

type Catalog = rec memory opt cap Memory, size int
type Choice = rec entry opt cap prog Startup

fn selected slots ref cap Space, index u32 -> opt arr 1280 byte = {
  var header = arr 1280 byte
  if index >= 3 || std.space.read slots (int index) header != 3 then return None
  Some header
}

fn install authority ref cap Instance, header str, supplied Catalog -> opt cap prog Startup = {
  var assets = supplied
  var choice = Choice { }
  if std.instance.open_boot authority header assets.memory assets.size choice.entry < 0 then return None
  choice.entry
}

type Grants T = rec heap opt cap Space, data opt cap Space, argument opt T

fn start authority ref cap Instance, root ref cap prog Startup, budget int, argument Startup -> int, opt cell = {
  let opened, heap, data = std.instance.spaces authority "#system"
  if opened < 0 then return opened, None
  var grants = Grants { heap, data, Some argument }
  let index, _, owner = std.instance.start_program authority "#system" root budget grants.heap grants.data grants.argument
  index, owner
}

fn equal a arr 32 byte, b arr 32 byte -> bool = {
  for i in 0..32 { if a[i] != b[i] then return false }
  true
}

const BLOCK int = 2097152

global pair arr 4194304 byte

-- The first cell keeps the sole boot writer. Compare the running
-- binding with current again before changing either slot. On refusal
-- exit with the writer so any uncommitted changes die with it.
fn confirm slots ref cap Space, running arr 32 byte -> bool = {
  if std.space.read slots 0 pair[0..BLOCK] != 3 then return false
  if !equal running (sha256 pair[0..1280]) then return false
  store pair 16 (u32 0)
  std.blit pair[BLOCK..pair.len] pair[0..BLOCK]
  std.space.write slots 0 pair >= 0
}

-- Completion can arrive before a queued reply. Poll once more after
-- teardown, without waiting for a writer handed to another cell.
fn supervise slots ref cap Space, promote bool, running arr 32 byte, replies rchan int, system cell = {
  var ended = false
  var status = 0
  let reply = select {
    recv replies message => message
    await system code => {
      ended = true
      status = try code
      select {
        recv replies message => message
        default => None
      }
    }
  }
  if let ready = reply then {
    if ready != 1 then exit 1
  } else {
    print "bootstrap: no readiness\n"
    exit 1
  }
  if promote then {
    if !confirm slots running then {
      print "bootstrap: confirmation failed\n"
      exit 1
    }
    print "bootstrap: current copied to good\n"
  }
  print "bootstrap: G root ready\n"
  if !ended then status = try await system
  if status != 0 then exit 1
}

fn main events rchan std.instance.Boot = {
  var catalog = Catalog { }
  var grants = std.instance.Boot { }
  var words = std.instance.Boot { }
  for _ in 0..16 {
    var grant = try recv events
    if grant.kind == 23 then catalog = Catalog { grant.memory, grant.code } else if grant.kind == 7 then grants = grant else if grant.kind == 11 then {
      words = grant
      break
    }
  }
  assert words.flags & 1 != 0 && words.code == 0
  if words.flags & 8 != 0 then panic "bootstrap: no retained build"
  var slots = if let h = words.space then h else panic "missing boot Space"
  var authority = if let h = grants.instance then h else panic "missing Instance"
  let header = try selected slots words.index
  var root = try install authority header[0..header.len] catalog
  drop events
  let ready, replies = channel int 1
  let _, owner = start authority root (64 * 1024 * 1024) Startup { ready }
  drop root
  supervise slots (words.index == 0 && words.flags & 4 != 0) (sha256 header) replies (try owner)
}
