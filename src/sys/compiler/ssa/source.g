-- Lower a checked function directly from the source tree.
-- Keep just the expression path and the builder's open control frames.
-- Node zero restores the visible bindings on leaving a block.
type Step = rec node u32, phase int

-- A statement can produce a value, even inside another expression.
-- Save the operand count on entry and check it again after dropping
-- just that result. Pending operands of the enclosing expression stay live.
-- In an integer block, move the discard below the scope restore onto
-- the last child. A pushed nop has no result left to drop.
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
  types.Float => input.F64
  types.F32 => input.F32
  types.Unit | types.Never => input.UNIT
  _ => -1
}

-- Runtime diagnostic names have the same 32-byte prefix as
-- lang/check.c tok_len. Binding still uses the full identifier.
fn fault_name tree ref types.Source, decl parse.Node -> str = {
  let word = types.spelling tree decl
  if word.len > 32 then word[0..32] else word
}

-- STR is the SSA address and element count pair. The checked
-- element type determines the stride at each projection.
fn representation t ref types.Table, id u32 -> int = {
  let x = instance.outer t id
  if (x.kind == types.Slice || x.kind == types.View) && input.scalar (scalar (instance.outer t x.a).kind) then return input.STR
  scalar x.kind
}

-- A small source pack can repeat a large constant at every use.
-- Bound decoded bytes as they enter the literal pool.
fn decode pool ref Pool, word str -> str = {
  let room = linker.PROGRAM_MAX - pool.n
  extend pool (if word.len < room then word.len else room)
  var i = 1
  while i < word.len - 1 {
    var c = word[i]
    i = i + 1
    if c == 92 then {
      if i == word.len - 1 then return "unknown string escape"
      let decoded = lex.escape word[i]
      if decoded < 0 then return "unknown string escape"
      c = byte decoded
      i = i + 1
    }
    if pool.n == linker.PROGRAM_MAX then return "literal pool capacity"
    pool.bytes[pool.n] = c
    pool.n = pool.n + 1
  }
  ""
}

-- A literal-only print writes one concatenated string. It has one
-- address even when several of the arguments are empty.
fn text f ref Func, s ref Builder, pool ref Pool, tree ref types.Source, first u32, joined bool -> str = {
  let start = pool.n
  if start >= linker.PROGRAM_MAX then return "literal pool capacity"
  var id = first
  while id != 0 {
    let arg = types.operand tree id
    var literal = arg
    if instance.string_constant tree arg then {
      let member = compiler.fold.declaration tree arg
      let constant = tree.nodes[int tree.definitions[member].node]
      literal = tree.nodes[int constant.b]
    }
    if literal.kind != parse.String then return "expected a string literal"
    let why = decode pool (types.spelling tree literal)
    if why.len != 0 then return why
    if !joined then break
    id = arg.next
  }
  let length = pool.n - start
  if length == 0 then pool.n = pool.n + 1
  let base = emit f s { op = DATA, ty = PTR, imm = start }
  putwide s base (aggregate.literal f s length)
  ""
}

type Imports = rec
  grants int,
  stack int,
  stackcopy int,
  trim int,
  base int,
  quit int,
  clear int,
  move int,
  builtin arr input.BUILTINS int,
  printers arr 15 int,
  offsets slice u32

fn counted kind types.Kind -> bool = kind == types.Bound || instance.stack_sequence kind
fn inline_array kind types.Kind -> bool = kind == types.Fixed || kind == types.Bound

fn array_ref t ref types.Table, item types.Type -> bool = {
  if item.kind != types.Ref then return false
  let value = instance.outer t item.a
  value.kind == types.Array && input.scalar (scalar (instance.outer t value.a).kind)
}

fn array_size t ref types.Table, item types.Type -> int = {
  let ty = scalar (instance.outer t item.a).kind
  if !input.scalar ty then return 0
  placement.array_bytes item (u32 (input.width ty / 8))
}

-- Only a projection or an implicit view needs a length.
-- Globals accept a direct zero. The shared copy pass redirects
-- temporary clears once it can see every use, including joins.
-- Other arguments may still be scheduled above their call.
-- Iterating a counted value captures its bytes. A named
-- buffer stays live, including mutations in the loop body.
-- A block or choice owns its borrowed result until the statement
-- ends. Each block leaves a scope restore above the consumer.
-- An if arm has its own restore, even without a block.
fn array_value f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, stack slice Step, t ref types.Table, item types.Type, source int, choice bool -> str = {
  var next = stack.len
  var later = 0
  var scopes = 0
  while next > 0 && (stack[next - 1].phase == 0 || stack[next - 1].node == 0 && stack[next - 1].phase > 0) {
    next = next - 1
    if stack[next].node == 0 then scopes = scopes + 1 else later = later + 1
  }
  let bytes = array_size t item
  if bytes == 0 then return "unsupported array element"
  let step = if next == 0 then Step { } else stack[next - 1]
  let parent = tree.nodes[int step.node]
  let discard = step.phase < 0
  if !discard && parent.kind == parse.Global then {
    put s source
    return ""
  }
  var capture = !discard && parent.kind == parse.For && (choice || scopes != 0 || item.kind == types.Bound && (types.operand tree parent.a).kind != parse.Name)
  if !discard && parent.kind == parse.Call then {
    let member = compiler.fold.declaration tree tree.nodes[int parent.a]
    if member >= 0 then {
      let signature = t.values[member].placement
      var param = t.items[int signature].a
      let index = int (types.count t param) - later - 1
      if index < 0 then return "missing array parameter"
      for _ in 0..index { param = t.items[int param].b }
      capture = inline_array (instance.outer t t.items[int param].a).kind
    }
  }
  var base = source
  if base == 0 || capture then {
    base = aggregate.slot f s bytes
    if !aggregate.transfer_bytes f s base source bytes imports.clear imports.move then return "array capture capacity"
  }
  if discard || capture then put s base else if next == 0 || parent.kind == parse.Return then {
    if f.result < layout.FIRST then return "expected array result"
    put s base
  } else {
    let wide = match parent.kind {
      parse.Let | parse.For => false
      parse.Assign => (types.operand tree parent.a).kind == parse.Index
      parse.If => s.top != 0 && s.frames[s.top - 1].ty == input.STR
      parse.Call | parse.Panic | parse.Field | parse.Index => true
      _ => { return "unsupported array use" }
    }
    let block = scopes > (if parent.kind == parse.If then 1 else 0)
    if wide && (choice || block) && source != 0 then {
      base = aggregate.slot f s bytes
      if !aggregate.transfer_bytes f s base source bytes imports.clear imports.move then return "array choice capacity"
    }
    if !wide then put s base else if item.kind == types.Bound then {
      let data, length = aggregate.counted f s base
      putwide s data length
    } else putwide s base (aggregate.literal f s (int item.b))
  }
  ""
}

-- All arguments have finished evaluating, including nested prints.
-- Reuse the first consumed slot for each call, in source order.
fn print_values f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, first u32 -> str = {
  let count = int (boot.count tree first)
  if count > s.count then return "missing print arguments"
  if imports.builtin[input.ENDPRINT] == 0 then return "unsupported prelude printer"
  let start = s.count - count
  s.count = start
  var arg = first
  for i in start..start + count {
    let item = instance.through t inferred[int arg]
    let kind = if (inline_array item.kind || instance.stack_sequence item.kind) && (instance.outer t item.a).kind == types.Byte then input.STR else representation t inferred[int arg]
    if kind <= 0 || kind >= imports.printers.len then return "unsupported print argument"
    if imports.printers[kind] == 0 then return "unsupported prelude printer"
    let value = s.stack[i]
    if kind == input.F32 then put s (emit f s { op = CONVERT, ty = input.F64, a = value }) else putwide s value s.extra[i]
    if !invoke f s imports.printers[kind] 1 input.UNIT then return "call capacity"
    arg = tree.nodes[int arg].next
  }
  if !invoke f s imports.builtin[input.ENDPRINT] 0 input.UNIT then return "call capacity"
  ""
}

fn service word str -> int = {
  if lex.same word "nop" then return input.NOP
  if lex.same word "cpuTicks" then return input.TICKS
  if lex.same word "cpuHz" then return input.HZ
  if lex.same word "monotime" then return input.CLOCK
  if lex.same word "write" then return input.OUT
  if lex.same word "randombytes" then return input.RANDOM
  if lex.same word "erasebytes" then return input.ERASE
  if lex.same word "print" then return input.PRINT
  0
}

-- Only calls that need no argument evaluation can share a doorbell.
fn pushable tree ref types.Source, id u32, keep_last bool -> int = {
  if id == 0 then return 0
  let n = tree.nodes[int id]
  if n.kind != parse.Call then return 0
  let head = tree.nodes[int n.a]
  if head.kind != parse.Name || tree.refs[int head.token] != 0 then return 0
  let op = service (types.spelling tree head)
  if op == input.NOP then return if keep_last && n.next == 0 then 0 else input.PUSH
  if op != input.OUT && op != input.PRINT || n.b == 0 then return 0
  var arg = n.b
  while arg != 0 {
    let a = types.operand tree arg
    if a.kind != parse.String && !instance.string_constant tree a then return 0
    arg = a.next
  }
  input.PUSHWRITE
}

-- A lone call is synchronous. A longer run can still stop before
-- the last nop when that call supplies the value of the block.
fn batch f ref Func, s ref Builder, pool ref Pool, tree ref types.Source, imports ref Imports, child u32, keep_last bool, top bool -> u32, str = {
  var id = child
  var op = pushable tree id keep_last
  if op == 0 || pushable tree tree.nodes[int id].next keep_last == 0 then return 0, ""
  loop {
    let call = tree.nodes[int id]
    if op == input.PUSHWRITE then {
      let why = text f s pool tree call.b true
      if why.len != 0 then return 0, why
    }
    if !invoke f s imports.builtin[op] (if op == input.PUSH then 0 else 1) input.UNIT then return 0, "call capacity"
    op = pushable tree call.next keep_last
    if op == 0 then break
    id = call.next
    if top then s.site = s.site + 1
  }
  if !invoke f s imports.builtin[input.FLUSH] 0 input.UNIT then return 0, "call capacity"
  id, ""
}

fn nop_loop tree ref types.Source, block u32 -> bool = {
  var id = tree.nodes[int block].b
  if id == 0 then return false
  while id != 0 {
    if pushable tree id false != input.PUSH then return false
    id = tree.nodes[int id].next
  }
  true
}

-- Ignore the result of every nop in a loop body and flush once
-- on loop exit. A break in the condition takes that exit even if
-- the body is unreachable. A checked nop stays synchronous.
fn loop_body f ref Func, s ref Builder, tree ref types.Source, imports ref Imports, block u32, stack ref buffer Step, depth int -> int = {
  let pushed = f.entry == 0 && nop_loop tree block
  if pushed then stack[depth - 1].phase = 4
  if s.path.current == 0 then return depth
  if !pushed then return schedule stack depth block s.count true
  var id = tree.nodes[int block].b
  while id != 0 {
    if !invoke f s imports.builtin[input.PUSH] 0 input.UNIT then return -1
    id = tree.nodes[int id].next
  }
  depth
}

-- Allocate hidden counters from the high end of the local slots.
-- The checked binding numbers in the body stay unchanged.
-- Capture the initial extent once and read elements at each turn.
-- An array expression supplies a view once. A local array
-- supplies its fixed count at the bound and again at the load.
-- A slice variable can be rebound to a shorter slice in the body.
fn iterate f ref Func, s ref Builder, seq types.Type, element int, local int, binding int, index int, lastset ref arr input.BINDINGS int, start int -> bool = {
  if !input.scalar element then return false
  var header = take s
  var base = header
  var length = if seq.kind == types.Fixed && local == 0 then aggregate.literal f s (int seq.b) else s.extra[s.count]
  s.path.slots[index] = aggregate.literal f s 0
  if seq.kind == types.Fixed && local != 0 then length = aggregate.literal f s (int seq.b)
  if counted seq.kind then {
    let _, initial = aggregate.counted f s header
    length = initial
  }
  loophead f s s.frames[s.top - 1] index lastset start
  if seq.kind == types.Buffer && local != 0 then header = s.path.slots[local]
  let i = s.path.slots[index]
  let cond = emit f s { op = LT, ty = BOOL, a = i, b = length }
  looptest f s s.frames[s.top - 1] cond
  if seq.kind == types.Slice || counted seq.kind then {
    if counted seq.kind then {
      let _, current = aggregate.counted f s header
      length = current
    } else if local != 0 then {
      base = s.path.slots[local]
      length = s.path.slots[local + input.LOCALS]
    }
    put s (emit f s { op = GE, ty = BOOL, a = i, b = length })
    s.top = instance.save s.frames s.top Frame { }
    branch f s s.frames[s.top - 1] input.UNIT
    if !escape f s input.BREAK then return false
    other f s s.frames[s.top - 1]
    s.top = s.top - 1
    join f s s.frames[s.top]
  }
  if seq.kind == types.Fixed && local != 0 then length = aggregate.literal f s (int seq.b)
  if counted seq.kind then {
    let data, current = aggregate.counted f s header
    length = current
    base = data
  }
  put s i
  let ptr = aggregate.element f s base length (input.width element / 8)
  s.path.slots[binding] = aggregate.read f s ptr element
  true
}

-- An SSA constant carries the low 64 bits in a signed word.
-- Form the minimum signed value without overflowing its magnitude.
fn literal_bits bits u64, negative bool -> int = {
  if negative && bits != 0 then return -1 - int (bits - 1)
  if bits > 0x7fffffffffffffff then return -1 - int (0xffffffffffffffff - bits)
  int bits
}

-- Integer tokens and folded units enter the floating path as
-- binary64 values. Decimal tokens are rounded directly to width.
fn float_bits value float, ty int -> u64 = {
  if ty == input.F64 then return decimal.bits value
  var bytes = arr 4 byte
  store bytes 0 (f32 value)
  u64 (load u32 bytes 0)
}

-- Each statement releases its temporaries. On block exit
-- the result can still read a local stack, even through a call
-- or a scalar projection. Only the departing locals are retired.
type Scope = rec
  before u64,
  owned u64,
  held u64,
  result u16,
  wide bool

-- A sequence constructed for an argument lasts through
-- the statement. Its stack belongs to no local binding.
-- An unsupported copy keeps the unassigned marker until
-- lowering reaches it. A dead suffix never needs storage.
const TEMPORARY u32 = 0xffffffff

-- Among uses of a sequence name, distinguish the address
-- of its header from a projection to data and length.
const SEQUENCE_HEADER u32 = 1

const SEQUENCE_DATA u32 = 2

fn take_stack scopes view Scope, binding u32, active ref u64, need ref int -> u32 = {
  var mask = u64 1
  for i in 0..input.STACKS {
    if copy active & mask == 0 then {
      active = copy active | mask
      if binding != TEMPORARY then {
        if scopes.len == 0 then return 0
        let scope = ref scopes[scopes.len - 1]
        scope.owned = scope.owned | mask
        if binding != 0 && u32 scope.result == binding then scope.held = mask
      }
      if copy need <= i then need = i + 1
      return u32 (i + 1)
    }
    mask = mask << 1
  }
  0
}

-- An array reference uses the caller's header. Redundant
-- ref operators forward the same address without a copy.
fn array_argument tree ref types.Source, targets view u32, id u32 -> bool = {
  var name = id
  while tree.nodes[int name].kind == parse.Prefix && tree.input.tokens[int tree.nodes[int name].token].kind == lex.Ref {
    targets[int name] = SEQUENCE_HEADER
    name = tree.nodes[int name].a
  }
  let actual = tree.nodes[int name]
  if actual.kind != parse.Name || tree.refs[int actual.token] <= 0x80000000 then return false
  targets[int name] = SEQUENCE_HEADER
  true
}

-- A returned sequence lives on the callee's stacks until its
-- caller copies it. A named result already has a header.
fn sequence_source tree ref types.Source, t ref types.Table, inferred slice u32, targets view u32, id u32 -> bool = {
  let actual = tree.nodes[int id]
  if actual.kind == parse.Name && tree.refs[int actual.token] > 0x80000000 then {
    targets[int id] = SEQUENCE_HEADER
  } else if actual.kind == parse.Prefix && tree.input.tokens[int actual.token].kind == lex.Copy && (representation t inferred[int actual.a] == input.STR || array_ref t (instance.outer t inferred[int actual.a])) then {
    targets[int id] = TEMPORARY
  } else if actual.kind == parse.Call && tree.refs[int tree.nodes[int actual.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int actual.a]) "buffer" then {
    targets[int id] = TEMPORARY
  } else return false
  true
}

-- Number a call before its arguments, even though the checker
-- finishes the arguments first. If an argument never returns, only
-- visit the prefix through that argument. There is no call to emit.
-- Record the last assignment by initializer, since slots are reused.
-- With no callees, leave unsupported expressions to lowering.
-- A dead suffix may never need them.
-- Compare stores and headers in evaluation order, since the index
-- and slice bounds run before the base. Negative stack entries mark
-- a position after an assignment RHS or after both for bounds.
-- An unbraced binding still owns its destination
-- while nested operands choose their stacks.
-- Each arm starts with the stacks live after the condition.
-- The join holds the union until the enclosing statement ends.
-- Reserve the projected result before visiting call arguments.
-- It must survive later siblings in the same statement.
-- A binding uses its initializer's write slot for the last
-- assignment position. A projected call uses the same slot
-- for its stack number, above all possible positions.
fn discover tree ref types.Source, t ref types.Table, functions slice instance.Function, body u32, index int, inferred slice u32, targets view u32, order ref buffer int, writes view u32, symbols view u32, callees ref buffer u16, need ref int, first_body_call ref int -> str = {
  let statement_end = tree.nodes.len
  let scope_end = statement_end + 1
  let branch_start = statement_end + 2
  let next_arm = statement_end + 3
  var scopes = buffer Scope
  var open = 0
  var active = (u64 1 << u64 (copy need)) - 1
  let root = index == 0
  let output = instance.result t functions[order[index]].signature
  if instance.stack_sequence (instance.outer t output).kind && instance.stack_sequence (instance.outer t inferred[int body]).kind then {
    var last = body
    if tree.nodes[int body].kind == parse.Block then {
      last = tree.nodes[int body].b
      while tree.nodes[int last].next != 0 { last = tree.nodes[int last].next }
    }
    if !sequence_source tree t inferred targets last then return "unsupported sequence result"
  }
  var initializer = u32 0
  var initializing = root
  var stack = buffer int
  var depth = instance.save stack 0 (int body)
  if root then {
    for i in 0..tree.program.len {
      let d = tree.definitions[int tree.program[tree.program.len - 1 - i]]
      let n = tree.nodes[int d.node]
      if n.kind == parse.Global && n.b != 0 then depth = instance.save stack depth (int n.b)
    }
  }
  var position = u32 0
  while depth > 0 {
    depth = depth - 1
    let id = stack[depth]
    if id == 0 then continue
    if id == branch_start then {
      open = instance.save scopes open Scope { before = active }
      continue
    }
    if id >= statement_end then {
      let scope = scopes[open - 1]
      if id == next_arm then {
        scopes[open - 1].held = scope.held | active
        active = scope.before
      } else if id == statement_end then active = scope.before | scope.owned else {
        if !scope.wide then active = active ^ scope.owned | scope.held
        open = open - 1
      }
      continue
    }
    if id < 0 then {
      position = position + 1
      writes[-id] = position
      continue
    }
    if initializing && id == int body then {
      first_body_call = callees.len
      initializing = false
    }
    let n = tree.nodes[id]
    if (n.kind == parse.Prefix || n.kind == parse.Call) && targets[id] == TEMPORARY then {
      if initializing then return "unsupported buffer in initializer"
      let sequence = instance.outer t inferred[id]
      if !input.scalar (scalar (instance.outer t sequence.a).kind) then return "unsupported temporary element"
      targets[id] = take_stack scopes[0..open] TEMPORARY active need
      if targets[id] == 0 then return "data stack capacity"
      if n.kind == parse.Call then continue
    }
    if n.kind == parse.Loop || n.kind == parse.While then writes[id] = position
    match n.kind {
      parse.Block | parse.Call => {
        if n.kind == parse.Block then {
          var scope = Scope { before = active }
          if targets[id] != 0 then {
            let loan = t.loans[int targets[id] - 1]
            scope.result = loan.local
            scope.wide = loan.wide && loan.last_local >= loan.first_closed
          }
          open = instance.save scopes open scope
          depth = instance.save stack depth scope_end
        }
        let direct = n.kind == parse.Call && tree.refs[int tree.nodes[int n.a].token] != 0
        if n.kind == parse.Call && !direct && inline_array (instance.outer t inferred[id]).kind then {
          let word = types.spelling tree tree.nodes[int n.a]
          if lex.same word "arr" || lex.same word "buffer" then continue
        }
        let op = if n.kind == parse.Call && !direct then service (types.spelling tree tree.nodes[int n.a]) else 0
        if direct && writes[id] == TEMPORARY then {
          let home = take_stack scopes[0..open] TEMPORARY active need
          if home == 0 then return "data stack capacity"
          writes[id] = u32 tree.nodes.len + home
        }
        let first = depth
        var arg = n.b
        while arg != 0 {
          if (op == input.PRINT || op == input.OUT) && tree.nodes[int arg].kind == parse.Name && instance.stack_sequence (instance.through t inferred[int arg]).kind then targets[int arg] = SEQUENCE_DATA
          depth = instance.save stack depth (int arg)
          if n.kind == parse.Block && tree.nodes[int arg].next != 0 then depth = instance.save stack depth statement_end
          if n.kind == parse.Call && (instance.outer t inferred[int arg]).kind == types.Never then break
          arg = tree.nodes[int arg].next
        }
        for j in 0..(depth - first) / 2 {
          let tmp = stack[first + j]
          stack[first + j] = stack[depth - 1 - j]
          stack[depth - 1 - j] = tmp
        }
        if !direct then continue
        let target = int targets[id] - 1
        if target < 1 || target >= symbols.len then return "unsupported call target"
        var param = t.items[int functions[target].signature].a
        var unsupported = false
        var operand = n.b
        while operand != arg && param != 0 {
          let item = t.items[int param]
          let formal = instance.outer t item.a
          if (formal.kind == types.Slice || formal.kind == types.View) && tree.nodes[int operand].kind == parse.Name && instance.stack_sequence (instance.through t inferred[int operand]).kind then {
            targets[int operand] = SEQUENCE_DATA
          } else if array_ref t formal then {
            if !array_argument tree targets operand then unsupported = true
          } else if instance.stack_sequence formal.kind then {
            if !sequence_source tree t inferred targets operand then unsupported = true
          }
          operand = tree.nodes[int operand].next
          param = item.b
        }
        if arg != 0 then {
          targets[id] = if unsupported then u32 input.FUNCTIONS + 1 else u32 0
          continue
        }
        if unsupported then return "unsupported sequence argument"
        if instance.stack_sequence (instance.outer t inferred[id]).kind && u32 id != initializer && writes[id] == 0 then return "expected sequence binding"
        if symbols[target] == 0 then {
          push order target
          symbols[target] = u32 order.len
        }
        targets[id] = symbols[target]
        push callees (u16 symbols[target])
      }
      parse.Let | parse.Assign => {
        if n.kind == parse.Let && instance.stack_sequence (instance.outer t inferred[int n.b]).kind then {
          if initializing then return "unsupported buffer in initializer"
          initializer = n.b
          if targets[id] == 0 then {
            open = instance.save scopes open Scope { before = active }
            depth = instance.save stack depth scope_end
          }
          targets[id] = take_stack scopes[0..open] targets[id] active need
          if targets[id] == 0 then return "data stack capacity"
        }
        if n.kind == parse.Assign && tree.nodes[int n.a].kind == parse.Index then {
          if (instance.outer t inferred[int n.b]).kind != types.Never then depth = instance.save stack depth (int n.a)
        } else if n.kind == parse.Assign then {
          let place = types.operand tree n.a
          if place.kind != parse.Name then {
            if symbols.len > 1 then return "unsupported local assignment"
            continue
          }
          if compiler.fold.declaration tree place < 0 && (instance.outer t inferred[int n.b]).kind != types.Never then {
            let source = tree.refs[tree.input.tokens.len + int place.token]
            if source == 0 || int source >= writes.len then return "unsupported local assignment"
            depth = instance.save stack depth (0 - int source)
          }
        }
        depth = instance.save stack depth (int n.b)
      }
      parse.Arm => {
        if n.next != 0 then {
          depth = instance.save stack depth (int n.next)
          depth = instance.save stack depth next_arm
        }
        depth = instance.save stack depth (int n.b)
      }
      parse.If | parse.Match => {
        depth = instance.save stack depth scope_end
        if n.kind != parse.Match && n.c != 0 then {
          depth = instance.save stack depth (int n.c)
          depth = instance.save stack depth next_arm
        }
        depth = instance.save stack depth (int n.b)
        depth = instance.save stack depth branch_start
        depth = instance.save stack depth (int n.a)
      }
      parse.Binary | parse.For | parse.While | parse.Range => {
        depth = instance.save stack depth (int n.b)
        if n.kind == parse.For then depth = instance.save stack depth (0 - id)
        depth = instance.save stack depth (int n.a)
      }
      parse.Field | parse.Index => {
        let base = tree.nodes[int n.a]
        if base.kind == parse.Call && tree.refs[int tree.nodes[int base.a].token] != 0 && instance.stack_sequence (instance.outer t inferred[int n.a]).kind then {
          if initializing then return "unsupported buffer in initializer"
          writes[int n.a] = TEMPORARY
        }
        depth = instance.save stack depth (int n.a)
        if n.kind == parse.Index then depth = instance.save stack depth (int n.b)
      }
      parse.Prefix => {
        let op = tree.input.tokens[int n.token].kind
        if op == lex.Copy && array_ref t (instance.outer t inferred[int n.a]) then {
          if !array_argument tree targets n.a then targets[id] = TEMPORARY
        }
        if op != lex.Try && !(op == lex.Ref && targets[id] != 0) && (op != lex.Copy || (instance.outer t inferred[id]).kind != types.Array) then {
          if symbols.len > 1 then return "unsupported application expression"
          continue
        }
        depth = instance.save stack depth (int n.a)
      }
      parse.Return => {
        if n.a != 0 && instance.stack_sequence (instance.outer t inferred[int n.a]).kind && !sequence_source tree t inferred targets n.a then return "unsupported sequence result"
        depth = instance.save stack depth (int n.a)
      }
      parse.Unary | parse.Assert | parse.Panic | parse.Loop => depth = instance.save stack depth (int n.a)
      parse.Boolean | parse.Integer | parse.Decimal | parse.Name | parse.Break | parse.Continue | parse.String | parse.Blob | parse.Use => { }
      _ => if symbols.len > 1 then return "unsupported application expression"
    }
  }
  ""
}

-- A call or an array reference supplies a header. A view
-- supplies the data and length separately.
fn sequence_operand tree ref types.Source, t ref types.Table, inferred slice u32, targets slice u32, id u32, kind types.Kind -> u32, str = {
  let init = tree.nodes[int id]
  if init.kind == parse.Call && tree.refs[int tree.nodes[int init.a].token] != 0 then return id, ""
  if kind == types.Array && init.kind == parse.Prefix then {
    if targets[int id] == TEMPORARY then return 0, "expected local array reference"
    let source = instance.outer t inferred[int init.a]
    if tree.input.tokens[int init.token].kind != lex.Copy || source.kind != types.View && source.kind != types.Slice && !array_ref t source then return 0, "expected sequence copy"
    return init.a, ""
  }
  0, ""
}

-- Empty construction keeps mapped pages. On assignment the
-- destination already exists. A local copy includes its header.
-- A view supplies only data and the element count.
fn place_sequence f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, n parse.Node, item types.Type, home int, locals int, current int -> str = {
  let init = tree.nodes[int n.b]
  let element = scalar (instance.outer t item.a).kind
  if !input.scalar element || n.kind == parse.Let && tree.nodes[int n.a].next != 0 then return "unsupported buffer initializer"
  if home <= 0 || imports.stack == 0 then return "buffer capacity"
  var source = 0
  var length = 0
  let from_view = init.kind == parse.Prefix && representation t inferred[int init.a] == input.STR
  if init.kind == parse.Prefix && item.kind == types.Array then {
    source = take s
    length = if from_view then s.extra[s.count] else aggregate.read f s source INT
  } else if init.kind == parse.Call && tree.refs[int tree.nodes[int init.a].token] != 0 then {
    if n.kind != parse.Let then return "unsupported sequence assignment"
    source = take s
    length = aggregate.read f s source INT
  } else if init.kind == parse.Name then {
    let slot = tree.refs[int init.token]
    if slot <= 0x80000000 || slot > 0x80000000 + u32 locals then return "expected local buffer"
    source = s.path.slots[int (slot - 0x80000000)]
    length = aggregate.read f s source INT
  } else if init.kind == parse.Call && item.kind == types.Buffer then {
    let head = tree.nodes[int init.a]
    if head.kind != parse.Name || tree.refs[int head.token] != 0 || !lex.same (types.spelling tree head) "buffer" then return "expected buffer constructor"
    if current != 0 then {
      put s current
      put s (aggregate.literal f s 1)
      if !invoke f s imports.trim 2 input.UNIT then return "call capacity"
      put s current
      return ""
    }
  } else return "unsupported buffer initializer"
  fill_stack f s imports home element source length from_view
}

fn parameters f ref Func, s ref Builder, t ref types.Table, signature u32, locals ref int, result_size int, result_addr ref int -> str = {
  var param = t.items[int signature].a
  var arg = 0
  while param != 0 {
    let item = t.items[int param]
    let value = instance.outer t item.a
    let indirect = inline_array value.kind && array_size t value != 0 || instance.stack_sequence value.kind || array_ref t value
    let ty = representation t item.a
    if !indirect && ty <= input.UNIT || copy locals == input.PARAMETERS then return "unsupported parameter"
    locals = copy locals + 1
    s.path.slots[copy locals] = emit f s { op = ARG, ty = (if indirect || ty == input.STR then PTR else ty), imm = arg }
    arg = arg + 1
    if ty == input.STR then {
      s.path.slots[copy locals + input.LOCALS] = emit f s { op = ARG, ty = INT, imm = arg }
      arg = arg + 1
    }
    param = item.b
  }
  if result_size != 0 then result_addr = emit f s { op = ARG, ty = PTR, imm = arg }
  ""
}

-- By-value sequence parameters own the first stacks in the callee.
fn copy_parameters f ref Func, s ref Builder, imports ref Imports, t ref types.Table, signature u32, homes view byte -> str = {
  var param = t.items[int signature].a
  var local = 1
  var home = 0
  while param != 0 {
    let item = t.items[int param]
    let ty = instance.outer t item.a
    if instance.stack_sequence ty.kind then {
      home = home + 1
      homes[local] = byte home
      let header = s.path.slots[local]
      let element = scalar (instance.outer t ty.a).kind
      if !input.scalar element then return "unsupported sequence parameter"
      let why = fill_stack f s imports home element header (aggregate.read f s header INT) false
      if why.len != 0 then return why
      s.path.slots[local] = take s
    }
    local = local + 1
    param = item.b
  }
  ""
}

fn lower_prefix f ref Func, s ref Builder, imports ref Imports, t ref types.Table, inferred slice u32, step Step, operand u32, op lex.Kind, ty int, target u32 -> str = {
  if op == lex.Ref && target != 0 then return ""
  if op == lex.Copy && target == TEMPORARY then return "expected local array reference"
  if op == lex.Copy && target != 0 then {
    let item = instance.outer t inferred[int step.node]
    let source = take s
    let from_view = representation t inferred[int operand] == input.STR
    let length = if from_view then s.extra[s.count] else aggregate.read f s source INT
    return fill_stack f s imports (int target) (scalar (instance.outer t item.a).kind) source length from_view
  }
  if op != lex.Try || !input.scalar ty || (instance.outer t inferred[int operand]).kind != types.Optional then return "unsupported application prefix"
  let width = input.width ty / 8
  let base = aggregate.slot f s (2 * width)
  if !aggregate.transfer_bytes f s base (take s) (2 * width) imports.clear imports.move then return "option capacity"
  guard f s (aggregate.read f s base BOOL) true 10
  put s (aggregate.read f s (aggregate.address f s base width) ty)
  ""
}

fn fill_stack f ref Func, s ref Builder, imports ref Imports, home int, element int, source int, length int, from_view bool -> str = {
  put s (aggregate.literal f s (imports.base + home - 1))
  put s (aggregate.literal f s (if source == 0 then 1 else 0))
  if !invoke f s imports.stack 2 layout.FIRST then return "call capacity"
  if source == 0 then aggregate.store_value f s s.stack[s.count - 1] (aggregate.literal f s 0) else {
    put s source
    put s length
    put s (aggregate.literal f s (input.width element / 8))
    put s (aggregate.literal f s (if from_view then 0 else 1))
    if !invoke f s imports.stackcopy 5 layout.FIRST then return "call capacity"
  }
  ""
}

-- A nested push can change the count. Read it only after the
-- scalar operand has finished, for both kinds of buffer.
fn buffer_op f ref Func, s ref Builder, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, n parse.Node, stack ref buffer Step, depth ref int, step Step, locals int -> str = {
  let phase = step.phase
  let dst = tree.nodes[int n.b]
  let slot = tree.refs[int dst.token]
  let seq = instance.outer t inferred[int n.b]
  if dst.kind != parse.Name || slot <= 0x80000000 || slot > 0x80000000 + u32 locals || !counted seq.kind then return "expected local buffer"
  let header = s.path.slots[int (slot - 0x80000000)]
  if dst.next == 0 then {
    if seq.kind == types.Bound then aggregate.store_value f s header (aggregate.literal f s 0) else {
      put s header
      put s (aggregate.literal f s 0)
      if !invoke f s imports.trim 2 input.UNIT then return "call capacity"
    }
  } else if phase == 0 then {
    depth = instance.save stack (copy depth) Step { step.node, 1 }
    depth = instance.save stack (copy depth) Step { dst.next, 0 }
  } else {
    let stride = input.width (scalar (instance.outer t seq.a).kind) / 8
    let count = if seq.kind == types.Bound then aggregate.checked_count f s header (int seq.b) else aggregate.read f s header INT
    let base = aggregate.address f s header 8
    let addr = emit f s { op = (if seq.kind == types.Bound then ELEMENT else NEXT), ty = PTR, a = base, b = count, imm = stride }
    aggregate.store_value f s addr (take s)
    aggregate.store_value f s header (sum f s count (aggregate.literal f s 1))
    put s addr
  }
  ""
}

fn read_name f ref Func, s ref Builder, imports ref Imports, pool ref Pool, tree ref types.Source, t ref types.Table, id u32, value u32, locals int, stack slice Step, targets slice u32 -> str = {
  let n = types.operand tree id
  let ty = representation t value
  let slot = tree.refs[int n.token]
  if slot > 0x80000000 && slot <= 0x80000000 + u32 locals then {
    let local = int (slot - 0x80000000)
    let item = instance.outer t value
    if instance.stack_sequence item.kind || array_ref t item then {
      let discarded = stack.len > 0 && stack[stack.len - 1].node == id && stack[stack.len - 1].phase < 0
      if targets[int id] == SEQUENCE_HEADER || discarded then {
        put s s.path.slots[local]
        return ""
      }
      if stack.len == 0 then return "unsupported buffer value"
      let parent = tree.nodes[int stack[stack.len - 1].node]
      let header = s.path.slots[local]
      if parent.kind == parse.For && parent.a == id then put s header else {
        let storing = parent.kind == parse.Assign && tree.nodes[int parent.a].kind == parse.Index && tree.nodes[int parent.a].a == id
        let decoding = parent.kind == parse.Call && tree.refs[int tree.nodes[int parent.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int parent.a]) "decode"
        if parent.kind != parse.Index && !storing && parent.kind != parse.Field && !decoding && targets[int id] != SEQUENCE_DATA then return "unsupported buffer use"
        let base, length = aggregate.counted f s header
        putwide s base length
      }
    } else if inline_array item.kind then {
      let why = array_value f s imports tree stack t item s.path.slots[local] false
      if why.len != 0 then return why
    } else putwide s s.path.slots[local] s.path.slots[local + input.LOCALS]
  } else {
    if f.entry != 0 then return "runtime needs a local"
    let member = compiler.fold.declaration tree n
    if member < 0 then return "expected a constant"
    let constant = tree.nodes[int tree.definitions[member].node]
    if constant.kind == parse.Global then {
      let offset = int imports.offsets[member]
      if offset == 0 then return "unsupported application global"
      let base = emit f s { op = GLOBAL, ty = PTR, imm = offset - 1 }
      let item = instance.outer t value
      if inline_array item.kind then {
        let why = array_value f s imports tree stack t item base false
        if why.len != 0 then return why
      } else put s (aggregate.read f s base ty)
    } else if constant.kind != parse.Constant then return "expected a constant" else if ty == input.STR then {
      let why = text f s pool tree constant.b false
      if why.len != 0 then return why
    } else {
      if ty != BOOL && !input.numeric ty then return "expected a scalar constant"
      let v = t.values[member]
      if v.state != compiler.fold.FOLDED then return "unchecked constant"
      let bits = if input.floating ty then float_bits (decimal.value v.magnitude) ty else v.magnitude
      put s (emit f s { op = CONST, ty = ty, imm = literal_bits bits (v.negative != 0) })
    }
  }
  ""
}

-- A primitive schema is a single tag. The decoder fills the
-- aligned payload of a cleared optional, then returns its tag.
fn decode_scalar f ref Func, s ref Builder, imports ref Imports, pool ref Pool, kind types.Kind -> str = {
  let ty = scalar kind
  if !input.scalar ty || pool.n >= linker.PROGRAM_MAX then return "unsupported decode"
  let width = input.width ty / 8
  let bytes = take s
  let length = s.extra[s.count]
  if length == 0 then return "expected byte slice"
  extend pool 1
  pool.bytes[pool.n] = compiler.shape.code kind
  let schema = emit f s { op = DATA, ty = PTR, imm = pool.n }
  pool.n = pool.n + 1
  let schema_length = aggregate.literal f s 1
  let base = aggregate.slot f s (2 * width)
  if !aggregate.transfer_bytes f s base 0 (2 * width) imports.clear imports.move then return "decode capacity"
  putwide s schema schema_length
  putwide s bytes length
  put s (aggregate.address f s base width)
  put s (aggregate.literal f s width)
  let zero = aggregate.literal f s 0
  put s zero
  put s zero
  if !invoke f s imports.builtin[input.DECODE] 6 BOOL then return "decode capacity"
  aggregate.store_value f s base (take s)
  put s base
  ""
}

-- A byte message has no schema, attachments or held fields.
-- The first stack holds the byte count and the message body.
fn byte_argument f ref Func, s ref Builder, imports ref Imports, boot int -> int = {
  put s (aggregate.literal f s 0)
  put s (aggregate.literal f s 0)
  if !invoke f s imports.stack 2 layout.FIRST then return 0
  let header = take s
  aggregate.store_value f s header (aggregate.literal f s 0)
  put s boot
  put s header
  put s (emit f s { op = DATA, ty = PTR, imm = 0 })
  for _ in 0..7 { put s (aggregate.literal f s 0) }
  if !invoke f s imports.grants 10 input.UNIT then return 0
  header
}

-- The caller owns the return slot and passes it after the ordinary
-- arguments. Complete the copy before leaving the callee's frame.
-- SSA needs only the aggregate calling convention (layout.FIRST).
-- The byte count comes from the checked source type.
fn return_value f ref Func, s ref Builder, imports ref Imports, dst int, bytes int -> bool = {
  var value = if f.result != input.UNIT then take s else if f.entry == 0 then 0 else s.path.slots[1]
  if dst != 0 then {
    if !aggregate.transfer_bytes f s dst value bytes imports.clear imports.move then return false
    value = dst
  }
  if f.result == input.STR then f.lengths[s.path.current] = s.extra[s.count]
  finish f s RETURN value 0 0
  true
}

-- A store evaluates the value before the index and the base.
-- Once an application path returns, skip its remaining operands
-- and statements. Only an open branch or loop can resume control.
-- Both range bounds run once before entering the header.
-- The condition can itself leave the loop. Always close
-- the frame, even if the test has no fallthrough path.
-- The runtime optimizer compares signed constant words.
-- Only the application path accepts the wider literal types.
-- The discard, if present, sits below the scope restore.
-- A pushed nop produces no value to discard.
-- Execute in program order before reporting entry readiness.
-- Initializer names lead the literal pool in the same order.
-- The initializer can end in nested blocks. Only scope restores
-- may intervene between the zero value and its final store.
-- Do not extend borrowed returns until calls track result roots.
fn lower f ref Func, pool ref Pool, imports ref Imports, tree ref types.Source, t ref types.Table, inferred slice u32, decl parse.Node, entry int, ready int, signature u32, targets slice u32, writes slice u32 -> str = {
  f = Func { entry = entry, result = (if entry == 1 then INT else input.UNIT) }
  if entry == 0 then {
    let word = fault_name tree decl
    if word.len > linker.PROGRAM_MAX - pool.n then return "literal pool capacity"
    extend pool word.len
    f.name = pool.n
    f.length = word.len
    std.blit pool.bytes[pool.n..pool.n + word.len] word
    pool.n = pool.n + word.len
  }
  push f.values Value { }
  var s = Builder { site = 1 }
  let first = reserve f s 0 0
  enter f s first
  var size = 0
  var boot_arg = 0
  var result_addr = 0
  var result_size = 0
  var locals = 0
  var limit = input.LOCALS
  if entry != 0 then {
    locals = 2
    size = runtime_args f s entry
  } else if ready != 0 then {
    boot_arg = emit f s { op = ARG, ty = PTR, imm = 0 }
  } else {
    let result = instance.result t signature
    let output = instance.outer t result
    if instance.stack_sequence output.kind then {
      if !input.scalar (scalar (instance.outer t output.a).kind) then return "unsupported sequence result"
      f.result = layout.FIRST
    } else if inline_array output.kind then {
      result_size = array_size t output
      if result_size == 0 then return "unsupported array result"
      f.result = layout.FIRST
    } else {
      f.result = representation t result
      if f.result == input.STR && (instance.outer t output.a).kind != types.Byte then return "unsupported sequence result"
      if f.result < 0 then return "expected a scalar result"
    }
    let error = parameters f s t signature locals result_size result_addr
    if error.len != 0 then return error
  }
  s.path.slots[0] = emit f s { op = INIT, ty = MEM }
  var homes = arr input.BINDINGS byte
  if ready == 0 && entry == 0 then {
    let issue = copy_parameters f s imports t signature homes[0..homes.len]
    if issue.len != 0 then return issue
  }
  var lastset = arr input.BINDINGS int
  var stack = buffer Step
  var depth = schedule stack 0 decl.c 0 (f.result == input.UNIT)
  var first_initializer = f.nb
  var name = 0
  var message = 0
  if ready != 0 then {
    if imports.grants != 0 then {
      message = byte_argument f s imports boot_arg
      if message == 0 then return "program value capacity"
    }
    depth = instance.save stack depth Step { 0, -1 }
    for i in 0..tree.program.len {
      let member = int tree.program[tree.program.len - 1 - i]
      let node = tree.definitions[member].node
      let data = tree.nodes[int node]
      if data.kind != parse.Global || data.b == 0 then continue
      depth = instance.save stack depth Step { node, member + 1 }
      depth = instance.save stack depth Step { data.b, 0 }
    }
  }
  while depth > 0 {
    depth = depth - 1
    let step = stack[depth]
    if step.node == 0 then {
      if step.phase == -1 then {
        if s.path.current == 0 then continue
        if message != 0 then {
          locals = 1
          s.path.slots[1] = message
          homes[1] = 1
        }
        put s boot_arg
        put s (aggregate.literal f s (if message == 0 then 0 else 4))
        if !invoke f s ready 2 input.UNIT then return "entry call capacity"
        continue
      }
      while locals > step.phase {
        s.path.slots[locals] = 0
        s.path.slots[locals + input.LOCALS] = 0
        locals = locals - 1
      }
      continue
    }
    let n = types.operand tree step.node
    let phase = step.phase
    let token = tree.input.tokens[int n.token]
    let ty = representation t inferred[int step.node]
    if phase < 0 then {
      if s.path.current == 0 then s.count = -1 - phase else {
        if ty != input.UNIT then { let _ = take s }
        if s.failed != 0 || s.count != -1 - phase then return "invalid runtime statement result"
      }
      continue
    }
    if entry == 0 && s.path.current == 0 && n.kind != parse.Global && (phase < 2 || n.kind == parse.Block) then continue
    if entry != 0 && s.path.current == 0 && n.kind != parse.Block && n.kind != parse.Return && phase < 2 then return "unreachable runtime expression"
    match n.kind {
      parse.Block => {
        let child = if phase == 0 then n.b else tree.nodes[phase].next
        if child != 0 then {
          if s.path.current == 0 then return "unreachable runtime statement"
          if phase == 0 && entry == 0 then depth = instance.save stack depth Step { 0, locals }
          if entry == 0 && step.node == decl.c && phase != 0 then s.site = s.site + 1
          let discarded = entry == 0 && ty == INT && depth > 1 && stack[depth - 2].node == step.node && stack[depth - 2].phase < 0
          var last = child
          var pushed = false
          if entry == 0 && tree.nodes[int child].kind == parse.Call then {
            let end, why = batch f s pool tree imports child (ty == INT && !discarded) (step.node == decl.c)
            if why.len != 0 then return why
            if end != 0 then {
              last = end
              pushed = true
            }
          }
          let more = tree.nodes[int last].next != 0
          if more then depth = instance.save stack depth Step { step.node, int last } else if discarded then {
            if s.count != -1 - stack[depth - 2].phase then return "invalid block result"
            stack[depth - 2] = stack[depth - 1]
            depth = depth - 1
          }
          if !pushed then depth = schedule stack depth child s.count (more || discarded)
        }
      }
      parse.Global => {
        if s.path.current != 0 then {
          let base = emit f s { op = GLOBAL, ty = PTR, imm = int imports.offsets[phase - 1] - 1 }
          let item = instance.outer t inferred[int n.b]
          let value = take s
          if inline_array item.kind then {
            if !aggregate.transfer_bytes f s base value (array_size t item) imports.clear imports.move then return "array initializer capacity"
          } else aggregate.store_value f s base value
        }
        let length = (fault_name tree n).len
        for block in first_initializer..f.nb + 1 {
          if f.reasons[block] != 0 then f.origins[block] = name * 256 + length
        }
        first_initializer = f.nb + 1
        name = name + length + 1
      }
      parse.String => {
        if entry != 0 then return "unsupported runtime expression"
        let why = text f s pool tree step.node false
        if why.len != 0 then return why
      }
      parse.Prefix => {
        if entry != 0 then return "unsupported runtime expression"
        if phase == 0 then {
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { n.a, 0 }
        } else {
          let why = lower_prefix f s imports t inferred step n.a token.kind ty targets[int step.node]
          if why.len != 0 then return why
        }
      }
      parse.Name => {
        let why = read_name f s imports pool tree t step.node inferred[int step.node] locals stack[0..depth] targets
        if why.len != 0 then return why
      }
      parse.Integer | parse.Decimal | parse.Unary => {
        let atom, negative = resolve.signed_atom tree.nodes tree.input step.node
        let negate = entry == 0 && token.kind == lex.Minus && (atom.kind != parse.Integer && atom.kind != parse.Decimal || atom.a != 0)
        if token.kind == lex.Bang || negate then {
          if phase == 0 then {
            depth = instance.save stack depth Step { step.node, 1 }
            depth = instance.save stack depth Step { n.a, 0 }
          } else {
            let operand = take s
            if negate && input.floating ty then put s (emit f s { op = FNEG, ty = ty, a = operand }) else if negate then {
              if !input.signed ty then return "unsupported application negation"
              let zero = emit f s { op = CONST, ty = ty }
              checked_integer f s SUB ty zero operand
            } else put s (emit f s { op = NOT, ty = BOOL, a = operand })
            if s.failed != 0 then return "runtime SSA capacity"
          }
          continue
        }
        if !input.numeric ty || entry != 0 && ty != INT && ty != BYTE then return "invalid runtime literal"
        var value = 0
        if n.kind != parse.Unary && atom.a != 0 then {
          let _, v = instance.quantity t tree atom
          if t.error.len != 0 then return "invalid runtime unit"
          value = if input.floating ty then literal_bits (float_bits (decimal.value v.magnitude) ty) false else literal_bits v.magnitude (v.negative != 0)
        } else if input.floating ty then {
          var bits = u64 0
          if atom.kind == parse.Decimal then bits = decimal.read (types.spelling tree atom) (ty == input.F32) else {
            let magnitude, ok = parse.unsigned (types.spelling tree atom) 0xffffffffffffffff
            if !ok then return "invalid integer literal"
            bits = float_bits (float magnitude) ty
          }
          if negative then bits = bits | u64 1 << (if ty == input.F32 then 31 else 63)
          value = literal_bits bits false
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
        let direct = tree.refs[int head.token] != 0
        if !direct && targets[int step.node] != 0 && (instance.outer t inferred[int step.node]).kind == types.Buffer then {
          let why = fill_stack f s imports (int targets[int step.node]) 0 0 0 false
          if why.len != 0 then return why
          continue
        }
        if !direct && inline_array (instance.outer t inferred[int step.node]).kind && (lex.same (types.spelling tree head) "arr" || lex.same (types.spelling tree head) "buffer") then {
          let why = array_value f s imports tree stack[0..depth] t (instance.outer t inferred[int step.node]) 0 false
          if why.len != 0 then return why
          continue
        }
        let printing = !direct && head.kind == parse.Name && lex.same (types.spelling tree head) "print" && pushable tree step.node false == 0
        if direct || printing then {
          let target = if printing then 0 else int targets[int step.node]
          let item = instance.outer t inferred[int step.node]
          let sequence = instance.stack_sequence item.kind
          if target == 1 || target > input.FUNCTIONS || ty < 0 && !inline_array item.kind && !sequence then return "unsupported direct call"
          if phase == 0 then {
            var interrupted = direct && target == 0
            var args = arr 32 u32
            var count = 0
            var id = n.b
            while id != 0 {
              if count == args.len || direct && count == input.PARAMETERS then return "argument capacity"
              args[count] = id
              count = count + 1
              if (instance.outer t inferred[int id]).kind == types.Never then {
                interrupted = true
                break
              }
              id = tree.nodes[int id].next
            }
            if !interrupted then depth = instance.save stack depth Step { step.node, 1 }
            for i in 0..count {
              depth = schedule stack depth args[count - 1 - i] s.count interrupted
            }
          } else if printing then {
            let why = print_values f s imports tree t inferred n.b
            if why.len != 0 then return why
          } else if inline_array item.kind then {
            let bytes = array_size t item
            if bytes == 0 then return "unsupported array result"
            put s (aggregate.slot f s bytes)
            if !invoke f s target (int (boot.count tree n.b) + 1) layout.FIRST then return "call capacity"
            let base = take s
            let why = array_value f s imports tree stack[0..depth] t item base false
            if why.len != 0 then return why
          } else if !invoke f s target (int (boot.count tree n.b)) (if sequence then layout.FIRST else ty) then return "call capacity" else if sequence && int writes[int step.node] > tree.nodes.len then {
            let header = take s
            let element = scalar (instance.outer t item.a).kind
            let why = fill_stack f s imports (int writes[int step.node] - tree.nodes.len) element header (aggregate.read f s header INT) false
            if why.len != 0 then return why
            let base, length = aggregate.counted f s (take s)
            putwide s base length
          }
        } else {
          if head.kind != parse.Name then return "unsupported application call"
          let word = types.spelling tree head
          let op = service word
          if lex.same word "decode" then {
            let result = instance.outer t inferred[int step.node]
            let arg = tree.nodes[int n.b].next
            if arg == 0 || result.kind != types.Optional then return "unsupported decode"
            if phase == 0 then {
              depth = instance.save stack depth Step { step.node, 1 }
              depth = instance.save stack depth Step { arg, 0 }
            } else {
              let why = decode_scalar f s imports pool (instance.outer t result.a).kind
              if why.len != 0 then return why
            }
          } else if lex.same word "push" || lex.same word "trim" then {
            let why = buffer_op f s imports tree t inferred n stack depth step locals
            if why.len != 0 then return why
          } else if op == input.PRINT then {
            let why = text f s pool tree n.b true
            if why.len != 0 then return why
            if !invoke f s imports.builtin[input.OUT] 1 input.UNIT then return "call capacity"
          } else if op != 0 && n.b == 0 then {
            if !invoke f s imports.builtin[op] 0 INT then return "call capacity"
          } else if phase == 0 then {
            if op == 0 && !lex.same word "exit" then {
              if !input.numeric ty || scalar (types.scalar word) != ty then return "unsupported application call"
              if !input.numeric (scalar (instance.outer t inferred[int n.b]).kind) then return "unsupported conversion operand"
            }
            depth = instance.save stack depth Step { step.node, 1 }
            depth = instance.save stack depth Step { n.b, 0 }
          } else if op != 0 || lex.same word "exit" then {
            let callee = if op != 0 then imports.builtin[op] else imports.quit
            if !invoke f s callee 1 ty then return "call capacity"
          } else {
            let operand = take s
            convert f s ty operand
          }
        }
      }
      parse.Panic => {
        if entry != 0 then return "unsupported runtime expression"
        if phase == 0 then {
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { n.a, 0 }
        } else {
          if !invoke f s imports.builtin[input.OUT] 1 input.UNIT then return "call capacity"
          finish f s TRAP 0 0 0
          s.path.current = 0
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
          put s (if entry == 0 then s.extra[s.count] else size)
        }
      }
      parse.Let => {
        if entry != 0 then return "unsupported runtime expression"
        let item = instance.outer t inferred[int n.b]
        if instance.stack_sequence item.kind then {
          if phase == 0 then {
            let operand, error = sequence_operand tree t inferred targets n.b item.kind
            if error.len != 0 then return error
            if operand != 0 then {
              depth = instance.save stack depth Step { step.node, 1 }
              depth = instance.save stack depth Step { operand, 0 }
              continue
            }
          }
          if locals == limit then return "local capacity"
          let why = place_sequence f s imports tree t inferred n item (int targets[int step.node]) locals 0
          if why.len != 0 then return why
          locals = locals + 1
          homes[locals] = byte targets[int step.node]
          lastset[locals] = int writes[int n.b]
          s.path.slots[locals] = take s
        } else if phase == 0 then {
          if tree.nodes[int n.a].next != 0 || (if inline_array item.kind then array_size t item == 0 else representation t inferred[int n.b] <= input.UNIT) then return "unsupported local"
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { n.b, 0 }
        } else {
          if locals == limit then return "local capacity"
          locals = locals + 1
          lastset[locals] = if inline_array item.kind then 0 else int writes[int n.b]
          let value = take s
          if inline_array item.kind then {
            if tree.input.tokens[int tree.nodes[int n.a].token].kind == lex.Blank then continue
            let bytes = array_size t item
            let base = aggregate.slot f s bytes
            if !aggregate.transfer_bytes f s base value bytes imports.clear imports.move then return "array binding capacity"
            s.path.slots[locals] = base
          } else {
            s.path.slots[locals] = value
            s.path.slots[locals + input.LOCALS] = s.extra[s.count]
          }
        }
      }
      parse.Index | parse.Assign => {
        let storing = n.kind == parse.Assign
        let place = if storing then types.operand tree n.a else n
        if entry == 0 && storing && place.kind == parse.Name then {
          if (instance.through t inferred[int n.a]).kind == types.Array then return "unsupported array assignment"
          if phase == 0 && (instance.outer t inferred[int n.a]).kind == types.Buffer && (instance.outer t inferred[int n.b]).kind == types.Buffer then {
            let slot = tree.refs[int place.token]
            if slot <= 0x80000000 || slot > 0x80000000 + u32 locals then return "expected local buffer"
            let local = int (slot - 0x80000000)
            let why = place_sequence f s imports tree t inferred n (instance.outer t inferred[int n.b]) (int homes[local]) locals s.path.slots[local]
            if why.len != 0 then return why
            s.path.slots[local] = take s
            continue
          }
          if phase == 0 then {
            depth = instance.save stack depth Step { step.node, 1 }
            depth = instance.save stack depth Step { n.b, 0 }
          } else {
            let slot = tree.refs[int place.token]
            let value = take s
            let item = instance.outer t inferred[int n.b]
            var base = 0
            if slot > 0x80000000 && slot <= 0x80000000 + u32 locals then {
              let local = int (slot - 0x80000000)
              if !inline_array item.kind then {
                s.path.slots[local] = value
                s.path.slots[local + input.LOCALS] = s.extra[s.count]
                continue
              }
              base = s.path.slots[local]
            } else {
              let member = compiler.fold.declaration tree place
              if member < 0 || imports.offsets[member] == 0 then return "unsupported application global"
              base = emit f s { op = GLOBAL, ty = PTR, imm = int imports.offsets[member] - 1 }
            }
            if inline_array item.kind then {
              if !aggregate.transfer_bytes f s base value (array_size t item) imports.clear imports.move then return "array store capacity"
            } else aggregate.store_value f s base value
          }
        } else if phase == 0 then {
          if place.kind != parse.Index then return "expected index"
          let index = tree.nodes[int place.b]
          if entry == 0 then {
            let seq = instance.through t inferred[int place.a]
            if !instance.stack_sequence seq.kind && !inline_array seq.kind && (storing && seq.kind != types.View || representation t inferred[int place.a] != input.STR) then return "expected scalar sequence"
          }
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { place.a, 0 }
          if index.kind == parse.Range then {
            if entry != 0 then return "expected runtime byte index"
            depth = instance.save stack depth Step { index.b, 0 }
            depth = instance.save stack depth Step { index.a, 0 }
          } else depth = instance.save stack depth Step { place.b, 0 }
          if storing then depth = instance.save stack depth Step { n.b, 0 }
        } else {
          let base = take s
          if entry == 0 then {
            let length = s.extra[s.count]
            let seq = instance.through t inferred[int place.a]
            let element = scalar (instance.outer t seq.a).kind
            let stride = input.width element / 8
            if tree.nodes[int place.b].kind == parse.Range then aggregate.subrange f s base length stride else {
              let ptr = aggregate.element f s base length stride
              if storing then aggregate.store_value f s ptr (take s) else put s (aggregate.read f s ptr element)
            }
          } else {
            let index = take s
            if storing && (entry == 1 || base != s.path.slots[1]) then return "invalid runtime destination"
            byte_access f s base index size storing
          }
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
            if !input.numeric ty then return "unsupported application arithmetic"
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
            if input.floating ty then {
              if kind != ADD && kind != SUB && kind != MUL && kind != DIV then return "unsupported floating operation"
              put s (emit f s { op = kind, ty = ty, a = left, b = right })
            } else checked_integer f s kind ty left right
          }
        } else if phase == 1 then {
          let fixed = entry == 0 && inline_array (instance.outer t inferred[int step.node]).kind
          if ty < 0 && !fixed then return "unsupported runtime branch result"
          s.top = instance.save s.frames s.top Frame { }
          if entry == 0 && n.kind == parse.If && (instance.outer t inferred[int n.a]).kind == types.Optional then put s (aggregate.read f s (take s) BOOL)
          branch f s s.frames[s.top - 1] (if fixed then layout.FIRST else ty)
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
          if s.path.current != 0 && s.frames[s.top].ty == layout.FIRST then {
            let base = take s
            let why = array_value f s imports tree stack[0..depth] t (instance.outer t inferred[int step.node]) base true
            if why.len != 0 then return why
          }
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
          loophead f s s.frames[s.top - 1] 0 lastset (int writes[int step.node])
          depth = instance.save stack depth Step { step.node, 3 }
          depth = instance.save stack depth Step { step.node, 2 }
          if n.kind == parse.Loop then put s (emit f s { op = CONST, ty = BOOL, imm = 1 }) else depth = instance.save stack depth Step { n.a, 0 }
        } else if phase == 2 then {
          if s.path.current != 0 then {
            let cond = take s
            looptest f s s.frames[s.top - 1] cond
          }
          depth = loop_body f s tree imports (if n.kind == parse.Loop then n.a else n.b) stack depth
          if depth < 0 then return "call capacity"
        } else {
          s.top = s.top - 1
          endfor f s s.frames[s.top]
          if phase == 4 && s.path.current != 0 && !invoke f s imports.builtin[input.FLUSH] 0 input.UNIT then return "call capacity"
        }
      }
      parse.For => {
        if phase == 0 then {
          let range = tree.nodes[int n.a]
          if locals == limit then return "local capacity"
          depth = instance.save stack depth Step { step.node, 1 }
          if range.kind == parse.Range then {
            depth = instance.save stack depth Step { range.b, 0 }
            depth = instance.save stack depth Step { range.a, 0 }
          } else {
            if entry != 0 then return "unsupported runtime loop"
            let seq = instance.through t inferred[int n.a]
            if !instance.stack_sequence seq.kind && !inline_array seq.kind && representation t inferred[int n.a] != input.STR then return "expected scalar iterable"
            depth = instance.save stack depth Step { n.a, 0 }
          }
        } else if phase == 1 then {
          locals = locals + 1
          lastset[locals] = 0
          s.top = instance.save s.frames s.top Frame { }
          let start = if entry == 0 then int writes[int step.node] else int tree.nodes[int n.b].token
          if tree.nodes[int n.a].kind == parse.Range then {
            let hi = take s
            s.path.slots[locals] = take s
            loophead f s s.frames[s.top - 1] locals lastset start
            let cond = emit f s { op = LT, ty = BOOL, a = s.path.slots[locals], b = hi }
            looptest f s s.frames[s.top - 1] cond
          } else {
            let seq = instance.through t inferred[int n.a]
            let slot = tree.refs[int tree.nodes[int n.a].token]
            let local = if tree.nodes[int n.a].kind == parse.Name && slot > 0x80000000 then int (slot - 0x80000000) else 0
            if locals == limit then return "local capacity"
            lastset[limit] = 0
            if !iterate f s seq (scalar (instance.outer t seq.a).kind) local locals limit lastset start then return "invalid iterable"
            limit = limit - 1
          }
          depth = instance.save stack depth Step { step.node, 2 }
          depth = loop_body f s tree imports n.b stack depth
          if depth < 0 then return "call capacity"
        } else {
          s.top = s.top - 1
          endfor f s s.frames[s.top]
          if phase == 4 && s.path.current != 0 && !invoke f s imports.builtin[input.FLUSH] 0 input.UNIT then return "call capacity"
          if tree.nodes[int n.a].kind != parse.Range then limit = limit + 1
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
          let optional = (instance.outer t inferred[int n.a]).kind == types.Optional
          guard f s (if optional then aggregate.read f s condition BOOL else condition) true 3
        }
      }
      parse.Return => {
        if phase == 0 && n.a != 0 then {
          depth = instance.save stack depth Step { step.node, 1 }
          depth = instance.save stack depth Step { n.a, 0 }
        } else if s.path.current != 0 then {
          if !return_value f s imports result_addr result_size then return "return capacity"
          s.path.current = 0
        }
      }
      _ => return if entry == 0 then "unsupported application expression" else "unsupported runtime expression"
    }
    if s.failed != 0 then return "runtime SSA capacity"
    if s.top > f.depth then f.depth = s.top
    if s.count > f.operands then f.operands = s.count
  }
  if s.path.current != 0 then {
    if !return_value f s imports result_addr result_size then return "return capacity"
  }
  if s.top != 0 || s.path.current != 0 && s.count != 0 || s.failed != 0 then return "invalid runtime result"
  f.peak = f.nv
  if f.storage > 0 then aggregate.copies f imports.move imports.clear None result_addr result_size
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
  var pool = Pool { }
  var imports = Imports { }
  for entry in 1..4 {
    let decl = tree.nodes[int entries[entry - 1]]
    let why = lower f pool imports tree t inferred[0..inferred.len] decl entry 0 0 calls[0..0] calls[0..0]
    if why.len != 0 then return 0, why
    let err = optimize f 3
    if err.len != 0 then return 0, err
    if !arm64.emit page f true then return 0, "runtime encoding failed"
  }
  if !linker.runtime target dst[0..page.size] then return 0, "invalid standalone runtime"
  return page.size, ""
}
