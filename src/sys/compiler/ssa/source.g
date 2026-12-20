-- Lower a checked leaf directly from the source tree.
-- Keep just the expression path and the builder's open control frames.
-- Node zero restores the visible bindings on leaving a block.
type Step = rec node u32, phase int

-- A statement can produce a value, even inside another expression.
-- Save the operand count on entry and check it again after dropping
-- just that result. Pending operands of the enclosing expression stay live.
fn schedule stack ref buffer Step, depth int, node u32, count int, statement bool -> int = {
  var top = depth
  if statement then top = instance.save stack top Step { node, -1 - count }
  instance.save stack top Step { node, 0 }
}

fn scalar kind types.Kind -> int = match kind {
  types.Int => INT
  types.Byte => BYTE
  types.I8 => input.I8
  types.I16 => input.I16
  types.I32 => input.I32
  types.U16 => input.U16
  types.U32 => input.U32
  types.U64 => input.U64
  types.Bool => BOOL
  types.Unit | types.Never => input.UNIT
  _ => -1
}

-- An SSA constant carries the low 64 bits in a signed word.
-- Form the minimum signed value without overflowing its magnitude.
fn literal_bits bits u64, negative bool -> int = {
  if negative && bits != 0 then return -1 - int (bits - 1)
  if bits > 0x7fffffffffffffff then return -1 - int (0xffffffffffffffff - bits)
  int bits
}

-- G evaluates a store value first, then the index and
-- finally the base. Schedule in reverse on the work stack.
-- The resolver records the initializer node with each use of a
-- single binding. Track writes there until the binding takes its
-- slot, which can be reused by a later scope.
-- Once an application path returns, skip its remaining operands
-- and statements. Only an open branch or loop can resume control.
-- Both range bounds run once before entering the header.
-- The condition can itself leave the loop. Always close
-- the frame, even if the test has no fallthrough path.
-- The runtime optimizer compares signed constant words.
-- Only the application path accepts the wider literal types.
fn lower f ref Func, tree ref types.Source, t ref types.Table, inferred slice u32, decl parse.Node, entry int, ready int -> str = {
  f = Func { entry = entry, result = (if entry == 1 then INT else input.UNIT) }
  push f.values Value { }
  var s = Builder { site = 1 }
  let first = reserve f s 0 0
  enter f s first
  var size = 0
  var boot = 0
  if entry == 0 then {
    boot = emit f s { op = ARG, ty = PTR, imm = 0 }
  } else size = runtime_args f s entry
  s.path.slots[0] = emit f s { op = INIT, ty = MEM }
  if entry == 0 then {
    put s boot
    put s (aggregate.literal f s 0)
    if !invoke f s ready 2 input.UNIT then return "entry call capacity"
  }
  var lastset = arr input.BINDINGS int
  var writes = buffer u32
  if entry == 0 then {
    for _ in tree.nodes { push writes 0 }
    for item in tree.nodes {
      if item.kind != parse.Assign then continue
      let place = tree.nodes[int item.a]
      if place.kind != parse.Name then continue
      let slot = tree.refs[int place.token]
      if slot <= 0x80000000 || slot > 0x80000000 + u32 input.LOCALS then return "unsupported local assignment"
      let source = tree.refs[tree.input.tokens.len + int place.token]
      if source == 0 || int source >= writes.len then return "unsupported local assignment"
      if writes[int source] < item.token then writes[int source] = item.token
    }
  }
  var locals = if entry == 0 then 0 else 2
  var stack = buffer Step
  var depth = schedule stack 0 decl.c 0 (entry != 1)
  while depth > 0 {
    depth = depth - 1
    let step = stack[depth]
    if step.node == 0 then {
      while locals > step.phase {
        s.path.slots[locals] = 0
        locals = locals - 1
      }
      continue
    }
    let n = tree.nodes[int step.node]
    let phase = step.phase
    let token = tree.input.tokens[int n.token]
    let ty = scalar (instance.outer t inferred[int step.node]).kind
    if phase < 0 then {
      if s.path.current == 0 then s.count = -1 - phase else {
        if ty != input.UNIT then { let _ = take s }
        if s.failed != 0 || s.count != -1 - phase then return "invalid runtime statement result"
      }
      continue
    }
    if entry == 0 && s.path.current == 0 && (phase < 2 || n.kind == parse.Block) then continue
    if s.path.current == 0 && n.kind != parse.Block && n.kind != parse.Return && phase < 2 then return "unreachable runtime expression"
    match n.kind {
      parse.Block => {
        let child = if phase == 0 then n.b else tree.nodes[phase].next
        if child != 0 then {
          if s.path.current == 0 then return "unreachable runtime statement"
          if phase == 0 && entry == 0 then depth = instance.save stack depth Step { 0, locals }
          if entry == 0 && step.node == decl.c && phase != 0 then s.site = s.site + 1
          depth = instance.save stack depth Step { step.node, int child }
          depth = schedule stack depth child s.count (tree.nodes[int child].next != 0)
        }
      }
      parse.Name => {
        let slot = tree.refs[int n.token]
        if slot <= 0x80000000 || slot > 0x80000000 + u32 locals then return "runtime needs a local"
        put s s.path.slots[int (slot - 0x80000000)]
      }
      parse.Integer | parse.Decimal | parse.Unary => {
        let atom, negative = resolve.signed_atom tree.nodes tree.input step.node
        let negate = entry == 0 && token.kind == lex.Minus && (atom.kind != parse.Integer || atom.a != 0)
        if token.kind == lex.Bang || negate then {
          if phase == 0 then {
            depth = instance.save stack depth Step { step.node, 1 }
            depth = instance.save stack depth Step { n.a, 0 }
          } else {
            let operand = take s
            if negate then {
              if !input.signed ty then return "unsupported application negation"
              let zero = emit f s { op = CONST, ty = ty }
              checked_integer f s SUB ty zero operand
            } else put s (emit f s { op = NOT, ty = BOOL, a = operand })
            if s.failed != 0 then return "runtime SSA capacity"
          }
          continue
        }
        if !input.integer ty || entry != 0 && ty != INT && ty != BYTE then return "invalid runtime literal"
        var value = 0
        if n.kind != parse.Unary && atom.a != 0 then {
          let _, v = instance.quantity t tree atom
          if t.error.len != 0 then return "invalid runtime unit"
          value = literal_bits v.magnitude (v.negative != 0)
        } else {
          if atom.kind != parse.Integer || atom.a != 0 then return "unsupported runtime negation"
          let bits, ok = parse.unsigned (types.spelling tree atom) 0xffffffffffffffff
          if !ok then return "invalid runtime literal"
          value = literal_bits bits negative
        }
        put s (emit f s { op = CONST, ty = ty, imm = value })
      }
      parse.Call => {
        if entry != 0 then return "unsupported runtime expression"
        let head = tree.nodes[int n.a]
        if head.kind != parse.Name || tree.refs[int head.token] != 0 || !input.integer ty || scalar (types.scalar (types.spelling tree head)) != ty then return "unsupported application call"
        if phase == 0 then {
          if !input.integer (scalar (instance.outer t inferred[int n.b]).kind) then return "unsupported conversion operand"
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { n.b, 0 }
        } else {
          let operand = take s
          convert f s ty operand
        }
      }
      parse.Boolean => put s (emit f s { op = CONST, ty = BOOL, imm = (if token.kind == lex.True then 1 else 0) })
      parse.Field => {
        if phase == 0 then {
          if !lex.same (types.spelling tree n) "len" then return "unsupported runtime field"
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { n.a, 0 }
        } else {
          let _ = take s
          put s size
        }
      }
      parse.Let => {
        if entry != 0 then return "unsupported runtime expression"
        if phase == 0 then {
          if tree.nodes[int n.a].next != 0 || scalar (instance.outer t inferred[int n.b]).kind <= input.UNIT then return "expected a scalar local"
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { n.b, 0 }
        } else {
          if locals == input.LOCALS then return "local capacity"
          locals = locals + 1
          lastset[locals] = int writes[int n.b]
          s.path.slots[locals] = take s
        }
      }
      parse.Index | parse.Assign => {
        let store_byte = n.kind == parse.Assign
        let place = if store_byte then tree.nodes[int n.a] else n
        if entry == 0 && store_byte && place.kind == parse.Name then {
          if phase == 0 then {
            depth = instance.save stack depth Step { step.node, 1 }
            depth = instance.save stack depth Step { n.b, 0 }
          } else {
            let slot = tree.refs[int place.token]
            if slot <= 0x80000000 || slot > 0x80000000 + u32 locals then return "expected local destination"
            s.path.slots[int (slot - 0x80000000)] = take s
          }
        } else if phase == 0 then {
          if place.kind != parse.Index || tree.nodes[int place.b].kind == parse.Range then return "expected runtime byte index"
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { place.a, 0 }
          depth = instance.save stack depth Step { place.b, 0 }
          if store_byte then depth = instance.save stack depth Step { n.b, 0 }
        } else {
          let base = take s
          let index = take s
          if store_byte && (entry == 1 || base != s.path.slots[1]) then return "invalid runtime destination"
          byte_access f s base index size store_byte
        }
      }
      parse.Binary | parse.If => {
        let logical = token.kind == lex.And || token.kind == lex.Or
        if phase == 0 then {
          depth = instance.save stack depth Step { step.node, 1 }
          if n.kind == parse.Binary && !logical then depth = instance.save stack depth Step { n.b, 0 }
          depth = instance.save stack depth Step { n.a, 0 }
        } else if n.kind == parse.Binary && !logical then {
          let right = take s
          let left = take s
          let op = EQ + int (byte token.kind) - int (byte lex.Eq)
          if op >= EQ && op <= GE then put s (emit f s { op = op, ty = BOOL, a = left, b = right }) else {
            if entry != 0 then return "unsupported runtime arithmetic"
            if !input.integer ty then return "unsupported application arithmetic"
            let kind = match token.kind {
              lex.Plus => ADD
              lex.Minus => SUB
              lex.Star => MUL
              lex.Slash => DIV
              lex.Percent => REM
              lex.Amp => BITAND
              lex.Bar => BITOR
              lex.Caret => BITXOR
              lex.Shl => SHL
              lex.Shr => SHR
              _ => 0
            }
            if kind == 0 then return "unsupported application arithmetic"
            checked_integer f s kind ty left right
          }
        } else if phase == 1 then {
          if ty < 0 then return "unsupported runtime branch result"
          s.top = instance.save s.frames s.top Frame { }
          branch f s s.frames[s.top - 1] ty
          depth = instance.save stack depth Step { step.node, 2 }
          if entry == 0 && !logical then depth = instance.save stack depth Step { 0, locals }
          if token.kind == lex.Or then put s (emit f s { op = CONST, ty = BOOL, imm = 1 }) else depth = schedule stack depth n.b s.count (ty == input.UNIT)
        } else if phase == 2 then {
          other f s s.frames[s.top - 1]
          depth = instance.save stack depth Step { step.node, 3 }
          if entry == 0 && !logical then depth = instance.save stack depth Step { 0, locals }
          if token.kind == lex.And then put s (emit f s { op = CONST, ty = BOOL }) else {
            let arm = if logical then n.b else n.c
            if arm != 0 then depth = schedule stack depth arm s.count (ty == input.UNIT)
          }
        } else {
          s.top = s.top - 1
          join f s s.frames[s.top]
        }
      }
      parse.Break | parse.Continue => {
        if entry != 0 then return "unsupported runtime expression"
        if !escape f s (if n.kind == parse.Break then input.BREAK else input.CONTINUE) then return "missing loop"
      }
      parse.Loop | parse.While => {
        if entry != 0 then return "unsupported runtime expression"
        if phase == 0 then {
          s.top = instance.save s.frames s.top Frame { }
          loophead f s s.frames[s.top - 1] 0 lastset (int n.token)
          depth = instance.save stack depth Step { step.node, 3 }
          depth = instance.save stack depth Step { step.node, 2 }
          if n.kind == parse.Loop then put s (emit f s { op = CONST, ty = BOOL, imm = 1 }) else depth = instance.save stack depth Step { n.a, 0 }
        } else if phase == 2 then {
          if s.path.current != 0 then {
            let cond = take s
            looptest f s s.frames[s.top - 1] cond
            depth = schedule stack depth (if n.kind == parse.Loop then n.a else n.b) s.count true
          }
        } else {
          s.top = s.top - 1
          endfor f s s.frames[s.top]
        }
      }
      parse.For => {
        if phase == 0 then {
          let range = tree.nodes[int n.a]
          if range.kind != parse.Range || locals == input.LOCALS then return "unsupported runtime loop"
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { range.b, 0 }
          depth = instance.save stack depth Step { range.a, 0 }
        } else if phase == 1 then {
          locals = locals + 1
          s.top = instance.save s.frames s.top Frame { }
          let hi = take s
          s.path.slots[locals] = take s
          loophead f s s.frames[s.top - 1] locals lastset (int tree.nodes[int n.b].token)
          let cond = emit f s { op = LT, ty = BOOL, a = s.path.slots[locals], b = hi }
          looptest f s s.frames[s.top - 1] cond
          depth = instance.save stack depth Step { step.node, 2 }
          depth = schedule stack depth n.b s.count true
        } else {
          s.top = s.top - 1
          endfor f s s.frames[s.top]
          locals = locals - 1
        }
      }
      parse.Assert => {
        if entry != 0 then return "unsupported runtime expression"
        if phase == 0 then {
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { n.a, 0 }
        } else {
          let condition = take s
          guard f s condition true 3
        }
      }
      parse.Return => {
        if phase == 0 && n.a != 0 then {
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { n.a, 0 }
        } else if s.path.current != 0 then {
          finish f s RETURN (if entry == 0 then 0 else if entry == 1 then take s else s.path.slots[1]) 0 0
          s.path.current = 0
        }
      }
      _ => return if entry == 0 then "unsupported application expression" else "unsupported runtime expression"
    }
    if s.failed != 0 then return "runtime SSA capacity"
    if s.top > f.depth then f.depth = s.top
    if s.count > f.operands then f.operands = s.count
  }
  if s.path.current != 0 then finish f s RETURN (if entry == 0 then 0 else if entry == 1 then take s else s.path.slots[1]) 0 0
  if s.top != 0 || s.count != 0 || s.failed != 0 then return "invalid runtime result"
  f.peak = f.nv
  simplify f
  verify f
}

-- Resolve the three C entry points by name. Their two parameters are
-- the only borrowed values in this leaf subset. No imports or calls.
fn runtime target input.Target, tree ref types.Source, t ref types.Table, b ref bind.Bindings, snapshot_data ref snapshot.Snapshot, dst view byte -> int, str = {
  let octet = types.intern t types.Byte 0 0
  let readable = types.intern t types.Slice octet 0
  let writable = types.intern t types.View octet 0
  let integer = types.intern t types.Int 0 0
  var inferred = buffer u32
  for _ in tree.nodes { push inferred 0 }
  var graph = buffer instance.Vertex
  var q = instance.Queue { clock = instance.clock_type t tree b snapshot_data }
  var entries = arr 3 u32
  var sites = buffer instance.Call
  var calls = buffer u32
  var pins = buffer arr 32 byte
  for entry in 1..4 {
    let name = if entry == 1 then "sys.runtime.memcmp" else if entry == 2 then "sys.runtime.memcpy" else "sys.runtime.memset"
    let sym = bind.lookup b snapshot_data tree.input name
    if sym.owner == 0 then return 0, "missing runtime function"
    let member = sym.owner - 1
    let decl = tree.nodes[int tree.definitions[int member].node]
    if decl.kind != parse.Function || decl.c == 0 || decl.flags != 0 then return 0, "expected runtime function"
    let first = if entry == 1 then readable else writable
    let second = if entry == 3 then octet else readable
    let tail = types.intern t types.List second 0
    let params = types.intern t types.List first tail
    let results = if entry == 1 then types.intern t types.List integer 0 else u32 0
    let sig = types.declared t tree decl
    if t.error.len != 0 || t.variables.len != 0 || t.items[int sig].plain != types.intern t types.Function params results then return 0, "invalid runtime signature"
    let fnc = instance.Function { member = member, signature = sig }
    instance.body q graph t tree fnc b snapshot_data sites calls pins inferred[0..inferred.len]
    if t.error.len != 0 then return 0, "invalid runtime body"
    if q.functions.len != 0 then return 0, "runtime needs a leaf"
    entries[entry - 1] = tree.definitions[int member].node
  }
  var globals = buffer instance.Body
  instance.constants q graph t tree b snapshot_data sites calls pins globals[0..0]
  if t.error.len != 0 then return 0, "invalid runtime constant"
  var page = arm64.Buffer { bytes = dst }
  if !arm64.begin page target then return 0, "invalid runtime target"
  var f = Func { }
  for entry in 1..4 {
    let decl = tree.nodes[int entries[entry - 1]]
    let why = lower f tree t inferred[0..inferred.len] decl entry 0
    if why.len != 0 then return 0, why
    let err = optimize f 3
    if err.len != 0 then return 0, err
    if !arm64.emit page f true then return 0, "runtime encoding failed"
  }
  if !linker.runtime target dst[0..page.size] then return 0, "invalid standalone runtime"
  return page.size, ""
}
