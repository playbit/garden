-- Each test unit contains length-prefixed files. Compare every token
-- with lang/lex.c, including synthetic semicolons and file boundaries.
fn check data str, tx wchan arr byte = {
  use sys.compiler.lex
  var u = lex.Unit { }
  var i = 0
  var why = ""
  while i < data.len {
    if data.len - i < 4 then {
      why = "short file header"
      break
    }
    let n = int (load u32 data i)
    i = i + 4
    if n > data.len - i then {
      why = "short file"
      break
    }
    why = lex.scan u data[i..i + n]
    if why.len != 0 then break
    i = i + n
  }
  var header = arr 4 byte
  store header 0 (u32 why.len)
  try send tx (copy header[0..4])
  if why.len > 0 then {
    try send tx (copy why)
    return
  }
  let size = 4 + u.tokens.len * 12
  let mem = try memcreate ((size + 4095) / 4096 * 4096)
  let out = try map mem
  store out 0 (u32 u.quotes)
  for j in 0..u.tokens.len {
    let t = u.tokens[j]
    let p = 4 + j * 12
    store out p t.offset
    store out (p + 4) t.length
    store out (p + 8) (u32 (byte t.kind))
  }
  sendbytes tx out[0..size]
}

-- Compare normalized signatures by declaration. The definition index
-- fits in two bytes, the diagnostic spelling in one length byte.
fn signatures out ref buffer byte, t ref sys.compiler.types.Table, tree ref sys.compiler.types.Source = {
  for i in 0..tree.definitions.len {
    let d = tree.definitions[i]
    let n = tree.nodes[int d.node]
    if t.values[i].state == sys.compiler.fold.NEW || n.kind != sys.compiler.parse.Function then continue
    let sig = sys.compiler.types.function t tree n
    if t.error.len != 0 then return
    var text = sys.compiler.describe.Text { }
    sys.compiler.describe.write text t tree sig
    push out (byte (i % 256))
    push out (byte (i / 256))
    push out (byte text.bytes.len)
    for c in text.bytes { push out c }
  }
}

-- Resolution names programs even in uninstantiated printers.
-- A pin needs a checked binary expression.
-- Even a dead read can require initialization before main.
fn instances out ref buffer byte, programs ref buffer sys.compiler.hash.Identity, t ref sys.compiler.types.Table, tree ref sys.compiler.types.Source, root int, b ref sys.compiler.bind.Bindings, s ref sys.compiler.snapshot.Snapshot, fields ref buffer u32, op u32, executable slice u32, q ref sys.compiler.instance.Queue, sites ref buffer sys.compiler.instance.Call, calls ref buffer u32, postorder ref buffer u16 = {
  use sys.compiler
  compiler.instance.seed q t tree root s
  let with_code = op != 0xfffffffc
  var pins = buffer arr 32 byte
  if with_code then { for _ in 0..tree.nodes.len { push calls 0 } }
  var schemas = buffer compiler.hash.Identity
  var messages = buffer 256 u32
  compiler.instance.check q t tree b s sites calls pins executable fields schemas postorder messages None
  if t.error.len != 0 || t.excess_store then return
  var digests = buffer arr 32 byte
  var deps = buffer compiler.code.Requirement
  if with_code then {
    let digest = compiler.code.digest digests deps programs false q t tree b s sites[0..sites.len] calls[0..calls.len] pins[0..pins.len] fields schemas[0..schemas.len]
    for c in digest { push out c }
    if op == 0xfffffffa then {
      for row in deps {
        push out (if row.binary then 66 else 80)
        for c in row.digest { push out c }
        let d = tree.definitions[int row.member]
        for c in tree.input.source[d.name..d.end] { push out c }
        push out 10
      }
      return
    }
  }
  if t.error.len != 0 then return
  for d in s.definitions {
    let named = d.roles & compiler.resolve.PROGRAM != 0
    if !named && (d.roles & compiler.resolve.BINARY == 0 || d.mark == 0 || tree.nodes[int d.node].kind != compiler.parse.Constant) then continue
    for c in if named then "P " else "B " { push out c }
    for c in tree.input.source[d.name..d.end] { push out c }
    if !named then {
      let expr = tree.nodes[int tree.nodes[int d.node].b]
      let text = compiler.types.spelling tree expr
      push out 32
      for c in text[1..65] { push out c }
    }
    push out 10
  }
  var index = 0
  for f in q.functions {
    if !with_code && executable.len != 0 && !f.live then continue
    let d = tree.definitions[int f.member]
    for c in tree.input.source[d.name..d.end] { push out c }
    for i in 0..f.arity {
      let ty = f.bindings[i]
      push out 9
      if ty == 0 then {
        for c in "none" { push out c }
        continue
      }
      var text = compiler.describe.Text { }
      compiler.describe.write text t tree t.items[int ty].plain
      for c in text.bytes { push out c }
    }
    if with_code then {
      let hex = "0123456789abcdef"
      push out 9
      for c in digests[index] {
        push out hex[int c / 16]
        push out hex[int c % 16]
      }
      index = index + 1
    }
    push out 10
  }
}

-- Runtime and application probes use the same compiler as Source.
-- The fault-site test prefixes the flat image with its entry span.
fn build input str, op u32, tx wchan arr byte = {
  use sys.compiler.guest
  let runtime = op == 0xfffffff9
  let standalone = op == 0xfffffff6
  let span = op == 0xfffffff7
  let roots_end = if standalone then 36 + int (load u32 input 32) else 32
  let start = if runtime then 32 else roots_end + 4
  if start > input.len then {
    sendbytes (clone tx) "short initializer list"
    return
  }
  let end = if runtime then input.len - 34 else start + int (load u32 input roots_end)
  if end > input.len then {
    sendbytes (clone tx) "short source pack"
    return
  }
  let support = input[end..input.len]
  if !runtime && (support.len < 38 || int (load u32 support 34) > support.len - 38) then {
    sendbytes (clone tx) "invalid application support"
    return
  }
  var request = guest.Request { root = input[0..32], additional = input[(if standalone then 36 else 32)..roots_end], records = input[start..end], target = guest.descriptor support, runtime = runtime }
  if !runtime then {
    let split = 38 + int (load u32 support 34)
    request.page = support[38..split]
    request.objects = support[split..support.len]
  }
  let prefix = if span then 16 else 0
  let capacity = if runtime then 8192 else sys.compiler.linker.PROGRAM_MAX
  let output = try memcreate (capacity + (if span then 4096 else 0))
  let dst = try map output
  var errors = buffer byte
  let image = guest.compile request dst[prefix..prefix + capacity] errors
  if errors.len != 0 then {
    sendbytes (clone tx) errors[0..errors.len]
    return
  }
  if span then {
    store dst 0 image.entry
    store dst 8 image.end
  }
  let header = arr 4 byte
  try send tx (copy header[0..4])
  sendbytes (clone tx) dst[0..prefix + image.size]
}

-- Return offsets into the original records. The host checks the views
-- and the lexical boundaries of each definition independently.
fn inspect input str, op u32, tx wchan arr byte = {
  use sys.compiler sys.compiler.instance sys.compiler.bind sys.compiler.reach sys.compiler.parse
  var s = compiler.snapshot.create compiler.snapshot.SPACES 0
  var records = buffer byte
  parse.put records input[32..input.len]
  let data = records[0..records.len]
  var header = arr 4 byte
  var u = compiler.lex.Unit { }
  var parser = parse.Parser { }
  var errors = buffer byte
  let count = compiler.guest.read s data input[0..32] "" u parser errors
  if count == 0 then {
    sendbytes (clone tx) errors[0..errors.len]
    return
  }
  let refs = compiler.resolve.create u.tokens.len
  var scope = compiler.resolve.Scope { refs = refs.words, half = refs.half }
  var tree = compiler.types.Source { input = parse.Input { data, u.tokens[0..u.tokens.len] }, nodes = parser.nodes[0..parser.nodes.len], refs = scope.refs[0..2 * u.tokens.len] }
  var bindings = bind.create count
  var issue = bind.read bindings s tree.input parser
  var args = buffer bind.Argument
  var sites = buffer bind.Call
  var uses = buffer instance.Use
  var loans = buffer instance.Loan
  var positions = buffer instance.LocalSlot
  var concrete = buffer compiler.placement.Concrete
  var layouts = buffer compiler.placement.Value
  var reads = buffer u32
  var pending = buffer u32
  var stores = buffer instance.Store
  let storage = try memcreate ((s.definitions.len * 16 + 4095) / 4096 * 4096)
  let values = try map compiler.fold.Entry storage
  var operands = buffer instance.Operand
  var parents = buffer u32
  var projections = buffer compiler.routes.Field
  var types = compiler.types.Table { parents = ref parents, projections = ref projections, operands = ref operands, memory = storage, values = values, reads = ref reads, uses = ref uses, loans = ref loans, slots = ref positions, concrete = ref concrete, layouts = ref layouts, pending = ref pending, stores = ref stores }
  push types.items compiler.types.Type { }
  scope.with_children = op == 0xfffffffa || op == 0xfffffffb || op == 0xfffffffc
  if issue.len == 0 then issue = compiler.resolve.stored types scope bindings args sites s parser tree.input
  if issue.len == 0 && op == 0xffffffff then {
    for d in s.definitions {
      if !d.unresolved then continue
      var order = buffer u32
      var executable = buffer u32
      issue = reach.mark s bindings parser scope tree.input args[0..args.len] order executable
      break
    }
  }
  if issue.len != 0 then {
    sendbytes (clone tx) issue
    return
  }
  var boot = arr 32 byte
  var manifest = reach.Manifest { }
  var identities = buffer compiler.hash.Identity
  var declared = buffer byte
  let calls = op == 0xfffffffc || op == 0xfffffffb || op == 0xfffffffa
  if op != 0xffffffff then {
    var order = buffer u32
    var executable = buffer u32
    issue = reach.mark s bindings parser scope tree.input args[0..args.len] order executable
    if issue.len != 0 then {
      sendbytes (clone tx) issue
      return
    }
    tree.definitions = s.definitions[0..s.definitions.len]
    tree.program = order[0..order.len]
    let error = reach.read manifest tree calls
    if error.len != 0 then {
      sendbytes (clone tx) error
      return
    }
    scope.with_children = executable.len != 0
    compiler.fold.check types tree scope bindings s parser args[0..args.len] sites[0..sites.len] calls
    var fields = buffer u32
    var q = instance.Queue { }
    var edges = buffer instance.Call
    var targets = buffer u32
    var postorder = buffer u16
    if types.error.len == 0 then {
      if calls then instances declared identities types tree s.root bindings s fields op executable[0..executable.len] q edges targets postorder else {
        let argument = compiler.boot.check types tree s.definitions[s.root].node
        if types.error.len == 0 then boot = compiler.boot.digest types tree fields argument
        if types.error.len == 0 then signatures declared types tree
      }
    }
    if types.error.len == 0 && !calls then compiler.shape.collect types tree identities
    compiler.guest.validate args[0..args.len] sites[0..sites.len] types tree scope bindings s parser executable[0..executable.len] calls
    if types.error.len != 0 then {
      let message = compiler.types.diagnostic types tree
      sendbytes (clone tx) message[0..message.len]
      return
    }
  }
  try send tx (copy header[0..4])
  if calls then {
    sendbytes (clone tx) declared[0..declared.len]
    return
  }
  let links = 12 + 100 * s.definitions.len
  let spans = links + 4 * bindings.edges.len
  let base = spans + 16 * u.tokens.len
  let roles = base + 28 * parser.nodes.len
  let assets = roles + s.definitions.len
  let pins = assets + manifest.assets.len * 32
  let schemas = pins + manifest.pins.len * 32
  let start = schemas + identities.len * 36
  let size = start + declared.len + 48
  let mem = try memcreate ((size + 4095) / 4096 * 4096)
  let out = try map mem
  store out 0 (u32 s.root)
  store out 4 (u32 u.tokens.len)
  store out 8 (u32 s.definitions.len)
  for i in 0..s.definitions.len {
    let d = s.definitions[i]
    out[roles + i] = d.roles
    let p = 12 + i * 100
    store out p (u32 s.objects[d.group].start)
    store out (p + 4) (u32 d.index)
    store out (p + 8) (u32 d.name)
    store out (p + 12) (u32 d.end)
    store out (p + 16) (u32 s.objects[d.text].start)
    store out (p + 20) (u32 s.objects[d.text].end)
    store out (p + 24) (u32 d.first)
    store out (p + 28) (u32 d.count)
    store out (p + 32) d.node
    let text = s.objects[d.text]
    for j in 0..32 {
      out[p + 36 + j] = text.hash[j]
      out[p + 68 + j] = d.hash[j]
    }
  }
  for i in 0..bindings.edges.len { store out (links + 4 * i) bindings.edges[i].target }
  for i in 0..u.tokens.len {
    let t = u.tokens[i]
    let j = spans + 16 * i
    store out j t.offset
    store out (j + 4) t.length
    store out (j + 8) (u32 (byte t.kind))
    store out (j + 12) scope.refs[i]
  }
  nodes parser out base
  for i in 0..manifest.assets.len {
    for j in 0..32 { out[assets + i * 32 + j] = manifest.assets[i][j] }
  }
  for i in 0..manifest.pins.len { for j in 0..32 { out[pins + i * 32 + j] = manifest.pins[i][j] } }
  for i in 0..identities.len {
    let p = schemas + 36 * i
    store out p identities[i].member
    for j in 0..32 { out[p + 4 + j] = identities[i].digest[j] }
  }
  for i in 0..declared.len { out[start + i] = declared[i] }
  store out (size - 48) (u32 declared.len)
  store out (size - 44) (u32 identities.len)
  store out (size - 40) (u32 manifest.assets.len)
  store out (size - 36) (u32 manifest.pins.len)
  for i in 0..32 { out[size - 32 + i] = boot[i] }
  sendbytes (clone tx) out[0..size]
}

fn nodes p ref sys.compiler.parse.Parser, out view byte, start int = {
  for i in 0..p.nodes.len {
    let n = p.nodes[i]
    let j = start + 28 * i
    store out j (u32 (byte n.kind) | u32 n.flags << 8)
    store out (j + 4) n.token
    store out (j + 8) n.a
    store out (j + 12) n.b
    store out (j + 16) n.c
    store out (j + 20) n.d
    store out (j + 24) n.next
  }
}

fn syntax data str, tx wchan arr byte = {
  use sys.compiler.parse sys.compiler.render sys.compiler.lex
  var u = lex.Unit { }
  let why = lex.scan u data
  var header = arr 4 byte
  if why.len > 0 then {
    store header 0 (u32 why.len)
    try send tx (copy header[0..4])
    try send tx (copy why)
    return
  }
  var p = parse.Parser { }
  var text = buffer byte
  parse.put text data
  var input = parse.Input { text[0..text.len], u.tokens[0..u.tokens.len] }
  var errors = buffer byte
  parse.file p input "" (Some (ref errors))
  if errors.len != 0 then {
    sendbytes (clone tx) errors[0..errors.len]
    return
  }
  var src = render.Source { input = ref input, nodes = ref p.nodes }
  var out_text = render.Output { }
  var stack = render.Stack { }
  render.file out_text src stack p.first p.comments
  if out_text.overflow then {
    sendbytes (clone tx) "source rendering too large\n"
    return
  }
  try send tx (copy header[0..4])
  let base = 4 + out_text.size
  let size = base + 8 + 28 * p.nodes.len
  let mem = try memcreate ((size + 4095) / 4096 * 4096)
  let out = try map mem
  store out 0 (u32 out_text.size)
  for i in 0..out_text.size { out[4 + i] = out_text.bytes[i] }
  store out base p.first
  store out (base + 4) p.comments
  nodes p out (base + 8)
  sendbytes tx out[0..size]
}

-- Each keeps one of the 64 data stacks for the life of the cell. The stream
-- in main takes one more that Source's compile_job does not. So a program that
-- compiles here leaves the installed compiler four to spare. Running out there
-- would end it in the middle of a build.
global spare0 buffer byte

global spare1 buffer byte
global spare2 buffer byte

fn main port cap Mailbox = {
  push spare0 0
  push spare1 0
  push spare2 0
  let tx, rx = std.mailbox.split arr byte port
  var stream = direct_link.Input { rx = rx }
  try send tx (copy "R")
  var header = arr 4 byte
  loop {
    direct_link.read stream header
    let n = int (load u32 header 0)
    if n == 0 then break
    assert n <= 40 * 1024 * 1024
    let mem = try memcreate ((n + 4095) / 4096 * 4096)
    {
      let dst = try map mem
      direct_link.read stream dst[0..n]
    }
    let frozen = clone mem
    drop mem
    let bytes = map slice byte frozen
    let op = if n >= 4 then load u32 bytes 0 else u32 0
    if n >= 40 && (op == 0xfffffff8 || op == 0xfffffff7 || op == 0xfffffff6) || n >= 70 && op == 0xfffffff9 then build bytes[4..n] op (clone tx) else if n >= 36 && (op == 0xffffffff || op == 0xfffffffd || op == 0xfffffffc || op == 0xfffffffb || op == 0xfffffffa) then inspect bytes[4..n] op (clone tx) else if op == 0xfffffffe then syntax bytes[4..n] (clone tx) else check bytes[0..n] (clone tx)
  }
  print "compiler: done\n"
}
