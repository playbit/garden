-- Source hands one immutable request to a fresh cell. The only reply
-- is a diagnostic or the exact length and a clone of the image that the
-- receiver can read and pass on, not write.
type Job = rec input cap Memory, reply wchan arr byte

type Request = rec
  root str,
  additional str,
  records str,
  target input.Target,
  runtime bool,
  writer opt bool,
  objects str,
  page str,
  addresses str,
  digest str

type Image = rec
  size int,
  entry int,
  end int,
  oversized bool

fn descriptor data str -> input.Target = input.Target { int (load u32 data 0), int (load u32 data 4), int (load u32 data 8), int (load u32 data 12), data[16..34] }

-- Read the original records in place. Each enum variant also needs
-- a slot in the name table.
fn read s ref snapshot.Snapshot, data view byte, root str, additional str, u ref lex.Unit, parser ref parse.Parser, errors ref buffer byte -> int = {
  var why = snapshot.read s data root additional
  if why.len == 0 then why = snapshot.syntax s data u parser
  if parser.fault != parse.OK then {
    var source = parse.Input { data, u.tokens[0..u.tokens.len] }
    let message = parse.diagnostic parser source ""
    parse.put errors message[0..message.len]
    return 0
  }
  if why.len > 0 then {
    parse.put errors why
    return 0
  }
  var count = s.definitions.len
  for n in parser.nodes { if n.kind == parse.Variant then count = count + 1 }
  if count > 65535 then {
    parse.put errors "too many definitions"
    return 0
  }
  count
}

-- Check child programs together first. Only live members of the root
-- executable contribute to its own storage and initialization.
fn validate args slice bind.Argument, sites slice bind.Call, t ref types.Table, tree ref types.Source, scope ref resolve.Scope, bindings ref bind.Bindings, s ref snapshot.Snapshot, parser ref parse.Parser, executable slice u32, calls bool = {
  types.validate t tree
  if t.error.len != 0 || !scope.with_children then return
  for i in 0..s.definitions.len {
    t.values[i] = fold.Entry { }
    s.definitions[i].mark = 0
  }
  scope.with_children = false
  tree.program = executable
  fold.check t tree scope bindings s parser args sites calls
  types.validate t tree
  if t.excess_store && t.error.len == 0 then types.fail t "inconsistent storage namespace count"
}

fn specialize declared ref buffer byte, identities ref buffer hash.Identity, t ref types.Table, tree ref types.Source, bindings ref bind.Bindings, s ref snapshot.Snapshot, fields ref buffer u32, executable slice u32, q ref instance.Queue, edges ref buffer instance.Call, targets ref buffer u32, postorder ref buffer u16, inferred view u32, errors ref buffer byte = {
  instance.seed q t tree s.root s
  var pins = buffer arr 32 byte
  var schemas = buffer hash.Identity
  var messages = buffer 256 u32
  for _ in tree.nodes { push targets 0 }
  instance.check q t tree bindings s edges targets pins executable fields schemas postorder messages (Some inferred)
  if t.error.len != 0 || t.excess_store then return
  compiler.validate.suspensions tree t q edges[0..edges.len]
  if t.error.len != 0 then return
  if let refused = t.output then { if refused.len != 0 then return }
  compiler.validate.spawned_programs errors t tree bindings s q edges[0..edges.len]
  if errors.len != 0 then return
  var called = buffer u32
  for _ in tree.nodes { push called 0 }
  late.check errors t tree s bindings q fields messages edges[0..edges.len] inferred called[0..called.len]
  if errors.len != 0 then return
  var digests = buffer arr 32 byte
  var deps = buffer code.Requirement
  let digest = code.digest digests deps identities true q t tree bindings s edges[0..edges.len] targets[0..targets.len] pins[0..pins.len] fields schemas[0..schemas.len]
  if t.error.len != 0 then return
  let argument = boot.check t tree s.definitions[s.root].node
  if t.error.len != 0 then return
  parse.put declared digest
  parse.put declared (boot.digest t tree fields argument)
}

fn fail errors ref buffer byte, why str -> Image = {
  parse.put errors why
  Image { }
}

-- The records and what was inferred for each node are mapped and not
-- buffers. Their sizes are known, and a check that nests deep uses all
-- other data stacks.
fn compile request Request, dst view byte, errors ref buffer byte -> Image = {
  var s = snapshot.create snapshot.SPACES 0
  var u = lex.Unit { }
  var parser = parse.Parser { }
  let started_at = monotime ()
  let text = try memcreate ((request.records.len + 4095) / 4096 * 4096)
  let data = (try map byte text)[0..request.records.len]
  std.blit data request.records
  let count = read s data request.root request.additional u parser errors
  if count == 0 then return Image { }
  let parsed = monotime ()
  let refs = resolve.create u.tokens.len
  var scope = resolve.Scope { refs = refs.words, half = refs.half }
  var tree = types.Source { input = parse.Input { data, u.tokens[0..u.tokens.len] }, nodes = parser.nodes[0..parser.nodes.len], refs = scope.refs[0..2 * u.tokens.len] }
  var bindings = bind.create count
  var issue = bind.read bindings s tree.input parser
  var args = buffer bind.Argument
  var sites = buffer bind.Call
  var uses = buffer instance.Use
  var loans = buffer instance.Loan
  var positions = buffer instance.LocalSlot
  var concrete = buffer placement.Concrete
  var layouts = buffer placement.Value
  var reads = buffer u32
  var pending = buffer u32
  var stores = buffer instance.Store
  let storage = try memcreate ((s.definitions.len * 16 + 4095) / 4096 * 4096)
  let values = try map fold.Entry storage
  var operands = buffer instance.Operand
  var parents = buffer u32
  var projections = buffer routes.Field
  var t = types.Table { parents = ref parents, projections = ref projections, operands = ref operands, memory = storage, values = values, reads = ref reads, uses = ref uses, loans = ref loans, slots = ref positions, concrete = ref concrete, layouts = ref layouts, pending = ref pending, stores = ref stores }
  push t.items types.Type { }
  if !request.runtime then t.output = Some (ref errors)
  scope.with_children = !request.runtime
  if issue.len == 0 then issue = resolve.stored t scope bindings args sites s parser tree.input
  if issue.len != 0 then return fail errors issue
  if request.runtime then {
    tree.definitions = s.definitions[0..s.definitions.len]
    for d in s.definitions { if d.unresolved then return fail errors "unresolved source name" }
    let size, error = ssa.source.runtime request.target tree t bindings s dst[0..arm64.LIMIT]
    if error.len != 0 then return fail errors error
    return Image { size = size }
  }
  var order = buffer u32
  var executable = buffer u32
  let why = reach.mark s bindings parser scope tree.input args[0..args.len] order executable
  if why.len != 0 then return fail errors why
  tree.definitions = s.definitions[0..s.definitions.len]
  tree.program = order[0..order.len]
  var manifest = reach.Manifest { }
  let problem = reach.read manifest tree true
  if problem.len != 0 then return fail errors problem
  scope.with_children = executable.len != 0
  fold.check t tree scope bindings s parser args[0..args.len] sites[0..sites.len] true
  var fields = buffer u32
  var q = instance.Queue { }
  var edges = buffer instance.Call
  var targets = buffer u32
  var postorder = buffer u16
  let hints = try memcreate ((tree.nodes.len * 4 + 4095) / 4096 * 4096)
  let inferred = (try map u32 hints)[0..tree.nodes.len]
  var identities = buffer hash.Identity
  var declared = buffer byte
  if t.error.len == 0 then specialize declared identities t tree bindings s fields executable[0..executable.len] q edges targets postorder inferred errors
  if errors.len != 0 then return Image { }
  validate args[0..args.len] sites[0..sites.len] t tree scope bindings s parser executable[0..executable.len] true
  if t.error.len != 0 then {
    let message = types.diagnostic t tree
    return fail errors message[0..message.len]
  }
  let checked_at = monotime ()
  var obj = arm64.object.create false
  var pool = ssa.Pool { }
  for slot in positions { scope.refs[int slot.token] = slot.position }
  let failure = program.entry obj pool t tree parser.nodes u.tokens s.root q identities[0..identities.len] edges[0..edges.len] postorder[0..postorder.len] targets[0..targets.len] inferred declared[0..declared.len] fields[0..fields.len] manifest.assets[0..manifest.assets.len]
  if failure.len != 0 then {
    parse.put errors failure
    return Image { oversized = pool.oversized }
  }
  if let writer = request.writer then {
    if obj.writer != writer then return fail errors "bad program interface"
  }
  let encoded = monotime ()
  var link = linker.Link { }
  let literals = pool.bytes[0..pool.n]
  let meta = linker.Metadata { writer = obj.writer }
  let err = if request.addresses.len != 0 then linker.linked link dst request.objects obj literals request.target request.addresses request.digest meta else linker.flat link dst request.objects obj literals request.target request.page meta
  if err.len != 0 then {
    parse.put errors err
    return Image { oversized = link.oversized }
  }
  let linked_at = monotime ()
  print "native us parse " (int ((parsed - started_at) / 1us)) " check " (int ((checked_at - parsed) / 1us)) " code " (int ((encoded - checked_at) / 1us)) " link " (int ((linked_at - encoded) / 1us)) " bytes " link.size "\n"
  let entry = obj.symbols[1]
  let start = linker.BASE + link.sections[link.app].output + entry.offset
  Image { link.size, start, start + entry.size, false }
}

-- The 104-byte native_request header precedes the roots and source
-- records, optional runtime page and support objects. A runtime has
-- three roots in ABI order (memcmp, memcpy, memset). An app has one.
-- A writer byte of 2 leaves the interface for the caller to check.
fn frozen b str, dst view byte, errors ref buffer byte -> Image = {
  if b.len < 104 then return fail errors "short request"
  let end = 104 + int (load u32 b 36)
  let limit = end + int (load u32 b 40)
  let size = limit + int (load u32 b 44)
  let runtime = b[34] == 0
  let start = if runtime then 200 else 136
  if size > b.len || b[34] > 2 || b[35] > 2 || end < start then return fail errors "invalid request"
  let supplied = b[34] == 2
  var request = Request { root = b[104..136], additional = b[136..start], records = b[start..end], target = descriptor b, runtime = runtime, objects = b[limit..size], page = b[end..limit], addresses = (if supplied then b[48..72] else ""), digest = (if supplied then b[72..104] else "") }
  if b[35] != 2 then request.writer = Some (b[35] == 1)
  compile request dst errors
}

-- Size the output for either kind before reading the rest.
fn capacity b str -> int = if b.len > 34 && b[34] == 0 then 8192 else linker.PROGRAM_MAX

-- Reserve a single NUL for an oversized program. Source can report
-- the slot limit even when there is no image to measure.
fn compile_job job Job = {
  let b = map slice byte job.input
  var output = try memcreate (capacity b)
  var errors = buffer byte
  let result = frozen b (try map output) errors
  if result.oversized then {
    try send job.reply (copy "\0")
    return
  }
  if errors.len > 0 then {
    let n = if errors.len > 4000 then 4000 else errors.len
    try send job.reply (copy errors[0..n])
    return
  }
  var header = arr 4 byte
  store header 0 (u32 result.size)
  try sendraw job.reply header (Some output)
}
