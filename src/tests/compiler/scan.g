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
fn instances out ref buffer byte, programs ref buffer sys.compiler.hash.Identity, t ref sys.compiler.types.Table, tree ref sys.compiler.types.Source, root int, b ref sys.compiler.bind.Bindings, s ref sys.compiler.snapshot.Snapshot, fields ref buffer u32, op u32, executable slice u32, q ref sys.compiler.instance.Queue, sites ref buffer sys.compiler.instance.Call, calls ref buffer u32, postorder ref buffer u16, inferred opt view u32 = {
  use sys.compiler
  compiler.instance.seed q t tree root s
  let with_code = op != 0xfffffffc
  var pins = buffer arr 32 byte
  if with_code then { for _ in 0..tree.nodes.len { push calls 0 } }
  var schemas = buffer compiler.hash.Identity
  compiler.instance.check q t tree b s sites calls pins executable fields schemas postorder inferred
  if t.error.len != 0 || t.excess_store then return
  if let errors = t.output then { if errors.len != 0 then return }
  var digests = buffer arr 32 byte
  var deps = buffer compiler.code.Requirement
  if with_code then {
    let digest = compiler.code.digest digests deps programs (op == 0xfffffff8) q t tree b s sites[0..sites.len] calls[0..calls.len] pins[0..pins.len] fields schemas[0..schemas.len]
    for c in digest { push out c }
    if op == 0xfffffff8 then {
      if t.error.len != 0 then return
      let argument = compiler.boot.check t tree s.definitions[root].node
      if t.error.len != 0 then return
      let boot = compiler.boot.digest t tree fields argument
      for c in boot { push out c }
      return
    }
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

-- A Source job has room for one reply. The differential test port
-- streams a length followed by chunks on the same channel.
fn diagnostic direct bool, tx wchan arr byte, message str = {
  if direct then try send tx (copy message) else sendbytes tx message
}

-- Return offsets into the original records. The host checks the views
-- and the lexical boundaries of each definition independently.
-- A snapshot lists storage schemas. An executable needs program
-- identities instead. Only one set is live for each request.
-- The fault-site check requests the linked entry span along with
-- the flat image. Neither header word belongs to the executable.
-- Keep one copy of the input through binding, checking and lowering.
fn packed_source input str, request u32, tx wchan arr byte, job str = {
  use sys.compiler sys.compiler.parse sys.compiler.instance sys.compiler.bind sys.compiler.fold
  use sys.compiler.reach sys.compiler.snapshot sys.compiler.ssa
  var s = snapshot.create ()
  let started_at = monotime ()
  let direct = job.len != 0
  let span = request == 0xfffffff7
  let standalone = request == 0xfffffff6
  let op = if span || standalone then u32 0xfffffff8 else request
  let runtime = op == 0xfffffff9
  let application = op == 0xfffffff8
  let roots_end = if standalone then 36 + int (load u32 input 32) else 32
  let pack_start = if application && !direct then roots_end + 4 else 32
  if pack_start > input.len then {
    diagnostic direct (clone tx) "short initializer list"
    return
  }
  let pack_end = if direct then input.len else if application then pack_start + int (load u32 input roots_end) else if runtime then input.len - 34 else input.len
  if pack_end > input.len then {
    diagnostic direct (clone tx) "short source pack"
    return
  }
  let data = input[pack_start..pack_end]
  var why = snapshot.read s data input[0..32] input[(if standalone then 36 else 32)..roots_end]
  var header = arr 4 byte
  var u = compiler.lex.Unit { }
  var parser = parse.Parser { }
  if why.len == 0 then why = snapshot.syntax s data u parser
  if parser.fault != parse.OK then {
    var source = parse.Input { data, u.tokens[0..u.tokens.len] }
    let message = parse.diagnostic parser source ""
    diagnostic direct (clone tx) message[0..message.len]
    return
  }
  if why.len > 0 then {
    diagnostic direct (clone tx) why
    return
  }
  let parsed = monotime ()
  var count = s.definitions.len
  for n in parser.nodes { if n.kind == parse.Variant then count = count + 1 }
  if count > 65535 then {
    diagnostic direct (clone tx) "too many definitions"
    return
  }
  var scope = compiler.resolve.create u.tokens.len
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
  let storage = try memcreate ((s.definitions.len * 16 + 4095) / 4096 * 4096)
  let values = try map fold.Entry storage
  var operands = buffer instance.Operand
  var parents = buffer u32
  var projections = buffer compiler.routes.Field
  var errors = buffer byte
  var types = compiler.types.Table { parents = ref parents, projections = ref projections, operands = ref operands, memory = storage, values = values, reads = ref reads, uses = ref uses, loans = ref loans, slots = ref positions, concrete = ref concrete, layouts = ref layouts, pending = ref pending }
  if application then types.output = Some (ref errors)
  push types.items compiler.types.Type { }
  scope.with_children = application || op == 0xfffffffa || op == 0xfffffffb || op == 0xfffffffc
  if issue.len == 0 then issue = compiler.resolve.stored types scope bindings args sites s parser tree.input
  if issue.len == 0 && (runtime || op == 0xffffffff) then {
    for d in s.definitions {
      if !d.unresolved then continue
      var order = buffer u32
      var executable = buffer u32
      issue = if runtime then "unresolved source name" else reach.mark s bindings parser scope tree.input args[0..args.len] order executable
      break
    }
  }
  if issue.len != 0 then {
    diagnostic direct (clone tx) issue
    return
  }
  if runtime then {
    tree.definitions = s.definitions[0..s.definitions.len]
    var page = arr compiler.arm64.LIMIT byte
    let target = guest.descriptor input[input.len - 34..input.len]
    let size, error = ssa.source.runtime target tree types bindings s page
    if error.len != 0 then {
      diagnostic direct (clone tx) error
      return
    }
    try send tx (copy header[0..4])
    sendbytes (clone tx) page[0..size]
    return
  }
  var boot = arr 32 byte
  var manifest = reach.Manifest { }
  var identities = buffer compiler.hash.Identity
  var declared = buffer byte
  let calls = application || op == 0xfffffffc || op == 0xfffffffb || op == 0xfffffffa
  if op != 0xffffffff then {
    var order = buffer u32
    var executable = buffer u32
    issue = reach.mark s bindings parser scope tree.input args[0..args.len] order executable
    if issue.len != 0 then {
      diagnostic direct (clone tx) issue
      return
    }
    tree.definitions = s.definitions[0..s.definitions.len]
    tree.program = order[0..order.len]
    let error = reach.read manifest tree calls
    if error.len != 0 then {
      diagnostic direct (clone tx) error
      return
    }
    scope.with_children = executable.len != 0
    fold.check types tree scope bindings s parser args[0..args.len] sites[0..sites.len] calls
    var fields = buffer u32
    var q = instance.Queue { }
    var edges = buffer instance.Call
    var targets = buffer u32
    var postorder = buffer u16
    var inferred = buffer u32
    if application then { for _ in tree.nodes { push inferred 0 } }
    if types.error.len == 0 then {
      if calls then instances declared identities types tree s.root bindings s fields op executable[0..executable.len] q edges targets postorder (if application then Some inferred[0..inferred.len] else None) else {
        let argument = compiler.boot.check types tree s.definitions[s.root].node
        if types.error.len == 0 then boot = compiler.boot.digest types tree fields argument
        if types.error.len == 0 then signatures declared types tree
      }
    }
    if errors.len != 0 then {
      diagnostic direct (clone tx) errors[0..errors.len]
      return
    }
    if types.error.len == 0 && !calls then compiler.shape.collect types tree identities
    compiler.types.validate types tree
    if types.error.len == 0 && scope.with_children then {
      for i in 0..s.definitions.len {
        types.values[i] = fold.Entry { }
        s.definitions[i].mark = 0
      }
      scope.with_children = false
      tree.program = executable[0..executable.len]
      fold.check types tree scope bindings s parser args[0..args.len] sites[0..sites.len] calls
      compiler.types.validate types tree
      if types.excess_store && types.error.len == 0 then compiler.types.fail types "inconsistent storage namespace count"
    }
    if types.error.len != 0 then {
      let message = compiler.types.diagnostic types tree
      diagnostic direct (clone tx) message[0..message.len]
      return
    }
    if application then {
      use sys.compiler.linker
      let support = if direct then job else input[pack_end..input.len]
      if !direct && (support.len < 38 || int (load u32 support 34) > support.len - 38) then {
        diagnostic direct (clone tx) "invalid application support"
        return
      }
      var obj = compiler.arm64.object.create false
      var pool = ssa.Pool { }
      if positions.len != 0 then {
        for slot in positions { scope.refs[int slot.token] = slot.position }
      }
      let checked_at = monotime ()
      let failure = compiler.program.entry obj pool types tree parser.nodes u.tokens s.root q identities[0..identities.len] edges[0..edges.len] postorder[0..postorder.len] targets[0..targets.len] inferred[0..inferred.len] declared[0..declared.len] fields[0..fields.len] manifest.assets[0..manifest.assets.len]
      if failure.len != 0 then {
        diagnostic direct (clone tx) failure
        return
      }
      let encoded = monotime ()
      let prefix = if span then 16 else 0
      let output = try memcreate (linker.PROGRAM_MAX + (if span then 4096 else 0))
      let dst = try map output
      var link = linker.Link { }
      if direct && obj.writer != (job[35] == 1) then {
        diagnostic direct (clone tx) "bad program interface"
        return
      }
      let page_start = if direct then 104 + input.len else 38
      let split = page_start + int (load u32 support (if direct then 40 else 34))
      let sdk = support[split..support.len]
      let literals = pool.bytes[0..pool.n]
      let target = guest.descriptor support
      let meta = linker.Metadata { writer = obj.writer }
      let err = if direct && job[34] == 2 then linker.linked link dst sdk obj literals target job[48..72] job[72..104] meta else linker.flat link dst[prefix..prefix + linker.PROGRAM_MAX] sdk obj literals target support[page_start..split] meta
      if err.len != 0 then {
        diagnostic direct (clone tx) err
        return
      }
      if direct then {
        let linked_at = monotime ()
        print "native us parse " (int ((parsed - started_at) / 1us)) " check " (int ((checked_at - parsed) / 1us)) " code " (int ((encoded - checked_at) / 1us)) " link " (int ((linked_at - encoded) / 1us)) " bytes " link.size "\n"
        store header 0 (u32 link.size)
        var reply = clone tx
        var result = clone output
        assert std.mailbox.share reply header result >= 0
        return
      }
      try send tx (copy header[0..4])
      if span then {
        let entry = obj.symbols[1]
        let start = linker.BASE + link.sections[link.app].output + entry.offset
        store dst 0 start
        store dst 8 (start + entry.size)
      }
      sendbytes (clone tx) dst[0..prefix + link.size]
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
  sendbytes tx out[0..size]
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
  use sys.compiler.render sys.compiler.parse sys.compiler.lex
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
  var input = parse.Input { data, u.tokens[0..u.tokens.len] }
  var errors = buffer byte
  parse.file p input "" (Some (ref errors))
  if errors.len != 0 then {
    sendbytes (clone tx) errors[0..errors.len]
    return
  }
  var src = render.Source { data = data, tokens = input.tokens, nodes = p.nodes[0..p.nodes.len] }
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

fn main port cap Mailbox = {
  let tx, rx = std.mailbox.split arr byte port
  var stream = direct_link.Input { rx = rx }
  try send tx (copy "R")
  var header = arr 4 byte
  loop {
    direct_link.read stream header
    let n = int (load u32 header 0)
    if n == 0 then break
    assert n <= 16 * 1024 * 1024
    let mem = try memcreate ((n + 4095) / 4096 * 4096)
    {
      let dst = try map mem
      direct_link.read stream dst[0..n]
    }
    let frozen = clone mem
    drop mem
    let bytes = map slice byte frozen
    let op = if n >= 4 then load u32 bytes 0 else u32 0
    if n >= 40 && (op == 0xfffffff8 || op == 0xfffffff7 || op == 0xfffffff6) || n >= 70 && op == 0xfffffff9 || n >= 36 && (op == 0xffffffff || op == 0xfffffffd || op == 0xfffffffc || op == 0xfffffffb || op == 0xfffffffa) then packed_source bytes[4..n] op (clone tx) "" else if op == 0xfffffffe then syntax bytes[4..n] (clone tx) else check bytes[0..n] (clone tx)
  }
  print "compiler: done\n"
}
