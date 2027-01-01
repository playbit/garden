-- An overlay in sys.compiler.reader. Both entry points borrow one immutable
-- byte slice through publication. The report's offsets index that slice.
fn whole source str, out ref buffer byte -> int = {
  trim out
  let status = inspect source out { s p input => unit.check_unit s p input "" false out }
  if out.len <= 60 * 1024 then return status
  trim out
  limit out "diagnostics exceed 60 KiB"
}

fn read source str, out ref buffer byte -> int = {
  trim out
  let status = inspect source out { s p input => check s p input out }
  if out.len <= 60 * 1024 then return status
  trim out
  limit out "diagnostics exceed 60 KiB"
}

fn limit out ref buffer byte, why str -> int = {
  parse.put out "E004 ?:0 Limit "
  parse.put out why
  push out 10
  1
}

fn inspect source str, out ref buffer byte, run (fn ref snapshot.Snapshot, ref parse.Parser, ref parse.Input -> int) -> int = {
  if source.len > 4096 then return limit out "more than 4096 source bytes"
  var u = lex.Unit { }
  let issue = lex.scan u source
  if issue.len != 0 then return limit out issue
  var text = buffer byte
  parse.put text source
  var input = parse.Input { text[0..text.len], u.tokens[0..u.tokens.len] }
  var p = parse.Parser { }
  parse.file p input "file.g" (Some (ref out))
  if p.fault != parse.OK || out.len != 0 then return 1
  if p.first == 0 then return 0
  -- Both paths use the standalone namespace only. Snapshot requires two
  -- Memory roots even without any packed objects, slots or order.
  -- The first whole number of pages divisible by the 56-byte Object stride.
  let table = try memcreate (56 * 512)
  let objects = try map snapshot.Object table
  let index = try memcreate 4096
  let words = try map int index
  var s = snapshot.Snapshot { table = table, objects = objects[0..0], index = index, slots = words[0..0], order = words[0..0], standalone = true }
  var id = p.first
  while id != 0 {
    if s.definitions.len == 64 then return limit out "more than 64 declarations"
    let n = p.nodes[int id]
    let token = input.tokens[int n.token]
    let d = snapshot.Definition { name = int token.offset, end = int (token.offset + token.length), node = id, token = int n.token }
    let ty = p.nodes[int n.a]
    let kind = if ty.kind == parse.Primitive then types.scalar (parse.spelling input (int ty.token)) else types.Invalid
    if n.kind != parse.Constant || kind != types.Int && kind != types.U32 then {
      unit.site out "E008" input d 0
      parse.put out "Unsupported declaration, expected an int or u32 constant\n"
      return 1
    }
    push s.definitions d
    id = n.next
  }
  for n in p.nodes {
    match n.kind {
      parse.Missing | parse.Comment | parse.Constant | parse.Primitive | parse.Integer | parse.Decimal | parse.Boolean | parse.Name | parse.Unary | parse.Binary => { }
      _ => {
        let i = types.member s.definitions[0..s.definitions.len] n.token
        unit.site out "E008" input s.definitions[i] 1
        parse.put out "Unsupported initializer\n"
        return 1
      }
    }
  }
  let issue_ns = snapshot.namespaces s source
  if issue_ns.len != 0 then return limit out issue_ns
  run s p input
}

-- Share the compiler's ordered constant walk, replacing its per-body
-- callback. No function queue, reachability, storage or suspension passes.
fn check s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, out ref buffer byte -> int = {
  var b = bind.create (s.definitions.len + 1)
  let problem = unit.declarations b s p input out
  if problem.len != 0 then return limit out problem
  let refs = resolve.create input.tokens.len
  var scope = resolve.Scope { refs = refs.words, half = refs.half }
  var tree = types.Source { input = parse.Input { input.source, input.tokens }, nodes = p.nodes[0..p.nodes.len], refs = scope.refs[0..2 * input.tokens.len] }
  var imports = buffer unit.Import
  var issues = buffer unit.Issue
  var messages = buffer byte
  var names = unit.Names { imports = ref imports, issues = ref issues, messages = ref messages }
  var uses = buffer instance.Use
  var loans = buffer instance.Loan
  var positions = buffer instance.LocalSlot
  var concrete = buffer placement.Concrete
  var layouts = buffer placement.Value
  var reads = buffer u32
  var pending = buffer u32
  let storage = try memcreate 4096
  let values = try map fold.Entry storage
  var operands = buffer instance.Operand
  var parents = buffer u32
  var projections = buffer routes.Field
  var diagnostics = buffer types.Issue
  var cycles = buffer u32
  var t = types.Table { check_only = true, cycles = Some (ref cycles), issues = Some (ref diagnostics), parents = ref parents, projections = ref projections, operands = ref operands, memory = storage, values = values, reads = ref reads, uses = ref uses, loans = ref loans, slots = ref positions, concrete = ref concrete, layouts = ref layouts, pending = ref pending }
  push t.items types.Type { }
  tree.definitions = s.definitions[0..s.definitions.len]
  -- There are no local bindings or calls. Resolve each name once,
  -- passing its qualifiers along on the terminal node.
  var prefix = buffer bool
  for n in p.nodes {
    push prefix false
    if n.kind != parse.Name then continue
    var part = n.a
    while part != 0 {
      prefix[int part] = true
      part = p.nodes[int part].next
    }
  }
  for i in 0..p.nodes.len {
    let n = p.nodes[i]
    if n.kind != parse.Name || prefix[i] then continue
    scope.current = u32 (types.member tree.definitions n.token + 1)
    unit.reference names scope b s p input n resolve.Visit false
  }
  var order = buffer u32
  for i in 0..s.definitions.len {
    let start = diagnostics.len
    for item in issues {
      if item.member != i || item.start == item.end && !item.dependent then continue
      let number = unit.statement input s.definitions[i] item.token
      push diagnostics types.Issue { member = u32 i, statement = u32 number, subject = u32 item.start, actual = u32 item.end }
    }
    if diagnostics.len != start then continue
    push order (u32 i)
  }
  tree.program = order[0..order.len]
  prepare t tree
  -- Whole checks the builtin clock type even in a standalone file.
  let start_types = t.items.len
  let _ = instance.clock_type t tree b s
  if t.error.len == 0 then constants t tree s
  types.normalize t tree start_types
  if diagnostics.len != 0 then {
    let _ = types.collect_type t
    unit.emit out diagnostics names cycles[0..cycles.len] s tree t
    return 1
  }
  if t.error.len != 0 then {
    unit.diagnostic out cycles[0..cycles.len] s tree t
    push out 10
    return 1
  }
  if out.len != 0 then return 1
  publish tree t out
}

-- Keep fold.check's first-use order, including the diagnostic member it
-- leaves for clock_type. Constants have only direct name dependencies.
fn prepare t ref types.Table, tree ref types.Source = {
  var work = buffer fold.Demand
  for member in tree.program {
    var top = instance.save work 0 fold.Demand { member = member }
    while top != 0 {
      top = top - 1
      let job = work[top]
      let i = int job.member
      if t.values[i].state != fold.NEW then continue
      fold.prepare_number t tree job true
      if t.values[i].state == fold.FOLDED then continue
      t.values[i].state = fold.VISITED
      var end = if i + 1 < tree.definitions.len then tree.definitions[i + 1].token else tree.input.tokens.len
      while end > tree.definitions[i].token {
        end = end - 1
        let slot = tree.refs[end]
        if slot == 0 then continue
        let target = types.member tree.definitions (slot - 1)
        top = instance.save work top fold.Demand { member = u32 target, depth = job.depth + 1 }
      }
    }
  }
}

fn constants t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot = {
  var bodies = buffer instance.Body
  instance.each_constant t tree s bodies[0..0] { table index =>
    scalar_body table tree index
  }
}

-- Drive just the expression part of instance.body. The compiler chooses
-- operand order, context, literal bounds, operations and result type.
fn scalar_body t ref types.Table, tree ref types.Source, index u32 = {
  t.member = index
  t.statement = 1
  let decl = tree.nodes[int tree.definitions[int index].node]
  let expected = instance.field_type t tree decl 0
  var context = expected
  var id = decl.b
  var stack = buffer instance.Frame
  var depth = 0
  var value = u32 0
  var literal = false
  while t.error.len == 0 {
    if id != 0 then {
      let n = tree.nodes[int id]
      var frame = instance.Frame { node = id }
      id = 0
      literal = false
      match n.kind {
        parse.Name => {
          var access = instance.Access { }
          value = instance.constant_name t tree n context access
          instance.read_data t tree n false
        }
        parse.Boolean => value = types.intern t types.Bool 0 0
        parse.Integer | parse.Decimal => {
          if n.a != 0 then value = instance.unit_type t tree n else {
            value = instance.literal t tree n context false
            literal = true
          }
        }
        parse.Unary => {
          let atom, wanted = instance.unary_input t tree n frame.node context
          if atom == 0 then {
            depth = instance.save stack depth frame
            context = wanted
            id = n.a
            continue
          }
          value = atom
          literal = true
        }
        parse.Binary => {
          let first, wanted = instance.binary_input t tree frame n context
          id = first
          context = wanted
          depth = instance.save stack depth frame
          continue
        }
        _ => types.reject t 8 "unsupported initializer"
      }
    }
    if t.error.len != 0 then return
    if depth == 0 then {
      instance.typed_result t tree decl decl.b expected value
      return
    }
    depth = depth - 1
    var frame = stack[depth]
    let n = tree.nodes[int frame.node]
    if n.kind == parse.Unary then {
      value = instance.unary_value t tree n value literal
    } else {
      let op = tree.input.tokens[int n.token].kind
      if frame.param == 0 then {
        stack[depth].param = value
        stack[depth].literal = literal
        context = if op == lex.And || op == lex.Or then types.intern t types.Bool 0 0 else instance.beside t op value
        depth = depth + 1
        id = frame.arg
      } else value = instance.binary_value t tree n frame op value literal
    }
  }
}

-- Validate every row before emitting any. Subtract one before converting
-- the magnitude of a negative int so that the minimum int fits too.
fn publish tree ref types.Source, t ref types.Table, out ref buffer byte -> int = {
  let input = ref tree.input
  var kinds = buffer 64 types.Kind
  for i in 0..tree.definitions.len {
    let d = tree.definitions[i]
    let decl = tree.nodes[int d.node]
    let item = t.values[i]
    let ty = instance.field_type t tree decl 0
    let kind = t.items[int ty].kind
    if t.error.len != 0 || item.state != fold.FOLDED || kind != types.Int && kind != types.U32 then {
      unit.site out "E008" input d 1
      parse.put out "Unsupported scalar result\n"
      return 1
    }
    push kinds kind
  }
  for i in 0..tree.definitions.len {
    let d = tree.definitions[i]
    let item = t.values[i]
    let kind = kinds[i]
    var start = d.token - 1
    while input.tokens[start].kind == lex.Comment { start = start - 1 }
    var equal = d.token
    while input.tokens[equal].kind != lex.Equal { equal = equal + 1 }
    let first = parse.after input equal
    var last = first
    while input.tokens[last + 1].kind != lex.Semi { last = last + 1 }
    let end = int input.tokens[last].offset + int input.tokens[last].length
    let value = if kind == types.U32 then scalar.Unsigned { u32 item.magnitude } else scalar.Signed { if item.negative == 0 then int item.magnitude else -1 - int (item.magnitude - 1) }
    let literal = first == last && input.tokens[first].kind == lex.Integer
    let row = scalar.Row { d.name, d.end, int input.tokens[start].offset, int input.tokens[first].offset, end, value, literal }
    parse.put out (encode row)
  }
  0
}
