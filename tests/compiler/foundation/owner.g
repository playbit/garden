-- Only the first boot gets a catalog. Subsequent boots must use
-- the stored records, including the edited root and the trial compiler.
persist sources buffer byte
persist candidate buffer byte
persist edited buffer byte
persist broken buffer byte

type Image = rec binary cap Memory, size int
type Assets = rec memory opt cap Memory

fn image bytes str -> Image = {
  let mem = try memcreate ((bytes.len + 4095) / 4096 * 4096)
  {
    let dst = try map mem
    std.blit dst[0..bytes.len] bytes
  }
  Image { clone mem, bytes.len }
}

fn start authority ref cap Instance, program ref Image, label str, input T -> cell = {
  let opened, heap, data = std.instance.spaces authority label
  assert opened == 0
  var grants = sys.bootstrap.Grants { heap, data, Some input }
  var empty = Assets { }
  let budget = (if sys.compiler.lex.same label "compiler" then 1024 else 64) * 1048576
  let index, _, child = std.instance.start authority label program.binary program.size empty.memory budget grants.heap grants.data grants.argument
  assert index >= 0
  try child
}

-- One entry per frozen job in the public asset catalog.
fn request index int -> str = {
  let data = sources[0..sources.len]
  let count = int (load u64 data 8)
  assert count == 5 && index >= 0 && index < count
  var pos = 16 + 40 * count
  for i in 0..index { pos = pos + int (load u64 data (16 + 40 * i)) }
  let n = int (load u64 data (16 + 40 * index))
  data[pos..pos + n]
}

-- Edit the one definition in the root group. Its length and edges
-- stay fixed. Rehash the text and group, keeping the initial job intact.
fn edit = {
  use sys.compiler.snapshot
  for b in request 3 { push edited b }
  let end = 40 + int (load u32 edited 36)
  var s = snapshot.create snapshot.SPACES 0
  assert (snapshot.read s edited[40..end] edited[4..36] "").len == 0
  let d = s.definitions[s.root]
  let text = s.objects[d.text]
  let group = s.objects[d.group]
  var matches = 0
  for i in 40 + text.start..40 + text.end - 5 {
    if sys.compiler.lex.same edited[i..i + 6] "before" then {
      std.blit edited[i..i + 6] "edited"
      matches = matches + 1
    }
  }
  assert matches == 1
  let body = sha256 edited[40 + text.start..40 + text.end]
  std.blit edited[41 + d.end..73 + d.end] body
  let revision = sha256 edited[40 + group.start..40 + group.end]
  std.blit edited[4..36] revision
  commit edited
}

fn report name str, bytes str = {
  let hash = sha256 bytes
  var text = arr 64 byte
  let digits = "0123456789abcdef"
  for i in 0..32 {
    text[i * 2] = digits[int hash[i] / 16]
    text[i * 2 + 1] = digits[int hash[i] % 16]
  }
  print "local " name " " bytes.len " " text[0..64] "\n"
}

fn build authority ref cap Instance, compiler ref Image, index int, name str -> Image = {
  let input = if index == 3 && edited.len != 0 then image edited[0..edited.len] else image (request index)
  compile authority compiler input name
}

fn compile authority ref cap Instance, compiler ref Image, input Image, name str -> Image = {
  let tx, rx = channel arr byte 2
  let child = start authority compiler "compiler" builder.Job { clone input.binary, input.size, tx }
  var stream = tests.direct_link.Input { rx = rx }
  var header = arr 4 byte
  tests.direct_link.read stream header
  assert load u32 header 0 == 0
  tests.direct_link.read stream header
  let n = int (load u32 header 0)
  assert n > 0 && n <= sys.compiler.linker.PROGRAM_MAX
  let mem = try memcreate ((n + 4095) / 4096 * 4096)
  {
    let dst = try map mem
    tests.direct_link.read stream dst[0..n]
    report name dst[0..n]
  }
  assert try await child == 0
  Image { clone mem, n }
}

fn main events rchan std.instance.Boot = {
  for _ in 0..3 { let _ = try recv events }
  var system = try recv events
  let install = system.kind == 23
  if install then {
    let gift = system.memory
    let memory = try gift
    let data = map slice byte memory
    assert sources.len == 0
    for b in data[0..system.code] { push sources b }
    commit sources
    system = try recv events
  }
  assert system.kind == u32 sys.BootSystem
  let grant = system.instance
  var authority = try grant
  let words = try recv events
  assert words.kind == u32 sys.BootWords
  let trial = words.code == 0
  if trial && broken.len != 0 then {
    var rejected = image broken[0..broken.len]
    let input = image (request 0)
    let tx, _ = channel arr byte 2
    let child = start authority rejected "compiler" builder.Job { clone input.binary, input.size, tx }
    assert try await child == 42
    print "local compiler failed before returning bytes\n"
    return
  }
  var compiler = if trial then image candidate[0..candidate.len] else {
    var binary = try recv events
    assert binary.kind == u32 sys.BootBinary
    let seed = binary.memory
    Image { try seed, binary.code }
  }
  let rebuilt = build authority compiler 0 "compiler"
  let data = map slice byte rebuilt.binary
  if install then {
    for b in data[0..rebuilt.size] { push candidate b }
    commit candidate
  }
  assert sys.compiler.lex.same candidate[0..candidate.len] data[0..rebuilt.size]
  var next = image data[0..rebuilt.size]
  let _ = build authority next 1 "runtime"
  let _ = build authority next 2 "bootstrap"
  if trial then edit ()
  var root = build authority next 3 "system"
  let reply, ready = channel int 1
  let child = start authority root "#system" reply
  let visit = try recv ready
  assert try await child == 0
  print "local ready " visit "\n"
  if trial then {
    let bad = build authority next 4 "broken"
    let bytes = map slice byte bad.binary
    for b in bytes[0..bad.size] { push broken b }
    commit broken
  }
}
