-- A binding is a one-based declaration token for globals or a
-- one-based scope slot with the high bit set for locals.
-- Variant references reach the enclosing enum, but keep their own token.
type Op = enum#byte Visit#0 | List#1 | Arguments#2 | Local#3 | Locals#4 | Restore#5 | Callback#6 | Params#7 | TypeArgs#8 | TypeArg#9 | Kind#10 | TypeWord#11 | SourceOperand#12 | ProgramOperand#13 | BinaryOperand#14 | Head#15 | RestoreOperand#16 | BindValue#17 | Print#18 | Actuals#19 | Blocks#20 | Values#21 | Selected#22 | RestoreBlock#23 | RestoreImports#24 | Uses#25

type Task = rec op Op, id u32
type Work = rec top int, tasks buffer Task

-- The manifest follows one argument at a time. Folding already
-- knows the whole call site. Both choose the argument only when
-- a projection reaches a specific formal parameter.
type Cursor = rec first u32, end u32, next u32

type Input = rec
  node u32,
  depth int,
  start int,
  count int

const LOCALS int = 4096

-- Each nested argument block can reserve a position for it
-- without consuming a checked binding. See lang/check.h.
const POSITIONS int = LOCALS + 64

-- An expected argument type has the bindings at its call site.
-- A callback is checked there after all ordinary arguments.
-- Link its plain returns while walking the lexical scope.
type Origin = rec
  site u32,
  literal u32,
  inputs u32,
  output u32,
  kind types.Kind,
  selector u32,
  prior u32,
  first u32,
  last u32

type Scope = rec
  memory cap Memory,
  refs view u32 in memory,
  locals arr POSITIONS u32,
  values arr POSITIONS u32,
  count int,
  current u32,
  operand Op,
  with_children bool,
  exhausted bool,
  reached int,
  used int,
  ordinary int,
  parameters u64,
  nominal u32,
  elements u32,
  whole u32,
  remaining int,
  applications arr 64 u32,
  levels int,
  collect bool,
  all_text bool,
  imports int,
  last u32,
  origins buffer Origin

fn create tokens int -> Scope = {
  let memory = try memcreate ((tokens * 8 + 4095) / 4096 * 4096)
  let refs = try map u32 memory
  Scope { memory = memory, refs = refs }
}

fn push_task w ref Work, op Op, id u32 = {
  if id == 0 && op != Restore && op != RestoreOperand && op != RestoreBlock && op != RestoreImports then return
  if w.top == w.tasks.len then push w.tasks Task { op, id } else w.tasks[w.top] = Task { op, id }
  w.top = w.top + 1
}

-- A single source edge can be both an ordinary call and a named
-- program. sourceof alone needs no executable code from its target.
const LIVE byte = 1

const PROGRAM byte = 2
const BINARY byte = 4
const CALLED byte = 8
const CONDITIONAL byte = 16
const NESTED_PROGRAM byte = 32

fn reach r ref Scope, s ref snapshot.Snapshot, owner u32, op Op = {
  if owner == 0 then return
  let i = int owner - 1
  if s.definitions[i].mark != r.current then {
    s.definitions[i].mark = r.current
    if r.collect then {
      s.definitions[i].reverse = r.last
      r.last = owner
    }
    r.reached = r.reached + 1
    s.definitions[i].roles = 0
  }
  var role = match op {
    SourceOperand => byte 0
    ProgramOperand => PROGRAM
    Selected => CONDITIONAL
    BinaryOperand => BINARY | LIVE
    Head => CALLED | LIVE
    _ => LIVE
  }
  if r.operand == SourceOperand || op == SourceOperand then return
  if r.operand == ProgramOperand then {
    role = if op == ProgramOperand then NESTED_PROGRAM else CONDITIONAL
  }
  if s.definitions[i].roles == 0 then {
    s.definitions[i].position = u16 r.used
    r.used = r.used + 1
  }
  if role & LIVE != 0 && s.definitions[i].roles & LIVE == 0 then {
    s.definitions[i].ordinary = u16 r.ordinary
    r.ordinary = r.ordinary + 1
  }
  s.definitions[i].roles = s.definitions[i].roles | role
}

fn local r ref Scope, p ref parse.Parser, input ref parse.Input, word str -> u32 = {
  var i = r.count
  while i > 0 {
    i = i - 1
    let n = p.nodes[int r.locals[i]]
    if n.kind == parse.Block then {
      if lex.same word "it" then return 0x80000000 | u32 (i + 1)
    } else if lex.same word (parse.spelling input (int n.token)) then return 0x80000000 | u32 (i + 1)
  }
  0
}

fn implicit r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, input ref parse.Input, name str = {
  let sym = bind.lookup b s input name
  reach r s sym.owner Visit
}

fn signed_atom nodes slice parse.Node, input ref parse.Input, id u32 -> parse.Node, bool = {
  var n = nodes[int id]
  var negative = false
  while n.kind == parse.Unary && input.tokens[int n.token].kind == lex.Minus {
    negative = !negative
    n = nodes[int n.a]
  }
  return n, negative
}

fn literal nodes slice parse.Node, input ref parse.Input, id u32 -> bool = {
  let n, _ = signed_atom nodes input id
  (n.kind == parse.Integer || n.kind == parse.Decimal) && n.a == 0
}

-- A nonliteral operand supplies the type of a literal on its left.
fn first_operand p ref parse.Parser, input ref parse.Input, n parse.Node -> u32 = {
  if n.kind == parse.Binary && literal p.nodes[0..p.nodes.len] input n.a && !literal p.nodes[0..p.nodes.len] input n.b then n.b else n.a
}

fn variable input ref parse.Input, n parse.Node -> bool = {
  if n.kind != parse.NamedType || n.a != 0 || n.token == 0 || input.tokens[int n.token - 1].kind == lex.Full then return false
  let word = parse.spelling input (int n.token)
  word.len == 1 && lex.upper word[0]
}

-- Expressions which pass the same context into one or more tails.
-- Keep any remaining arms until the current result is consumed.
fn tails p ref parse.Parser, start u32, other ref buffer u32, count int -> u32, int = {
  var top = count
  var id = start
  loop {
    let n = p.nodes[int id]
    match n.kind {
      parse.If | parse.IfLet => {
        if n.c == 0 then return id, top
        top = instance.save other top n.c
        id = n.b
      }
      parse.Match => id = n.b
      parse.Select => id = n.a
      parse.Arm | parse.Case => {
        if n.next != 0 then top = instance.save other top n.next
        id = if n.kind == parse.Arm then n.b else n.c
      }
      parse.Block => {
        id = n.b
        while p.nodes[int id].next != 0 { id = p.nodes[int id].next }
      }
      _ => return id, top
    }
  }
}

-- A jump supplies no type argument. Follow the tails of both arms
-- before letting a later argument bind the same signature letter.
fn supplies p ref parse.Parser, start u32 -> bool = {
  var other = buffer u32
  var top = 0
  var id = start
  loop {
    let leaf, end = tails p id other top
    match p.nodes[int leaf].kind {
      parse.Return | parse.Break | parse.Continue | parse.Loop | parse.Panic => {
        if end == 0 then return false
        top = end - 1
        id = other[top]
      }
      _ => return true
    }
  }
}

-- An inferred tuple has no declared result names. Its selectors
-- carry a position instead of a syntax node.
fn selection p ref parse.Parser, selector u32 -> parse.Node = {
  if selector >= 0x80000000 then return parse.Node { }
  p.nodes[int selector]
}

-- Keep a destructuring name as a selector until we reach the
-- producing call or comma expression, even through branches.
-- A declared result can project the same position out of a block.
fn component r ref Scope, p ref parse.Parser, input ref parse.Input, selector u32 -> int = {
  if selector >= 0x80000000 then return int (selector & 0x7fffffff)
  let name = p.nodes[int selector]
  if name.kind != parse.Name then {
    if selector == 0 then return -1
    let position = r.refs[input.tokens.len + int name.token]
    if position == 0 || position > 32 then return -1
    return int position - 1
  }
  let binding_id = r.refs[input.tokens.len + int name.token]
  if binding_id >= 0x80000000 then return -1
  let parent = p.nodes[int binding_id]
  if parent.kind != parse.Let then return -1
  var index = 0
  var id = parent.a
  while id != 0 && id != selector {
    index = index + 1
    id = p.nodes[int id].next
  }
  if id == 0 then -1 else index
}

-- Follow the selected result before substituting its letters.
-- Indexing an arr 1 T result can demand T after leaving the call.
fn result r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, site u32, selectors ref buffer u32, depth int -> u32, int = {
  let call = invocation p.nodes[0..p.nodes.len] p.nodes[int site]
  let member = declaration b s p input p.nodes[int call.a]
  if member == 0 then return 0, depth
  let f = p.nodes[int s.definitions[int member - 1].node]
  if f.kind != parse.Function then return 0, depth
  var out = f.b
  var top = depth
  if depth != 0 && p.nodes[int out].next != 0 then {
    let index = component r p input selectors[depth - 1]
    if index >= 0 then {
      top = depth - 1
      for _ in 0..index { out = p.nodes[int out].next }
    }
  }
  if depth == 0 && p.nodes[int out].next != 0 then {
    r.whole = out
    if r.levels == r.applications.len then return 0, top
    r.applications[r.levels] = site
    r.levels = r.levels + 1
    return 0, top
  }
  if out != 0 && mentions p input out "" false then {
    if r.levels == r.applications.len then return 0, top
    r.applications[r.levels] = site
    r.levels = r.levels + 1
  }
  return out, top
}

fn named nodes slice parse.Node, input ref parse.Input, first u32, name str -> u32 = {
  var id = first
  while id != 0 && !lex.same name (parse.spelling input (int nodes[int id].token)) {
    id = nodes[int id].next
  }
  id
}

-- Records select by field name. A binder selects by position in
-- the matched variant, independent of its local spelling.
fn projection r ref Scope, p ref parse.Parser, input ref parse.Input, body parse.Node, selector u32 -> u32 = {
  if selector >= 0x80000000 then return 0
  let token = int p.nodes[int selector].token
  if body.kind == parse.Record then return named p.nodes[0..p.nodes.len] input body.a (parse.spelling input token)
  if p.nodes[int selector].kind != parse.Name then return 0
  let binder = r.refs[input.tokens.len + token]
  if binder >= 0x80000000 then return 0
  let arm = p.nodes[int binder]
  if arm.kind != parse.Arm then return 0
  let variant = named p.nodes[0..p.nodes.len] input body.a (parse.spelling input (int arm.token))
  var field = p.nodes[int variant].a
  var name = arm.a
  while field != 0 && name != 0 && name != selector {
    field = p.nodes[int field].next
    name = p.nodes[int name].next
  }
  if name == selector then field else 0
}

-- In the element position of arr 1 (Item bool), the parser
-- represents the type application as a call.
fn application p ref parse.Parser, site parse.Node -> parse.Node = {
  if site.kind != parse.Call then return site
  var head = p.nodes[int site.a]
  head.kind = parse.NamedType
  head.b = site.b
  head
}

-- Search a single type argument, including its nested applications.
-- An empty word asks about any free letter. Only a whole argument
-- list follows siblings of the starting type.
fn mentions p ref parse.Parser, input ref parse.Input, start u32, word str, list bool -> bool = {
  var siblings = arr 64 u32
  var top = 0
  var id = start
  while id != 0 {
    let n = p.nodes[int id]
    if variable input n && (word.len == 0 || lex.same word (parse.spelling input (int n.token))) then return true
    if (list || id != start) && n.next != 0 then {
      if top == siblings.len then return false
      siblings[top] = n.next
      top = top + 1
    }
    id = if n.kind == parse.Fixed || n.kind == parse.NamedType then n.b else if n.kind == parse.Constructor then n.a else 0
    if id == 0 && top != 0 then {
      top = top - 1
      id = siblings[top]
    }
  }
  false
}

fn callback b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, id u32 -> parse.Node = {
  var ty = p.nodes[int id]
  for _ in 0..s.definitions.len {
    if ty.kind != parse.NamedType then break
    let owner = declaration b s p input ty
    if owner == 0 then break
    let decl = p.nodes[int s.definitions[int owner - 1].node]
    if decl.kind != parse.Type then break
    ty = p.nodes[int decl.a]
  }
  if ty.kind == parse.FunctionType then ty else parse.Node { }
}

-- The origin of a block parameter includes the particular application
-- that bound any letters in its type. Only earlier blocks can supply it.
fn callback_input p ref parse.Parser, block Origin, binding_id u32 -> u32 = {
  var name = p.nodes[int block.literal].a
  var ty = block.inputs
  while name != 0 && name != binding_id {
    name = p.nodes[int name].next
    ty = p.nodes[int ty].next
  }
  ty
}

-- Follow the path to a letter through a field or parameter type.
-- Apply the same projections to its initializer or actual argument.
fn infer b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, start u32, word str, value u32, selectors ref buffer u32, depth int -> u32, int = {
  var id = start
  var top = depth
  loop {
    let ty = p.nodes[int id]
    let name = parse.spelling input (int ty.token)
    if variable input ty then {
      if lex.same name word then {
        var lo = depth
        var hi = top - 1
        while lo < hi {
          let tmp = selectors[lo]
          selectors[lo] = selectors[hi]
          selectors[hi] = tmp
          lo = lo + 1
          hi = hi - 1
        }
        return value, top
      }
      break
    }
    if ty.kind == parse.Fixed || ty.kind == parse.Constructor then {
      if !lex.same name "opt" && !lex.same name "ref" && !lex.same name "link" && !lex.same name "obj" && !lex.same name "opened" && !lex.same name "packed" then {
        top = instance.save selectors top id
      }
      id = if ty.kind == parse.Fixed then ty.b else ty.a
    } else if ty.kind == parse.NamedType && ty.b != 0 then {
      let owner = declaration b s p input ty
      if owner == 0 then break
      var param = p.nodes[int s.definitions[int owner - 1].node].b
      var arg = ty.b
      while param != 0 && arg != 0 {
        if mentions p input arg word false then break
        param = p.nodes[int param].next
        arg = p.nodes[int arg].next
      }
      if param == 0 || arg == 0 then break
      top = instance.save selectors top param
      id = arg
    } else break
  }
  0, depth
}

fn infer_result r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, formal u32, word str, value u32, skip u32, selectors ref buffer u32, depth int -> u32, int, u32 = {
  let out = (callback b s p input formal).b
  var item = out
  var position = u32 1
  while item != 0 && position <= skip {
    position = position + 1
    item = p.nodes[int item].next
  }
  while item != 0 {
    let source, top = infer b s p input item word value selectors depth
    if source != 0 then {
      let ty = p.nodes[int item]
      let optional = ty.kind == parse.Constructor && lex.same (parse.spelling input (int ty.token)) "opt"
      let retry = if optional then position else u32 0
      if p.nodes[int out].next == 0 then return source, top, retry
      r.refs[input.tokens.len + int p.nodes[int item].token] = position
      return source, instance.save selectors top item, retry
    }
    item = p.nodes[int item].next
    position = position + 1
  }
  0, depth, 0
}

-- A divergent optional payload can leave a letter unbound. Resume
-- within the tuple before moving to later returns and callbacks.
-- Keep the block and its return cursor together. A zero exit is
-- the tail expression. A zero position marks an ordinary argument.
type Retry = rec
  node u32,
  field u32,
  exit_id u32,
  position u32

fn initializers p ref parse.Parser, input ref parse.Input, decl parse.Node, site parse.Node -> u32 = {
  let body = p.nodes[int decl.a]
  if body.kind != parse.Enumeration then return body.a
  let variant = named p.nodes[0..p.nodes.len] input body.a (parse.spelling input (int site.token))
  p.nodes[int variant].a
}

-- Resolve one letter at a time. A construction infers it from the
-- first producing initializer, even when we are looking at a different
-- variant. Follow the same element or type parameter on that value.
-- Ordinary arguments bind letters before any block, even when
-- written last. Only an unbound letter needs the block's result.
-- Like finish_call, use the result context only after all the
-- arguments failed to bind this letter. A callback's inputs
-- must already be known when that callback is checked.
-- An unresolved formal supplies no context. A prior arm can
-- still determine the result inside that argument.
-- A construction takes its type arguments from context first.
-- An unbound outer letter leaves the initializer list to try.
fn actual_type r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, application_id u32, word str, resume_at Retry, selectors ref buffer u32, depth int -> u32, int, Retry = {
  var stop = u32 0
  var caller = application_id
  if caller >= 0x80000000 then {
    let context = r.origins[int (caller & 0x7fffffff)]
    caller = context.site
    stop = context.literal
  }
  var site = invocation p.nodes[0..p.nodes.len] p.nodes[int caller]
  if site.kind == parse.Block then {
    stop = caller
    let tag = r.refs[input.tokens.len + int site.token]
    site = p.nodes[int r.origins[int (tag & 0x7fffffff)].site]
  }
  let head = if site.kind == parse.Call then p.nodes[int site.a] else site
  let member = declaration b s p input head
  if member == 0 then return 0, depth, Retry { }
  let d = s.definitions[int member - 1]
  let decl = p.nodes[int d.node]
  if decl.kind == parse.Function && decl.c == 0 && typed_device input.source[d.name..d.end] then return site.b, depth, Retry { }
  if decl.kind != parse.Function && (site.kind == parse.NamedType || site.kind == parse.Call) then {
    var param = decl.b
    var arg = site.b
    while param != 0 && arg != 0 {
      if lex.same word (parse.spelling input (int p.nodes[int param].token)) then return arg, depth, Retry { }
      param = p.nodes[int param].next
      arg = p.nodes[int arg].next
    }
    return 0, depth, Retry { }
  }
  let fields = if decl.kind == parse.Function then decl.a else initializers p input decl site
  var init = if decl.kind == parse.Function then site.b else site.a
  let expected = if stop == 0 && p.nodes[int caller].kind == parse.Call && decl.kind == parse.Function && decl.b != 0 && p.nodes[int decl.b].next == 0 then r.refs[input.tokens.len + int head.token] else u32 0
  var field = fields
  let resuming = resume_at.position != 0
  var blocks = resuming
  var ready = resume_at.node == 0 || resume_at.node == caller
  if site.kind == parse.Construct && resume_at.node == 0 then {
    let want = r.refs[input.tokens.len + int site.token]
    if want != 0 then {
      let param = named p.nodes[0..p.nodes.len] input decl.b word
      if param != 0 then {
        let top = instance.save selectors depth param
        let retry = if want >= 0x80000000 && init != 0 then Retry { node = caller } else Retry { }
        return want, top, retry
      }
    }
  }
  while !resuming && init != 0 {
    if init == stop && (decl.kind != parse.Function || p.nodes[int stop].kind != parse.Block) then {
      blocks = false
      break
    }
    let current = init
    let item = p.nodes[int init]
    if item.kind == parse.Named then field = named p.nodes[0..p.nodes.len] input fields (parse.spelling input (int item.token))
    if field == 0 then break
    let value = if item.kind == parse.Named then item.a else init
    let id = p.nodes[int field].a
    field = p.nodes[int field].next
    init = item.next
    if decl.kind == parse.Function && item.kind == parse.Block then {
      blocks = true
      continue
    }
    if !ready then {
      ready = current == resume_at.node
      continue
    }
    if !supplies p value then continue
    let source, top = infer b s p input id word value selectors depth
    if source != 0 then {
      let ty = p.nodes[int id]
      let optional = ty.kind == parse.Constructor && lex.same (parse.spelling input (int ty.token)) "opt"
      return source, top, if optional && (init != 0 || blocks || expected != 0) then Retry { node = current } else Retry { }
    }
  }
  if blocks then {
    field = if resuming then resume_at.field else fields
    init = if resuming then resume_at.node else site.b
    while init != 0 && init != stop && field != 0 {
      let arg = p.nodes[int init]
      if arg.kind == parse.Block then {
        let tag = r.refs[input.tokens.len + int arg.token]
        if tag >= 0x80000000 then {
          let block = r.origins[int (tag & 0x7fffffff)]
          var exit_id = if init == resume_at.node then resume_at.exit_id else block.first
          var skip = if init == resume_at.node then resume_at.position else u32 0
          loop {
            let value = if exit_id == 0 then init else p.nodes[int exit_id].a
            if supplies p value then {
              let source, top, retry = infer_result r b s p input p.nodes[int field].a word value skip selectors depth
              if source != 0 then return source, top, if retry != 0 then Retry { init, field, exit_id, retry } else Retry { }
            }
            if exit_id == 0 then break
            skip = 0
            exit_id = r.refs[input.tokens.len + int p.nodes[int exit_id].token]
          }
        }
      }
      field = p.nodes[int field].next
      init = arg.next
    }
  }
  if application_id >= 0x80000000 then {
    let context = r.origins[int (application_id & 0x7fffffff)]
    if context.selector == 0 && context.prior != 0 then {
      let source, top = infer b s p input context.output word context.prior selectors depth
      return source, top, Retry { }
    }
  }
  if expected != 0 then {
    let source, top = infer b s p input decl.b word expected selectors depth
    return source, top, Retry { }
  }
  0, depth, Retry { }
}

-- Visit the arguments of the terminal type with the enclosing
-- substitutions still in effect. An inferred construction supplies
-- the bindings for its own parameters. An explicit application
-- supplies the arguments as written in its parent.
fn delayed r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, remaining int = {
  if r.levels == 0 then return
  let application = r.applications[r.levels - 1]
  if application >= 0x80000000 then return
  let site = invocation p.nodes[0..p.nodes.len] p.nodes[int application]
  if site.kind == parse.Construct then {
    let member = declaration b s p input site
    if member != 0 then r.whole = p.nodes[int s.definitions[int member - 1].node].b
  } else {
    r.whole = site.b
    r.levels = r.levels - 1
  }
  r.remaining = remaining
}

-- In expression syntax the array count and nested type words
-- are siblings. Consume one dimension at a time.
fn sequence b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, head parse.Node, first u32 -> parse.Node = {
  var n = head
  n.kind = parse.Constructor
  n.a = first
  let word = parse.spelling input (int head.token)
  if lex.same word "arr" || lex.same word "buffer" then {
    let count = p.nodes[int first]
    let member = declaration b s p input count
    if count.kind == parse.Integer || member != 0 && p.nodes[int s.definitions[int member - 1].node].kind == parse.Constant then {
      n.kind = parse.Fixed
      n.b = count.next
    }
  }
  n
}

-- A letter in an expression like arr 1 T belongs to the enclosing
-- function. Find the formal and project its actual argument just
-- as for a letter in the result of a generic call.
fn binding r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, token u32, word str, selectors ref buffer u32, depth int -> u32, int = {
  let index = types.member s.definitions[0..s.definitions.len] token
  let decl = p.nodes[int s.definitions[index].node]
  if decl.kind != parse.Function then return 0, depth
  var param = decl.a
  var slot = u32 1
  while param != 0 && slot <= 32 {
    let value, top = infer b s p input p.nodes[int param].a word slot selectors depth
    if value != 0 then return value, top
    param = p.nodes[int param].next
    slot = slot + 1
  }
  param = decl.a
  slot = 1
  while param != 0 && slot <= 32 {
    let value, top, _ = infer_result r b s p input p.nodes[int param].a word slot 0 selectors depth
    if value != 0 then return value, top
    param = p.nodes[int param].next
    slot = slot + 1
  }
  0, depth
}

-- A call can bind T to a whole optional value. Only a formal
-- opt T looks through the tag. When its payload never returns,
-- resume inference at the next argument in that same application.
type Alternative = rec
  node u32,
  next Retry,
  remaining int,
  elements u32,
  start int,
  split int,
  end int

-- The first arm can consume a caller frame or project through
-- another application. Resume the next arm with the original path.
fn alternative r ref Scope, paths ref buffer u32, selectors slice u32, remaining int, node u32, next Retry -> Alternative = {
  let start = paths.len
  for id in selectors { push paths id }
  let split = paths.len
  let levels = if next.node == 0 then r.levels else r.levels + 1
  for i in 0..levels { push paths r.applications[i] }
  Alternative { node, next, remaining, r.elements, start, split, paths.len }
}

-- A field is selected by spelling. Index expressions select the
-- same element type. Keep binders distinct by declaration.
fn same_selector p ref parse.Parser, input ref parse.Input, left u32, right u32 -> bool = {
  if left == right then return true
  if left >= 0x80000000 || right >= 0x80000000 then return false
  let a = p.nodes[int left]
  let b = p.nodes[int right]
  if a.kind != b.kind then return false
  if a.kind == parse.Field then return lex.same (parse.spelling input (int a.token)) (parse.spelling input (int b.token))
  a.kind == parse.Index || a.kind == parse.For || a.kind == parse.Case
}

-- Different arms can lead back to the same local initializer.
-- A producing path returns immediately, so reaching the same
-- projection again means its alternatives supplied no type.
fn visited r ref Scope, p ref parse.Parser, input ref parse.Input, seen ref buffer Alternative, paths ref buffer u32, selectors slice u32, remaining int, node u32 -> bool = {
  for old in seen {
    if old.node != node || old.remaining != remaining || old.elements != r.elements then continue
    if old.split - old.start != selectors.len || old.end - old.split != r.levels then continue
    var i = 0
    while i < selectors.len && same_selector p input paths[old.start + i] selectors[i] { i = i + 1 }
    if i != selectors.len then continue
    i = 0
    while i < r.levels && paths[old.split + i] == r.applications[i] { i = i + 1 }
    if i == r.levels then return true
  }
  push seen (alternative r paths selectors remaining node { })
  false
}

-- A zero selector defers indexing a typed map until its operand
-- is concrete. A slice is already the result, so it consumes that
-- index itself. Other operands are the element of a new view.
-- Follow the value back to its declaration, then project the selected
-- fields and elements from the declared type in the opposite order.
-- A generic construction infers the field from its initializer.
-- A divergent arm supplies no value. Follow the other arm,
-- including through nested blocks, before selecting a printer.
-- A leading literal takes its type from the first producing
-- nonliteral arm. Keep it if every other arm jumps.
-- A forwarded sequence is identified by its dimensions
-- and projected element, independent of wrapper call sites.
-- A closed field type has no free letters from its owner.
-- Once a receiver supplies a nominal type, all producing arms
-- agree on its type arguments. Commit the choices made while
-- finding that receiver before projecting any of its fields.
-- Choices outside the projection can still supply another value.
-- Bound the linear memo search independently from the traversal.
-- Once full, follow every remaining path in order. Never drop a
-- binding or merge two projections to stay within the work limit.
-- A generic can take the whole pair and project the
-- reader later. Its replay key still needs the payload.
-- A prior arm can supply the entire tuple or just this element.
-- Restore its own path if the expected element is still unbound.
fn value_kind r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, start bind.Argument, args slice bind.Argument, chain slice Cursor, replay bool, levels int -> types.Kind = {
  r.parameters = 0
  r.nominal = 0
  r.elements = 0
  r.whole = 0
  var selectors = buffer u32
  var alternatives = buffer Alternative
  var seen = buffer Alternative
  var paths = buffer u32
  var resume_at = Retry { }
  var pending = 0
  var remaining = chain.len
  r.levels = levels
  if start.application != 0 then {
    r.applications[0] = start.application
    r.levels = 1
  }
  var id = start.value
  var depth = 0
  var steps = 0
  while id != 0 {
    if steps == lex.MAX || paths.len > lex.MAX || depth > lex.MAX then {
      r.exhausted = true
      return types.Invalid
    }
    steps = steps + 1
    if id >= 0x80000000 then {
      let context = r.origins[int (id & 0x7fffffff)]
      if context.kind == types.IntOperand then {
        id = context.output
        continue
      }
      if context.selector == 0 && context.site == 0 then {
        if depth != 0 && (context.kind == types.Slice || context.kind == types.View) then return if (selection p selectors[depth - 1]).kind == parse.Field then types.Int else types.Byte
        return context.kind
      }
      if context.selector != 0 && context.prior != 0 then {
        pending = instance.save alternatives pending (alternative r paths selectors[0..depth] remaining context.prior { })
      }
      if context.site != 0 then {
        if r.levels == r.applications.len then return types.Invalid
        r.applications[r.levels] = id
        r.levels = r.levels + 1
      }
      if context.selector != 0 then depth = instance.save selectors depth context.selector
      id = context.output
      continue
    }
    var n = p.nodes[int id]
    if n.kind == parse.Call then {
      let head = p.nodes[int n.a]
      if head.kind == parse.Name && r.refs[int head.token] == 0 then {
        let name = parse.spelling input (int head.token)
        if lex.same name "channel" then {
          if depth == 0 then {
            if !replay then return types.Invalid
            r.elements = r.elements + 2
            id = n.b
            continue
          }
          depth = depth - 1
          let index = component r p input selectors[depth]
          if index < 0 || index > 1 then return types.Invalid
          if depth == 0 then {
            if !replay then return if index == 0 then types.Send else types.Receive
            r.elements = r.elements + 1
          } else depth = depth - 1
          id = n.b
          continue
        }
        if lex.same name "load" || lex.same name "decode" then {
          id = n.b
          continue
        }
        if lex.same name "map" && p.nodes[int n.b].next != 0 then {
          if depth == 0 then {
            if !replay then return types.View
            r.elements = r.elements + 1
          } else {
            if (selection p selectors[depth - 1]).kind == parse.Field then return types.Int
            depth = depth - 1
          }
          depth = instance.save selectors depth (u32 0)
          id = n.b
          continue
        }
      }
    }
    if n.kind == parse.Call && (depth != 0 || replay) then {
      let owner = declaration b s p input p.nodes[int n.a]
      if owner != 0 && p.nodes[int s.definitions[int owner - 1].node].kind == parse.Type then n = application p n
    }
    if n.kind == parse.Call || n.kind == parse.Name then {
      let head = if n.kind == parse.Call then p.nodes[int n.a] else n
      if head.kind == parse.Name && r.refs[int head.token] == 0 then {
        let name = parse.spelling input (int head.token)
        if n.kind == parse.Name && parse.primitive name then n.kind = parse.Primitive
        if parse.constructor name then {
          let call = n.kind == parse.Call
          n = sequence b s p input head (if call then n.b else n.next)
          if call && lex.same name "prog" then {
            let member = declaration b s p input p.nodes[int n.a]
            if member != 0 then {
              let f = p.nodes[int s.definitions[int member - 1].node]
              if f.kind == parse.Function then {
                if f.a == 0 then return types.Prog
                n.a = p.nodes[int f.a].a
              }
            }
          }
        }
      }
    }
    let token = int n.token
    let op = input.tokens[token].kind
    let word = parse.spelling input token
    var retry = false
    if depth != 0 && selectors[depth - 1] == 0 then {
      if n.kind == parse.Fixed || n.kind == parse.Record || n.kind == parse.Enumeration || n.kind == parse.Constructor && !lex.same word "slice" then depth = depth - 1
    }
    match n.kind {
      parse.Boolean => return types.Bool
      parse.Integer | parse.Decimal => {
        if n.a == 0 then {
          if n.kind == parse.Decimal then return types.Float
          id = r.refs[input.tokens.len + token]
          if id == 0 then return types.Int
        } else id = n.a
      }
      parse.String | parse.Blob | parse.Primitive => {
        if n.kind == parse.Primitive && !lex.same word "str" then {
          if lex.same word "cell" && depth != 0 && (selection p selectors[depth - 1]).kind == parse.Await then return types.Int
          if lex.same word "prog0" then return types.Prog
          return types.scalar word
        }
        if depth == 0 && replay then {
          r.elements = r.elements + 1
          return types.Byte
        }
        if depth == 0 then return types.Slice
        return if (selection p selectors[depth - 1]).kind == parse.Field then types.Int else types.Byte
      }
      parse.Prefix => {
        if op == lex.Spawn then {
          if n.flags != 1 then return if depth != 0 && (selection p selectors[depth - 1]).kind == parse.Await then types.Int else types.Cell
          if depth != 0 then {
            let selector = selection p selectors[depth - 1]
            if selector.kind == parse.Await || selector.kind == parse.Constructor && lex.same (parse.spelling input (int selector.token)) "task" then depth = depth - 1
          }
          let call = invocation p.nodes[0..p.nodes.len] n
          let owner = declaration b s p input p.nodes[int call.a]
          if owner == 0 then return types.Invalid
          if p.nodes[int s.definitions[int owner - 1].node].b == 0 then return types.Bool
          r.remaining = remaining
          let value, top = result r b s p input id selectors depth
          depth = top
          id = value
          continue
        }
        if op != lex.Try && op != lex.Copy && op != lex.Ref then return types.Invalid
        id = n.a
      }
      parse.Unary | parse.Binary => {
        if op == lex.Bang || op == lex.Eq || op == lex.Ne || op == lex.Lt || op == lex.Le || op == lex.Gt || op == lex.Ge || op == lex.And || op == lex.Or then return types.Bool
        id = first_operand p input n
      }
      parse.Call => {
        let head = p.nodes[int n.a]
        if head.kind == parse.Name && r.refs[int head.token] == 0 then {
          let name = parse.spelling input (int head.token)
          if bind.record_call name then {
            if !lex.same name "recordmap" && !lex.same name "recordhash" && !lex.same name "recordgrant" then return types.Int
            if depth == 0 then return types.Invalid
            depth = depth - 1
            let index = component r p input selectors[depth]
            if index == 0 then return types.Int
            if index != 1 then return types.Invalid
            if lex.same name "recordgrant" then return types.Cap
            if lex.same name "recordhash" && depth != 0 && selectors[depth - 1] == 0 then depth = depth - 1
            if depth == 0 then return if lex.same name "recordmap" then types.Slice else types.Fixed
            return if (selection p selectors[depth - 1]).kind == parse.Field then types.Int else types.Byte
          }
          if lex.same name "Some" || lex.same name "clone" || lex.same name "objref" || lex.same name "openobj" then id = n.b else if lex.same name "recv" || lex.same name "push" then {
            depth = instance.save selectors depth id
            id = n.b
          } else if lex.same name "sha256" || lex.same name "sourceof" || lex.same name "binary" || lex.same name "encode" || lex.same name "map" && p.nodes[int n.b].next == 0 then {
            if depth != 0 && selectors[depth - 1] == 0 then depth = depth - 1
            if depth == 0 then return types.Array
            return if (selection p selectors[depth - 1]).kind == parse.Field then types.Int else types.Byte
          } else if bind.integer_query name || lex.same name "memsize" then return types.Int else if lex.same name "randombytes" || lex.same name "memread" || lex.same name "memwrite" || lex.same name "send" || lex.same name "sendraw" then return types.Bool else return types.scalar name
        } else if head.kind == parse.Name && r.refs[int head.token] >= 0x80000000 then {
          id = n.a
        } else {
          r.remaining = remaining
          let value, top = result r b s p input id selectors depth
          depth = top
          id = value
        }
      }
      parse.Multi | parse.Await => {
        let list = id
        id = n.a
        if n.kind == parse.Multi || p.nodes[int id].next != 0 then {
          if depth == 0 then {
            r.whole = n.a
            r.remaining = remaining
            return types.Invalid
          }
          depth = depth - 1
          let index = component r p input selectors[depth]
          if index < 0 then return types.Invalid
          for _ in 0..index { id = p.nodes[int id].next }
        }
        if n.kind == parse.Await then { depth = instance.save selectors depth list }
      }
      parse.For | parse.Index | parse.Field => {
        if n.kind == parse.Index && p.nodes[int n.b].kind == parse.Range then {
          if depth == 0 && !replay then return types.Slice
          if depth != 0 && selectors[depth - 1] == 0 then selectors[depth - 1] = id
          id = n.a
          continue
        }
        if n.kind == parse.Field && r.refs[token] != 0 then {
          let member = declaration b s p input n
          if member == 0 then return types.Invalid
          id = s.definitions[int member - 1].node
        } else {
          depth = instance.save selectors depth id
          id = n.a
        }
      }
      parse.Construct | parse.Name | parse.NamedType => {
        let target = r.refs[token]
        var slot = u32 0
        if (n.kind == parse.Name || r.levels == 0 && variable input n) && target == 0 && word.len == 1 && lex.upper word[0] then {
          let position, top = binding r b s p input n.token word selectors depth
          slot = position
          depth = top
        }
        if r.levels != 0 && variable input n then {
          r.levels = r.levels - 1
          let site = r.applications[r.levels]
          let arg, top, next = actual_type r b s p input site word resume_at selectors depth
          retry = arg == 0 && (resume_at.node != 0 || pending != 0)
          resume_at = Retry { }
          if next.node != 0 then pending = instance.save alternatives pending (alternative r paths selectors[0..depth] remaining id next)
          id = arg
          depth = top
        } else if target >= 0x80000000 && seen.len < LOCALS && pending != 0 && r.refs[input.tokens.len + token] != 0 && visited r p input seen paths selectors[0..depth] remaining r.refs[input.tokens.len + token] then {
          retry = true
        } else if target >= 0x80000000 || slot != 0 then {
          id = if slot == 0 then r.refs[input.tokens.len + token] else 0
          let origin = p.nodes[int id]
          if origin.kind == parse.Block || origin.kind == parse.Name && r.refs[int origin.token] == 0 then {
            let source = r.refs[input.tokens.len + int origin.token]
            if source >= 0x80000000 then {
              let block = r.origins[int (source & 0x7fffffff)]
              id = callback_input p block id
              if mentions p input id "" false then {
                if r.levels == r.applications.len then return types.Invalid
                r.applications[r.levels] = block.literal
                r.levels = r.levels + 1
              }
              continue
            }
          }
          if origin.kind == parse.Name && r.refs[int origin.token] == 0 then {
            let arm = p.nodes[int r.refs[input.tokens.len + int origin.token]]
            if arm.kind == parse.Let then {
              depth = instance.save selectors depth id
              id = arm.b
              continue
            }
            if arm.kind != parse.Arm then return types.Invalid
            if !lex.same (parse.spelling input (int arm.token)) "Some" || p.nodes[int arm.c].a != 0 then {
              depth = instance.save selectors depth id
            }
            id = r.refs[input.tokens.len + int arm.token]
            continue
          }
          if origin.kind == parse.Case then {
            if origin.b != 0 then return types.Bool
            if input.tokens[int origin.token].kind == lex.Await then return types.Int
            depth = instance.save selectors depth id
            id = origin.a
            continue
          }
          if origin.kind == parse.Parameter then {
            let fn_type = callback b s p input origin.a
            if fn_type.kind == parse.FunctionType && !mentions p input fn_type.b "" true then {
              id = origin.a
              continue
            }
            if origin.a == 0 || fn_type.kind == parse.FunctionType || mentions p input origin.a "" false then slot = r.refs[input.tokens.len + int origin.token]
          }
          if slot != 0 then {
            if remaining != 0 then {
              remaining = remaining - 1
              let frame = chain[remaining]
              var a = int frame.first
              var end = int frame.end
              if a < end && end == a + 1 && args[a].parameter != slot then {
                let site = args[a].site
                while a > 0 && args[a - 1].site == site { a = a - 1 }
                while end < args.len && args[end].site == site { end = end + 1 }
              }
              while a < end && args[a].parameter != slot { a = a + 1 }
              if a == end then return types.Invalid
              if args[a].application != 0 then {
                if r.levels == r.applications.len then return types.Invalid
                r.applications[r.levels] = args[a].application
                r.levels = r.levels + 1
              }
              id = args[a].value
              continue
            }
            if slot <= 32 then r.parameters = r.parameters | u64 1 << u64 slot
            if pending == 0 then return types.Invalid
            retry = true
          }
        } else if n.kind == parse.Name && target == 0 && lex.same word "None" then retry = true else {
          let member = declaration b s p input n
          if member == 0 then return types.scalar word
          let decl = s.definitions[int member - 1].node
          if n.kind == parse.NamedType && r.levels != 0 && (n.b == 0 || !mentions p input n.b "" true) then r.levels = 0
          if n.kind == parse.Construct || n.kind == parse.NamedType && n.b != 0 then {
            if r.levels == r.applications.len then return types.Invalid
            r.applications[r.levels] = id
            r.levels = r.levels + 1
            if depth != 0 && (selection p selectors[depth - 1]).kind == parse.NamedType then {
              depth = depth - 1
              id = selectors[depth]
              continue
            }
          }
          id = decl
        }
      }
      parse.Record | parse.Enumeration => {
        if depth == 0 then {
          r.nominal = id
          delayed r b s p input remaining
          return types.Invalid
        }
        while pending != 0 {
          let arm = alternatives[pending - 1]
          if arm.next.node != 0 || arm.split - arm.start < depth || paths[arm.start + depth - 1] != selectors[depth - 1] then break
          pending = pending - 1
        }
        depth = depth - 1
        id = projection r p input n selectors[depth]
      }
      parse.Function | parse.FunctionType => {
        id = n.b
        if p.nodes[int id].next != 0 then {
          if depth == 0 then {
            r.whole = id
            r.remaining = remaining
            return types.Invalid
          }
          depth = depth - 1
          let index = component r p input selectors[depth]
          if index < 0 then return types.Invalid
          for _ in 0..index { id = p.nodes[int id].next }
        }
      }
      parse.Named | parse.Parameter | parse.Type | parse.Constant | parse.Global | parse.Persist | parse.Range => id = n.a
      parse.Constructor | parse.Fixed => {
        if lex.same word "ref" || lex.same word "link" || lex.same word "point" || lex.same word "opt" || lex.same word "obj" || lex.same word "opened" || lex.same word "packed" then id = n.a else {
          if depth == 0 && replay then {
            if lex.same word "cap" && !lex.same (parse.spelling input (int p.nodes[int n.a].token)) "prog" then return types.Cap
            r.elements = r.elements + 1
            id = if n.kind == parse.Fixed then n.b else n.a
            continue
          }
          if depth == 0 then {
            delayed r b s p input remaining
            return if n.kind == parse.Fixed then types.Fixed else types.constructor word
          }
          if lex.same word "cap" && (selection p selectors[depth - 1]).kind == parse.Prefix && lex.same (parse.spelling input (int p.nodes[int n.a].token)) "prog" then {
            id = n.a
            continue
          }
          depth = depth - 1
          if (selection p selectors[depth]).kind == parse.Field then return types.Int
          id = if n.kind == parse.Fixed then n.b else n.a
        }
      }
      parse.If | parse.IfLet => {
        if n.c == 0 then return types.Invalid
        let reverse = literal p.nodes[0..p.nodes.len] input n.b && !literal p.nodes[0..p.nodes.len] input n.c
        let other = if reverse then n.b else n.c
        id = if reverse then n.c else n.b
        pending = instance.save alternatives pending (alternative r paths selectors[0..depth] remaining other { })
      }
      parse.Return | parse.Break | parse.Continue | parse.Loop | parse.Panic => retry = true
      parse.Match => {
        id = n.b
        let first = p.nodes[int id].b
        if literal p.nodes[0..p.nodes.len] input first then {
          var typed = buffer u32
          var arm = p.nodes[int id].next
          while arm != 0 {
            let value = p.nodes[int arm].b
            if !literal p.nodes[0..p.nodes.len] input value then push typed value
            arm = p.nodes[int arm].next
          }
          id = first
          if typed.len != 0 then {
            var fallback = alternative r paths selectors[0..depth] remaining first { }
            pending = instance.save alternatives pending fallback
            for i in 1..typed.len {
              fallback.node = typed[typed.len - i]
              pending = instance.save alternatives pending fallback
            }
            id = typed[0]
          }
        }
      }
      parse.Select => id = n.a
      parse.Arm | parse.Case => {
        if n.next != 0 then pending = instance.save alternatives pending (alternative r paths selectors[0..depth] remaining n.next { })
        id = if n.kind == parse.Arm then n.b else n.c
      }
      parse.Block => {
        id = n.b
        while p.nodes[int id].next != 0 { id = p.nodes[int id].next }
      }
      _ => return types.Invalid
    }
    if retry then {
      if pending == 0 then return types.Never
      pending = pending - 1
      let fallback = alternatives[pending]
      id = fallback.node
      resume_at = fallback.next
      remaining = fallback.remaining
      r.elements = fallback.elements
      depth = fallback.split - fallback.start
      r.levels = fallback.end - fallback.split
      for i in 0..depth { selectors[i] = paths[fallback.start + i] }
      for i in 0..r.levels { r.applications[i] = paths[fallback.split + i] }
    }
  }
  types.Invalid
}

-- Both the implicit source edges and the code hash visit the
-- prelude in this order, independent of which arguments are printed.
const PRINTERS int = 6

fn printer_name index int -> str = match index {
  0 => "printbytes"
  1 => "printint"
  2 => "printuint"
  3 => "printfloat"
  4 => "printbool"
  _ => "printflush"
}

fn printer kind types.Kind -> str = match kind {
  types.Int | types.I8 | types.I16 | types.I32 => "printint"
  types.Byte | types.U16 | types.U32 | types.U64 => "printuint"
  types.Float | types.F32 => "printfloat"
  types.Bool => "printbool"
  types.Fixed | types.Array | types.Bound | types.Buffer | types.Slice | types.View | types.Never => "printbytes"
  _ => ""
}

-- Identical inputs inside one argument can share a subtree.
-- Keep their substitution paths only until the argument has been
-- visited. The replay key itself contains just the projected types.
fn expand r ref Scope, p ref parse.Parser, inputs ref buffer Input, paths ref buffer u32 -> u32 = {
  for i in 0..inputs.len {
    let old = inputs[i]
    if old.node != r.whole || old.depth != r.remaining || old.count != r.levels then continue
    var j = 0
    while j < old.count && paths[old.start + j] == r.applications[j] { j = j + 1 }
    if j == old.count then return u32 (i + 1)
  }
  let first = u32 inputs.len + 1
  let start = paths.len
  for j in 0..r.levels { push paths r.applications[j] }
  var node = r.whole
  while node != 0 {
    push inputs Input { node, r.remaining, start, r.levels }
    node = p.nodes[int node].next
  }
  first
}

fn resume r ref Scope, item Input, paths slice u32 -> bind.Argument = {
  for j in 0..item.count { r.applications[j] = paths[item.start + j] }
  bind.Argument { value = item.node }
}

fn sources r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, value bind.Argument -> u64 = {
  var args = buffer bind.Argument
  var empty = buffer Cursor
  var inputs = buffer Input
  var paths = buffer u32
  var levels = 0
  var mask = u64 0
  var i = 0
  var node = value
  loop {
    let _ = value_kind r b s p input node args[0..0] empty[0..0] true levels
    if r.whole != 0 then {
      let _ = expand r p inputs paths
    } else if r.parameters == 0 then mask = mask | 1
    mask = mask | r.parameters
    if i == inputs.len then return mask
    node = resume r inputs[i] paths[0..paths.len]
    levels = inputs[i].count
    i = i + 1
  }
}

-- Normalize the operands of a start as a call at the spawn site.
-- Keep the name on the original syntax for the code hash.
fn invocation nodes slice parse.Node, n parse.Node -> parse.Node = {
  if n.kind != parse.Prefix || n.flags == 0 then return n
  var call = nodes[int n.a]
  if call.kind != parse.Call then call = parse.Node { kind = parse.Call, a = n.a }
  if n.flags != 1 && nodes[int call.b].kind == parse.String then call.b = nodes[int call.b].next
  call.next = n.next
  call
}

-- Resolve a bare letter through the same application as a result.
-- The first binding of T can come from an earlier arr 1 T, so a
-- later literal must take the element type rather than its own.
-- Only the whole-program check queues a named child's body. The
-- signature is required at first use, the body at this exact site.
-- A payload literal takes its type from an earlier binding
-- of the same letter, just like a standalone argument.
fn actuals r ref Scope, b ref bind.Bindings, args ref buffer bind.Argument, sites ref buffer bind.Call, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, site u32 = {
  let call = invocation p.nodes[0..p.nodes.len] p.nodes[int site]
  let head = p.nodes[int call.a]
  if r.with_children && (call.flags == 1 || head.kind == parse.Name && r.refs[int head.token] == 0 && lex.same (parse.spelling input (int head.token)) "prog") then {
    let owner = declaration b s p input p.nodes[int call.b]
    if owner != 0 && p.nodes[int s.definitions[int owner - 1].node].kind == parse.Function then {
      push sites bind.Call { target = owner - 1, after = u32 r.used, program = true }
    }
    return
  }
  let member = declaration b s p input head
  if member == 0 then return
  let f = p.nodes[int s.definitions[int member - 1].node]
  if f.kind != parse.Function then return
  let first = u32 args.len
  var param = f.a
  var arg = call.b
  var position = u32 1
  while param != 0 && arg != 0 && position <= 32 {
    let ty = p.nodes[int p.nodes[int param].a]
    let block = p.nodes[int arg].kind == parse.Block && mentions p input (callback b s p input p.nodes[int param].a).b "" true
    if block || ty.kind == parse.Missing || mentions p input p.nodes[int param].a "" false then {
      var item = bind.Argument { callee = member, parameter = position, value = arg, site = site }
      let optional = ty.kind == parse.Constructor && lex.same (parse.spelling input (int ty.token)) "opt"
      if block || variable input ty || optional || ty.kind != parse.Missing && !supplies p arg then {
        item.value = p.nodes[int param].a
        item.application = site
      }
      push args item
    }
    position = position + 1
    param = p.nodes[int param].next
    arg = p.nodes[int arg].next
  }
  push sites bind.Call { member - 1, u32 r.used, first, u32 args.len, 0, false }
}

fn select_printers r ref Scope, args ref buffer bind.Argument, b ref bind.Bindings, sites ref buffer bind.Call, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, first u32 = {
  var empty = buffer Cursor
  var id = first
  while id != 0 {
    let n = p.nodes[int id]
    if n.kind != parse.String then {
      let target = declaration b s p input n
      if n.kind != parse.Name || target == 0 then break
      let decl = p.nodes[int s.definitions[int target - 1].node]
      if decl.kind != parse.Constant || p.nodes[int decl.b].kind != parse.String then break
    }
    id = n.next
  }
  if first != 0 && id == 0 then return
  id = first
  while id != 0 {
    let name = printer (value_kind r b s p input { value = id } args[0..0] empty[0..0] false 0)
    if name.len != 0 && r.parameters == 0 then {
      let target = (bind.lookup b s input name).owner
      reach r s target Head
      if target != 0 && r.operand == Visit then push sites bind.Call { target = target - 1, after = u32 r.used }
    } else if r.operand == Visit && r.parameters != 0 then {
      if r.used > 0 then push sites bind.Call { expression = id, after = u32 r.used }
      push args bind.Argument { value = id, sources = r.parameters }
    }
    id = p.nodes[int id].next
  }
  let flush = (bind.lookup b s input "printflush").owner
  reach r s flush Head
  if flush != 0 && r.operand == Visit then push sites bind.Call { target = flush - 1, after = u32 r.used }
}

-- These spellings have no declaration in a frozen closure. The
-- checker decides whether they are legal in this particular position.
fn intrinsic word str -> bool = {
  if parse.primitive word || parse.constructor word then return true
  if word.len == 1 && lex.upper word[0] then return true
  if lex.same word "Some" || lex.same word "None" then return true
  builtin word
}

fn builtin word str -> bool = {
  if instance.numeric (types.scalar word) || lex.same word "arr" || lex.same word "buffer" || lex.same word "prog" then return true
  if bind.declarable word || lex.same word "drop" || lex.same word "load" then return true
  if lex.same word "lend" || lex.same word "clone" || lex.same word "channel" || lex.same word "print" || lex.same word "push" || lex.same word "trim" then return true
  if lex.same word "newobj" || lex.same word "openobj" || lex.same word "moveobj" || lex.same word "objref" || lex.same word "commit" || lex.same word "erasebytes" || lex.same word "decode" then return true
  lex.same word "bedrock" || lex.same word "binary" || lex.same word "sourceof"
}

-- A new definition can take a previously bare builtin's name. The
-- stored form would then have an @ and an edge. A lower-case constant
-- is also a fallback for a bare name in an unchecked draft. Units
-- never shadow builtins or type words, except for sourceof.
fn visible r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, word str, field bool -> u32 = {
  if word.len > 64 then return 0
  let ns = s.spaces[s.definitions[int r.current - 1].ns]
  var name = arr 584 byte
  var end = ns.end - ns.start
  let current = p.nodes[int s.definitions[int r.current - 1].node]
  if current.kind == parse.Function && current.c == 0 then end = 0
  for i in 0..end { name[i] = input.source[ns.start + i] }
  loop {
    for i in 0..word.len { name[end + i] = word[i] }
    let sym = bind.lookup b s input name[0..end + word.len]
    if sym.owner != 0 then {
      let decl = p.nodes[int s.definitions[int sym.owner - 1].node]
      if decl.kind == parse.Function && decl.c == 0 && end == 0 then return 0
      if decl.kind != parse.Constant || lex.upper word[0] || lex.same word "sourceof" || !intrinsic word then return sym.token + 1
    }
    if field then {
      for child in s.spaces {
        if child.end - child.start == end + word.len + 1 && lex.same input.source[child.start..child.end - 1] name[0..end + word.len] then return 0xffffffff
      }
    }
    if end == 0 then return 0
    end = end - 1
    while end > 0 && name[end - 1] != 46 { end = end - 1 }
  }
  0
}

-- Stored references are absolute. The parser represents the initial
-- lower-case part of @a.b.value.field as a chain of field selections.
-- Stop at the declaration so the remaining selectors stay fields.
-- Keep the initializer at the use. Its scope slot can be reused
-- as soon as the enclosing block has ended.
-- A qualified name may end before the last selector. In
-- prog @draft.foo the base is live but does not name a child.
-- A source-only draft can contain unbound names. Never let that
-- hide a known declaration or an omitted absolute reference.
fn reference r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, n parse.Node, op Op, field bool -> str = {
  let qualifier = if n.kind == parse.Construct then n.b else n.a
  var start = int n.token
  if qualifier != 0 then start = int p.nodes[int qualifier].token
  if start != 0 && input.tokens[start - 1].kind == lex.Full then {
    var i = int n.token
    let offset = int input.tokens[start].offset
    loop {
      let t = input.tokens[i]
      let stop = int t.offset + int t.length
      if stop - offset > 584 then return "source reference too long"
      let sym = bind.lookup b s input input.source[offset..stop]
      if sym.owner != 0 then {
        let d = s.definitions[int sym.owner - 1]
        let decl = p.nodes[int d.node]
        if d.ns == 1 && decl.kind == parse.Function && decl.c == 0 then return "unresolved absolute reference"
        let selected = field && input.tokens[i + 1].kind == lex.Dot
        reach r s sym.owner (if selected && op == ProgramOperand then Selected else op)
        if op == SourceOperand && !selected && sym.token == decl.token && (decl.kind == parse.Type || decl.kind == parse.Function && decl.c != 0) then {
          let caller = int r.current - 1
          s.definitions[caller].sources = s.definitions[caller].sources + 1
        }
        r.refs[i] = sym.token + 1
        return ""
      }
      if qualifier != 0 || input.tokens[i + 1].kind != lex.Dot then return "unresolved absolute reference"
      i = i + 2
    }
  }
  let word = parse.spelling input (int n.token)
  if qualifier != 0 then return "relative source qualification"
  let target = if n.kind == parse.NamedType || !lex.upper word[0] then local r p input word else u32 0
  r.refs[int n.token] = target
  if target != 0 then {
    r.refs[input.tokens.len + int n.token] = r.values[int (target & 0x7fffffff) - 1]
    return ""
  }
  if visible r b s p input word field != 0 then return "expected an absolute source reference"
  if !intrinsic word then {
    s.definitions[int r.current - 1].unresolved = true
    return ""
  }
  if lex.same word "print" then { for i in 0..PRINTERS { implicit r b s input (printer_name i) } }
  if op == Head && lex.same word "monotime" then implicit r b s input "MonoTime"
  ""
}

-- A sourceof operand may name an unchecked draft. A nonconstant
-- count before a type is still a value, and the type still follows.
fn miscount p ref parse.Parser, input ref parse.Input, n parse.Node -> bool = {
  if n.kind != parse.Name || n.a != 0 || n.next == 0 || input.tokens[int n.token].kind != lex.Lower || n.token > 0 && input.tokens[int n.token - 1].kind == lex.Full then return false
  let word = parse.spelling input (int n.token)
  if parse.primitive word || parse.constructor word then return false
  let next = p.nodes[int n.next]
  if next.kind != parse.Name then return false
  if input.tokens[int next.token].kind == lex.Upper then return true
  if next.a != 0 || next.token > 0 && input.tokens[int next.token - 1].kind == lex.Full then return false
  let after = parse.spelling input (int next.token)
  parse.primitive after || parse.constructor after
}

-- A type written as a call argument has no delimiter. Consume just
-- its type words so "load int cap int" still reads the last two
-- operands as values, even if both parameters have type-word names.
fn type_run w ref Work, r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, first u32, counted bool -> u32 = {
  var id = first
  var count = counted
  while id != 0 {
    let n = p.nodes[int id]
    if count && (n.kind == parse.Integer || miscount p input n) then {
      push_task w Visit id
      count = false
      id = n.next
      continue
    }
    if n.kind == parse.Call && p.nodes[int n.a].kind == parse.Name then {
      push_task w TypeArg id
      return n.next
    }
    if n.kind != parse.Name then return id
    let word = parse.spelling input (int n.token)
    let start = if n.a == 0 then int n.token else int p.nodes[int n.a].token
    if start > 0 && input.tokens[start - 1].kind == lex.Full then {
      push_task w Visit id
      if !count then return n.next
      let t = input.tokens[int n.token]
      let sym = bind.lookup b s input input.source[int input.tokens[start].offset..int t.offset + int t.length]
      if sym.owner == 0 || p.nodes[int s.definitions[int sym.owner - 1].node].kind != parse.Constant then return n.next
      count = false
      id = n.next
      continue
    }
    let found = visible r b s p input word false
    if count && r.collect && found != 0 && p.nodes[int s.definitions[types.member s.definitions[0..s.definitions.len] (found - 1)].node].kind == parse.Constant then {
      push_task w Visit id
      count = false
      id = n.next
      continue
    }
    if n.a != 0 || !parse.constructor word || found != 0 then {
      push_task w TypeWord id
      return n.next
    }
    push_task w TypeWord id
    id = n.next
    count = lex.same word "arr" || lex.same word "buffer"
    if lex.same word "cap" && id != 0 then {
      let k = p.nodes[int id]
      if k.kind != parse.Name then return id
      push_task w Kind id
      if !lex.same (parse.spelling input (int k.token)) "prog" then return k.next
      id = k.next
    }
  }
  0
}

-- Full names in signatures can be read before visiting the callee.
fn declaration b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, node parse.Node -> u32 = {
  if let owners = b.owners then return owners[int node.token]
  var base = node
  while base.kind == parse.Field { base = p.nodes[int base.a] }
  if base.kind != parse.Name && base.kind != parse.NamedType && base.kind != parse.Construct then return 0
  let qualifier = if base.kind == parse.Construct then base.b else base.a
  let start = if qualifier == 0 then base.token else p.nodes[int qualifier].token
  if start == 0 || input.tokens[int start - 1].kind != lex.Full then return 0
  let last = input.tokens[int node.token]
  let name = input.source[int input.tokens[int start].offset..int last.offset + int last.length]
  let sym = bind.lookup b s input name
  sym.owner
}

-- A value construction in argument position always includes its
-- nominal type in stored text. Empty braces or a single assignment
-- parse as a block until the callee's parameter disambiguates them.
fn missing_type b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, head parse.Node, first u32 -> bool = {
  var id = first
  let owner = declaration b s p input head
  if owner == 0 then return false
  let callee = p.nodes[int s.definitions[int owner - 1].node]
  if callee.kind != parse.Function then return false
  var param = callee.a
  while id != 0 && param != 0 {
    let arg = p.nodes[int id]
    var bare = arg.kind == parse.Construct && arg.flags != 0
    if arg.kind == parse.Block && arg.a == 0 && arg.c == 0 then {
      let stmt = p.nodes[int arg.b]
      bare = arg.b == 0
      if stmt.next == 0 && stmt.kind == parse.Assign then {
        let lhs = p.nodes[int stmt.a]
        bare = lhs.kind == parse.Name && lhs.a == 0 && input.tokens[int lhs.token].kind == lex.Lower && (lhs.token == 0 || input.tokens[int lhs.token - 1].kind != lex.Full)
      }
    }
    if bare then {
      var ty = p.nodes[int p.nodes[int param].a]
      for i in 0..s.definitions.len {
        if ty.kind != parse.NamedType then break
        let type_id = declaration b s p input ty
        if type_id == 0 then break
        let target = p.nodes[int s.definitions[int type_id - 1].node]
        if target.kind != parse.Type then break
        ty = p.nodes[int target.a]
        if ty.kind == parse.FunctionType then break
        if ty.kind != parse.NamedType || i + 1 == s.definitions.len then return true
      }
    }
    id = arg.next
    param = p.nodes[int param].next
  }
  false
}

-- Type operands are scanned left to right. Restore that order on
-- the work stack before checking the remaining value arguments.
fn ordered w ref Work, start int = {
  var lo = start
  var hi = w.top - 1
  while lo < hi {
    let tmp = w.tasks[lo]
    w.tasks[lo] = w.tasks[hi]
    w.tasks[hi] = tmp
    lo = lo + 1
    hi = hi - 1
  }
}

-- Save the first value after the type words for checking. Only
-- the two-argument form of map writes an explicit element type.
fn typed name str, next u32 -> bool = {
  lex.same name "channel" || lex.same name "decode" || lex.same name "load" || lex.same name "map" && next != 0
}

fn typed_device name str -> bool = {
  lex.same name "std.mailbox.split" || lex.same name "std.display.info" || lex.same name "std.display.frames" || lex.same name "std.input.events" || lex.same name "std.atomic.load"
}

fn arguments w ref Work, r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, head parse.Node, first u32 -> u32 = {
  if first == 0 then return 0
  let tok = int head.token
  if head.kind == parse.Name && r.refs[tok] == 0 then {
    let name = parse.spelling input tok
    let count = lex.same name "arr" || lex.same name "buffer"
    if count then return type_run w r b s p input first true
    if typed name p.nodes[int first].next then {
      let rest = type_run w r b s p input first false
      r.refs[input.tokens.len + tok] = rest
      return rest
    }
  }
  if head.kind == parse.Field then {
    let id = declaration b s p input head
    if id == 0 then return first
    let d = s.definitions[int id - 1]
    let decl = p.nodes[int d.node]
    if decl.kind != parse.Function || decl.c != 0 then return first
    let name = input.source[d.name..d.end]
    if typed_device name then {
      let rest = type_run w r b s p input first false
      r.refs[input.tokens.len + tok] = rest
      return rest
    }
  }
  first
}

-- Follow a block tail and a direct local alias. At a destructuring
-- site both arms may name the very same tuple. Bind its components
-- once instead of distributing every later projection over both arms.
fn origin r ref Scope, p ref parse.Parser, input ref parse.Input, start u32 -> u32 = {
  var id = start
  while p.nodes[int id].kind == parse.Block {
    id = p.nodes[int id].b
    while p.nodes[int id].next != 0 { id = p.nodes[int id].next }
  }
  let n = p.nodes[int id]
  if n.kind == parse.Name && r.refs[int n.token] >= 0x80000000 then return r.refs[input.tokens.len + int n.token]
  id
}

fn components r ref Scope, p ref parse.Parser, input ref parse.Input, value u32 -> u32 = {
  var n = p.nodes[int (origin r p input value)]
  if n.kind == parse.If || n.kind == parse.IfLet then {
    let left = origin r p input n.b
    if left != origin r p input n.c then return 0
    n = p.nodes[int left]
  }
  if n.kind == parse.Multi then n.a else 0
}

-- A generic formal takes its meaning at the enclosing call. Stop
-- inference at this argument, just as for the inputs of a callback.
type Expected = rec
  ty u32,
  site u32,
  stop u32,
  kind types.Kind,
  selector u32

-- The second token slot is the origin of a local. For a named
-- function call it can instead point to the expected result type
-- or the assignment target supplying it.
-- A nested tuple projects through the enclosing position first.
-- An integer conversion is a hint. As in instance.arm_hint,
-- a typed earlier branch takes precedence over that hint.
-- Save the hint on its integer leaves so a later arm can follow
-- the inferred type through the same path as any other value.
fn expect r ref Scope, p ref parse.Parser, input ref parse.Input, value u32, context Expected = {
  let expected = context.ty
  if expected == 0 then return
  var other = buffer u32
  var contexts = buffer Expected
  var top = 0
  var id = value
  var current = context
  var ty = expected
  loop {
    let leaf, end = tails p id other top
    current.ty = ty
    while top != end { top = instance.save contexts top current }
    let n = p.nodes[int leaf]
    if n.kind == parse.Integer && n.a == 0 && current.kind == types.IntOperand && current.selector == 0 then {
      r.refs[input.tokens.len + int n.token] = ty
    } else if n.kind == parse.Multi then {
      let project = current.selector != 0 || p.nodes[int ty].next == 0
      if current.selector != 0 then {
        current.ty = u32 r.origins.len | 0x80000000
        push r.origins Origin { output = ty, selector = current.selector, site = current.site, literal = current.stop }
        current.site = 0
      }
      var position = u32 0
      var part = n.a
      while part != 0 && ty != 0 {
        let _ = instance.save other top part
        if project then {
          current.selector = 0x80000000 | position
          position = position + 1
        } else {
          current.ty = ty
          ty = p.nodes[int ty].next
        }
        top = instance.save contexts top current
        part = p.nodes[int part].next
      }
    } else if n.kind == parse.Call || n.kind == parse.Construct then {
      let head = if n.kind == parse.Call then p.nodes[int n.a] else n
      if head.kind == parse.Name || head.kind == parse.Field || head.kind == parse.Construct then {
        let slot = input.tokens.len + int head.token
        let previous = r.refs[slot]
        let hint = previous >= 0x80000000 && r.origins[int (previous & 0x7fffffff)].kind == types.IntOperand
        if previous == 0 || hint then {
          if current.kind != types.Invalid || current.selector != 0 || current.site != 0 && mentions p input ty "" false then {
            r.refs[slot] = u32 r.origins.len | 0x80000000
            push r.origins Origin { output = ty, site = current.site, literal = current.stop, kind = current.kind, selector = current.selector }
          } else r.refs[slot] = ty
        } else if r.refs[slot] >= 0x80000000 && current.site == 0 then {
          let earlier = int (previous & 0x7fffffff)
          if r.origins[earlier].prior == 0 && (r.origins[earlier].site != 0 || r.origins[earlier].selector != 0) then {
            if current.selector == 0 then r.origins[earlier].prior = ty else {
              r.origins[earlier].prior = u32 r.origins.len | 0x80000000
              push r.origins Origin { output = ty, selector = current.selector }
            }
          }
        }
        if head.kind == parse.Name && lex.same (parse.spelling input (int head.token)) "Some" then {
          let formal = selection p ty
          if formal.kind == parse.Constructor && lex.same (parse.spelling input (int formal.token)) "opt" then ty = formal.a
          id = n.b
          continue
        }
      }
    } else if n.kind == parse.Unary && input.tokens[int n.token].kind != lex.Bang then {
      id = n.a
      continue
    } else if n.kind == parse.Binary then {
      let op = input.tokens[int n.token].kind
      if !instance.comparison op && op != lex.And && op != lex.Or then {
        id = first_operand p input n
        continue
      }
    }
    if top == 0 then return
    top = top - 1
    id = other[top]
    current = contexts[top]
    ty = current.ty
  }
}

-- Use the same signatures as the body checker. A send or push
-- supplies the element of its first argument to the second.
fn expect_builtin r ref Scope, p ref parse.Parser, input ref parse.Input, t ref types.Table, id u32, word str, first u32 = {
  if first == 0 then return
  let next = p.nodes[int first].next
  if instance.numeric (types.scalar word) then {
    let kind = if fold.maximum (types.scalar word) == 0 then types.Invalid else types.IntOperand
    expect r p input first { ty = p.nodes[int id].a, kind = kind }
  } else if lex.same word "push" || lex.same word "send" then {
    if next != 0 then expect r p input next { ty = first, selector = id }
  } else if lex.same word "load" || lex.same word "decode" then {
    expect r p input first { ty = id, kind = types.Slice }
    if next != 0 then expect r p input next { ty = id, kind = types.Int }
  } else if bind.declarable word || lex.same word "erasebytes" then {
    let sig = instance.system_signature t 0 word
    var param = t.items[int sig].a
    var arg = first
    while param != 0 && arg != 0 {
      let ty = t.items[int t.items[int param].a]
      if !ty.variable then expect r p input arg { ty = id, kind = ty.kind }
      arg = p.nodes[int arg].next
      param = t.items[int param].b
    }
  }
}

fn expect_fields r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, id u32, n parse.Node = {
  let member = declaration b s p input n
  if member == 0 then return
  let decl = p.nodes[int s.definitions[int member - 1].node]
  if decl.kind != parse.Type then return
  let fields = initializers p input decl n
  var field = fields
  var arg = n.a
  while arg != 0 {
    let item = p.nodes[int arg]
    if item.kind == parse.Named then field = named p.nodes[0..p.nodes.len] input fields (parse.spelling input (int item.token))
    if field == 0 then break
    let ty = p.nodes[int field].a
    let value = if item.kind == parse.Named then item.a else arg
    expect r p input value { ty = ty, site = id, stop = arg }
    field = p.nodes[int field].next
    arg = item.next
  }
}

-- Use a work stack so prefix chains and long statement lists have
-- no effect on the host or guest call stack. A restore task closes
-- exactly the bindings introduced inside one lexical scope.
-- An ordinary argument block reserves the implicit it position
-- for hashing. Its values still come from the enclosing scope.
fn call_arguments w ref Work, t ref types.Table, r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, id u32, n parse.Node, head parse.Node = {
  let start = w.top
  let first = arguments w r b s p input head n.b
  let callee = declaration b s p input head
  if head.kind == parse.Name then {
    let target = r.refs[int head.token]
    if target == 0 then expect_builtin r p input t id (parse.spelling input (int head.token)) first else if target > 0x80000000 then {
      let binding_id = r.values[int (target & 0x7fffffff) - 1]
      let local_decl = p.nodes[int binding_id]
      var ty = if local_decl.kind == parse.Parameter then local_decl.a else u32 0
      var context = Expected { }
      if local_decl.kind == parse.Block || local_decl.kind == parse.Name then {
        let tag = r.refs[input.tokens.len + int local_decl.token]
        if tag >= 0x80000000 then {
          let block = r.origins[int (tag & 0x7fffffff)]
          ty = callback_input p block binding_id
          context.site = block.site
          context.stop = block.literal
        }
      }
      var param = (callback b s p input ty).a
      var arg = first
      while arg != 0 && param != 0 {
        context.ty = param
        expect r p input arg context
        arg = p.nodes[int arg].next
        param = p.nodes[int param].next
      }
    }
  }
  if callee != 0 && p.nodes[int s.definitions[int callee - 1].node].kind == parse.Function then {
    var param = p.nodes[int s.definitions[int callee - 1].node].a
    var arg = first
    while arg != 0 && param != 0 {
      let block = p.nodes[int arg]
      if block.kind == parse.Block then {
        let fn_type = callback b s p input p.nodes[int param].a
        let output = fn_type.b
        expect r p input arg { ty = output, site = id, stop = arg }
        let tag = u32 r.origins.len | 0x80000000
        push r.origins Origin { site = id, literal = arg, inputs = fn_type.a, output = output }
        r.refs[input.tokens.len + int block.token] = tag
        var name = block.a
        while name != 0 {
          r.refs[input.tokens.len + int p.nodes[int name].token] = tag
          name = p.nodes[int name].next
        }
      } else {
        let ty = p.nodes[int param].a
        expect r p input arg { ty = ty, site = id, stop = arg }
      }
      arg = block.next
      param = p.nodes[int param].next
    }
    push_task w Arguments first
    push_task w Blocks first
  } else push_task w Values first
  ordered w start
  if head.kind != parse.Name then {
    var base = head
    while base.kind == parse.Field { base = p.nodes[int base.a] }
    if !r.collect || base.kind != parse.Name then push_task w Head n.a
  }
}

-- A local in type position hides a declaration during reach. The
-- type word clears that local binding without adding a global edge.
-- Retain the subject and field position for uses after
-- the pattern leaves scope, including generic payloads.
-- Stored braces use the written argument positions. Only
-- specialization skips the optional cell name.
-- Tag the origin of each block binding with its call site.
-- Keep the binding for loop writes. Tuple components can
-- have the same value origin but independent assignments.
-- A use binds from its line on, so the statements before it go first.
-- They are the next task while any are left.
fn walk w ref Work, t ref types.Table, r ref Scope, b ref bind.Bindings, args ref buffer bind.Argument, sites ref buffer bind.Call, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, visit (fn parse.Node, Op, bool -> bool) -> str = {
  var active = u32 0
  let current_index = int r.current - 1
  let current_decl = p.nodes[int s.definitions[current_index].node]
  var in_body = false
  while w.top != 0 {
    w.top = w.top - 1
    let task = w.tasks[w.top]
    let id = task.id
    if task.op == Visit && current_decl.kind == parse.Function && id == current_decl.c then {
      in_body = true
      s.definitions[current_index].unresolved_signature = s.definitions[current_index].unresolved
    }
    if task.op == RestoreImports then {
      r.imports = int id
      continue
    }
    if task.op == Uses then {
      let directive = p.nodes[int id]
      let rest = w.tasks[w.top - 1]
      if rest.op == List && p.nodes[int rest.id].token < directive.token then {
        let next = p.nodes[int rest.id].next
        if next == 0 then w.top = w.top - 1 else w.tasks[w.top - 1].id = next
        push_task w Uses id
        push_task w Visit rest.id
        continue
      }
      push_task w Uses directive.next
      var path = directive.a
      while path != 0 {
        let item = p.nodes[int path]
        if !visit item Visit false then return "invalid source reference"
        path = item.next
      }
      continue
    }
    if task.op == RestoreBlock then {
      active = id
      continue
    }
    if task.op == RestoreOperand then {
      r.operand = if id == 0 then Visit else ProgramOperand
      continue
    }
    if task.op == Restore then {
      r.count = int id
      continue
    }
    var n = p.nodes[int id]
    var written_args = n.b
    if n.kind == parse.Prefix && n.flags == 3 && task.op == Visit then {
      let call = invocation p.nodes[0..p.nodes.len] n
      if call.b != 0 then {
        let name = p.nodes[int call.a].b
        let member = declaration b s p input p.nodes[int name]
        let named = member != 0 && p.nodes[int s.definitions[int member - 1].node].kind == parse.Function
        expect r p input call.b { ty = (if named then call.a else name), selector = id }
      }
    }
    if n.kind == parse.Prefix && (n.flags == 1 || n.flags == 2) then {
      let call = invocation p.nodes[0..p.nodes.len] n
      let member = declaration b s p input p.nodes[int call.a]
      if member != 0 then {
        let entry = p.nodes[int s.definitions[int member - 1].node]
        if entry.kind == parse.Function && entry.c != 0 then {
          written_args = p.nodes[int n.a].b
          n = call
        }
      }
    }
    match task.op {
      List | Arguments | Params | Locals | Blocks | Values => {
        push_task w task.op n.next
        if task.op == Blocks then {
          if n.kind == parse.Block then push_task w Callback id
          continue
        }
        if task.op == Arguments && n.kind == parse.Block then continue
        if task.op == Values && n.kind == parse.Block then {
          let outer = local r p input "it"
          if outer != 0 then r.refs[input.tokens.len + int n.token] = r.values[int (outer & 0x7fffffff) - 1]
          push_task w Callback id
          continue
        }
        if task.op == Locals then push_task w Local id else {
          if task.op == Params then {
            let ty = p.nodes[int n.a]
            var block = ty.kind == parse.FunctionType
            if ty.kind == parse.NamedType then {
              let owner = declaration b s p input ty
              if owner != 0 then {
                let def = p.nodes[int s.definitions[int owner - 1].node]
                block = def.kind == parse.Type && p.nodes[int def.a].kind == parse.FunctionType
              }
            }
            if n.a == 0 || block then s.definitions[int r.current - 1].deferred = true
            push_task w Local id
          }
          push_task w Visit id
        }
        continue
      }
      Kind => {
        if n.a != 0 || n.token > 0 && input.tokens[int n.token - 1].kind == lex.Full then {
          if !r.collect then return "qualified capability kind"
          if !visit n task.op false then return "invalid source reference"
        } else r.refs[int n.token] = 0
        continue
      }
      TypeWord => {
        let word = parse.spelling input (int n.token)
        if n.kind == parse.Name && n.a == 0 && (n.token == 0 || input.tokens[int n.token - 1].kind != lex.Full) && input.tokens[int n.token].kind == lex.Lower && local r p input word != 0 then {
          r.refs[int n.token] = visible r b s p input word false
        } else push_task w Visit id
        continue
      }
      TypeArgs => {
        push_task w TypeArgs n.next
        push_task w TypeArg id
        continue
      }
      TypeArg => {
        if n.kind == parse.Call && p.nodes[int n.a].kind == parse.Name then {
          let head = p.nodes[int n.a]
          let start = w.top
          push_task w TypeWord n.a
          if head.kind == parse.Name && head.a == 0 && (head.token == 0 || input.tokens[int head.token - 1].kind != lex.Full) && input.tokens[int head.token].kind == lex.Lower && visible r b s p input (parse.spelling input (int head.token)) false == 0 then {
            let word = parse.spelling input (int head.token)
            if lex.same word "cap" && n.b != 0 && p.nodes[int n.b].kind == parse.Name then {
              push_task w Kind n.b
              let k = p.nodes[int n.b]
              var rest = k.next
              if lex.same (parse.spelling input (int k.token)) "prog" then rest = type_run w r b s p input rest false
              push_task w List rest
            } else {
              let rest = type_run w r b s p input n.b (lex.same word "arr" || lex.same word "buffer")
              push_task w List rest
            }
            ordered w start
          } else push_task w TypeArgs n.b
        } else push_task w TypeWord id
        continue
      }
      Actuals => {
        actuals r b args sites s p input id
        continue
      }
      Print => {
        select_printers r args b sites s p input n.b
        continue
      }
      BindValue => {
        var name = n.a
        let split = p.nodes[int name].next != 0
        var item = if split then components r p input n.b else u32 0
        while name != 0 {
          if r.count == r.locals.len then return "too many visible bindings"
          if r.collect && !visit p.nodes[int name] BindValue false then return "invalid binding"
          r.locals[r.count] = name
          if item != 0 then {
            r.values[r.count] = origin r p input item
            item = p.nodes[int item].next
          } else r.values[r.count] = if split then name else n.b
          if split then r.refs[input.tokens.len + int p.nodes[int name].token] = id
          r.count = r.count + 1
          name = p.nodes[int name].next
        }
        continue
      }
      Local => {
        if r.count == r.locals.len then return "too many visible bindings"
        if r.collect && n.kind != parse.Block && !visit n Local false then return "invalid binding"
        r.locals[r.count] = id
        var source = u32 0
        if n.kind == parse.For || n.kind == parse.Parameter then source = id
        if n.kind == parse.Parameter then r.refs[input.tokens.len + int n.token] = u32 (r.count + 1)
        if n.kind == parse.IfLet then source = n.a
        if n.kind == parse.Block then {
          source = r.refs[input.tokens.len + int n.token]
          if source >= 0x80000000 then {
            let params = r.origins[int (source & 0x7fffffff)].inputs
            if params != 0 && p.nodes[int params].next == 0 then {
              if r.collect && !visit n Local false then return "invalid binding"
              source = id
            } else {
              let outer = local r p input "it"
              source = if outer == 0 then u32 0 else r.values[int (outer & 0x7fffffff) - 1]
            }
          }
        }
        if n.kind == parse.Name then {
          source = r.refs[input.tokens.len + int n.token]
          if source >= 0x80000000 || p.nodes[int source].kind == parse.Arm then source = id
        }
        r.values[r.count] = source
        r.count = r.count + 1
        continue
      }
      _ => { }
    }
    let mark = u32 r.count
    match n.kind {
      parse.Function => {
        expect r p input n.c { ty = n.b }
        push_task w Visit n.c
        push_task w List n.b
        push_task w Params n.a
      }
      parse.Type => {
        push_task w Visit n.a
        push_task w Locals n.b
      }
      parse.Global | parse.Constant => {
        expect r p input n.b { ty = n.a }
        push_task w Visit n.b
        push_task w Visit n.a
      }
      parse.Name | parse.NamedType | parse.Construct => {
        if n.kind != parse.Construct || n.flags == 0 then {
          if !visit n task.op false then return "invalid source reference"
        }
        if n.kind == parse.NamedType then {
          if r.refs[int n.token] == 0 && !in_body then s.definitions[int r.current - 1].deferred = true
          push_task w List n.b
        }
        if n.kind == parse.Construct then {
          expect_fields r b s p input id n
          push_task w List n.a
        }
      }
      parse.Call => {
        if n.flags == 1 then {
          let owner = declaration b s p input p.nodes[int n.b]
          let target = if owner == 0 then u32 0 else s.definitions[int owner - 1].node
          let decl = p.nodes[int target]
          let named = decl.kind == parse.Function && decl.c != 0
          if named && r.with_children && r.operand == Visit then push_task w Actuals id
          push_task w (if named || r.collect then ProgramOperand else Visit) n.b
        } else {
          let head = p.nodes[int n.a]
          if r.operand == Visit then push_task w Actuals id
          if head.kind == parse.Name then {
            if !visit head Head false then return "invalid source reference"
            if r.refs[int head.token] == 0 && lex.same (parse.spelling input (int head.token)) "print" then push_task w Print id
            if r.refs[int head.token] == 0 && n.b != 0 then {
              let word = parse.spelling input (int head.token)
              let op = if lex.same word "prog" then ProgramOperand else if lex.same word "sourceof" then SourceOperand else if lex.same word "binary" then BinaryOperand else Visit
              let operand = p.nodes[int n.b]
              if lex.same word "newobj" && operand.next != 0 then expect r p input operand.next { ty = n.b }
              if op != Visit && operand.next == 0 && (operand.kind == parse.Name || operand.kind == parse.Field) then {
                push_task w op n.b
                continue
              }
              if (op == SourceOperand || op == ProgramOperand) && r.operand != SourceOperand then {
                push_task w RestoreOperand (if r.operand == Visit then 0 else 1)
                r.operand = op
              }
            }
          }
          if r.collect && head.kind == parse.Field then {
            var base = head
            while base.kind == parse.Field { base = p.nodes[int base.a] }
            if base.kind == parse.Name && !visit base Head true then return "invalid source reference"
          }
          if !r.collect && missing_type b s p input head written_args then return "expected an explicit construction type"
          call_arguments w t r b s p input id n head
        }
      }
      parse.Block => {
        let tag = r.refs[input.tokens.len + int n.token]
        if task.op == Callback && tag >= 0x80000000 then {
          push_task w RestoreBlock active
          active = tag
        }
        if r.collect then push_task w RestoreImports (u32 r.imports)
        push_task w Restore mark
        push_task w List n.b
        if r.collect then push_task w Uses n.c
        if n.a == 0 && task.op == Callback then push_task w Local id else push_task w Locals n.a
      }
      parse.Let => {
        push_task w BindValue id
        push_task w Visit n.b
      }
      parse.If | parse.IfLet => {
        if n.c != 0 then {
          if supplies p n.b && !literal p.nodes[0..p.nodes.len] input n.b then expect r p input n.c { ty = n.b }
          push_task w Restore mark
        }
        push_task w Visit n.c
        push_task w Restore mark
        push_task w Visit n.b
        if n.kind == parse.IfLet then push_task w Local id
        push_task w Visit n.a
      }
      parse.Match => {
        var arm = n.b
        let literals_last = literal p.nodes[0..p.nodes.len] input p.nodes[int arm].b
        var prior = u32 0
        while arm != 0 {
          let item = p.nodes[int arm]
          if prior != 0 then expect r p input item.b { ty = prior }
          if prior == 0 && (!literals_last || !literal p.nodes[0..p.nodes.len] input item.b) && supplies p item.b then prior = item.b
          if item.a != 0 then r.refs[input.tokens.len + int item.token] = n.a
          var name = item.a
          while name != 0 {
            r.refs[input.tokens.len + int p.nodes[int name].token] = arm
            name = p.nodes[int name].next
          }
          arm = item.next
        }
        push_task w List n.b
        push_task w Visit n.a
      }
      parse.Arm => {
        push_task w Restore mark
        push_task w Visit n.b
        push_task w Locals n.a
        push_task w List n.c
      }
      parse.Case => {
        if n.d == 0 && n.a != 0 then expect r p input n.a { ty = id, kind = types.Int }
        if n.b != 0 then expect r p input n.b { ty = n.a, selector = id }
        if n.d != 0 then r.refs[input.tokens.len + int p.nodes[int n.d].token] = id
        push_task w Restore mark
        push_task w Visit n.c
        push_task w Locals n.d
        push_task w Visit n.b
        push_task w Visit n.a
      }
      parse.Loop | parse.While | parse.For => {
        push_task w Restore mark
        push_task w Visit n.b
        if n.kind == parse.While then expect r p input n.a { ty = id, kind = types.Bool }
        if n.kind == parse.For then push_task w Local id
        push_task w Visit n.a
      }
      parse.Assembly => push_task w List n.b
      parse.FunctionType => {
        push_task w List n.b
        push_task w List n.a
      }
      parse.Select => {
        var arm = n.a
        var prior = u32 0
        while arm != 0 {
          let item = p.nodes[int arm]
          if prior != 0 then expect r p input item.c { ty = prior }
          if prior == 0 && supplies p item.c then prior = item.c
          arm = item.next
        }
        push_task w List n.a
      }
      parse.Record | parse.Enumeration | parse.Variant | parse.Multi | parse.Await => push_task w List n.a
      parse.Index | parse.Range | parse.Binary | parse.Assign | parse.At | parse.Fixed => {
        if n.kind == parse.Range then expect r p input n.a { ty = id, kind = types.Int }
        if n.kind == parse.Range || n.kind == parse.Index then expect r p input n.b { ty = id, kind = types.Int }
        if n.kind == parse.Assign then {
          expect r p input n.b { ty = n.a }
          let place = p.nodes[int n.a]
          if place.kind == parse.Name then {
            let slot = local r p input (parse.spelling input (int place.token))
            if slot != 0 then r.refs[input.tokens.len + int n.token] = r.locals[int (slot & 0x7fffffff) - 1]
          }
        }
        if n.kind == parse.Binary then {
          let op = input.tokens[int n.token].kind
          if op == lex.And || op == lex.Or then {
            expect r p input n.a { ty = id }
            expect r p input n.b { ty = id }
          } else if !literal p.nodes[0..p.nodes.len] input n.a || literal p.nodes[0..p.nodes.len] input n.b then expect r p input n.b { ty = n.a }
        }
        push_task w Visit n.b
        push_task w Visit n.a
      }
      parse.Constructor => {
        if lex.same (parse.spelling input (int n.token)) "cap" && p.nodes[int n.a].kind == parse.NamedType then push_task w Kind n.a else push_task w Visit n.a
      }
      parse.Integer | parse.Decimal => {
        if n.a != 0 then {
          let unit = p.nodes[int n.a]
          let start = if unit.a == 0 then unit.token else p.nodes[int unit.a].token
          if !r.collect && (start == 0 || input.tokens[int start - 1].kind != lex.Full) then return "expected an absolute unit name"
          push_task w Visit n.a
        }
      }
      parse.Field => {
        let base = p.nodes[int n.a]
        if base.kind == parse.Name then {
          if !visit base task.op true then return "invalid source reference"
        } else push_task w task.op n.a
      }
      parse.Return => {
        if (active == 0 || n.b != 0) && current_decl.kind == parse.Function then expect r p input n.a { ty = current_decl.b }
        if active != 0 && n.b == 0 && n.a != 0 then {
          let block = ref r.origins[int (active & 0x7fffffff)]
          if block.first == 0 then block.first = id else r.refs[input.tokens.len + int p.nodes[int block.last].token] = id
          block.last = id
          if block.prior == 0 && supplies p n.a then block.prior = n.a
          let prior = block.prior
          let literal_id = block.literal
          expect r p input n.a { ty = block.output, site = block.site, stop = literal_id }
          if prior != 0 && prior != n.a then expect r p input n.a { ty = prior }
        }
        push_task w Visit n.a
      }
      parse.Unary => {
        if input.tokens[int n.token].kind == lex.Bang then expect r p input n.a { ty = id }
        push_task w Visit n.a
      }
      parse.Panic => {
        expect r p input n.a { ty = id, kind = types.Slice }
        push_task w Visit n.a
      }
      parse.Named | parse.Parameter | parse.Persist | parse.Prefix | parse.Assert => push_task w Visit n.a
      _ => { }
    }
  }
  ""
}

-- Replay only parameters that can select a printer. Walk back
-- from print expressions through the argument lists. Each bit can
-- become live once, even in mutually recursive declarations.
type Caller = rec owner u32, previous u32

fn printer_inputs r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, args ref buffer bind.Argument = {
  var needed = buffer u64
  var callers = buffer Caller
  var queue = buffer u32
  for i in 0..s.definitions.len {
    s.definitions[i].mark = 0
    push needed 0
  }
  for i in 0..s.definitions.len {
    let d = s.definitions[i]
    for j in int d.first_arg..int d.end_arg {
      let arg = args[j]
      var link_id = u32 0
      if arg.callee == 0 then needed[i] = needed[i] | arg.sources else {
        let target = int arg.callee - 1
        link_id = s.definitions[target].mark
        s.definitions[target].mark = u32 (j + 1)
      }
      push callers Caller { u32 i, link_id }
    }
    if needed[i] != 0 then push queue (u32 i)
  }
  var cursor = 0
  while cursor < queue.len {
    let target = int queue[cursor]
    cursor = cursor + 1
    var link_id = s.definitions[target].mark
    while link_id != 0 {
      let j = int link_id - 1
      let arg = args[j]
      let owner = int callers[j].owner
      link_id = callers[j].previous
      if arg.sources != 0 || needed[target] & u64 1 << u64 arg.parameter == 0 then continue
      let projected = sources r b s p input arg
      if r.exhausted then {
        s.definitions[owner].projection_limit = true
        r.exhausted = false
        continue
      }
      args[j].sources = projected
      let mask = needed[owner] | projected
      if mask == needed[owner] then continue
      needed[owner] = mask
      push queue (u32 owner)
    }
  }
}

-- Walk one definition. Its targets are left marked with r.current.
fn definition w ref Work, t ref types.Table, r ref Scope, b ref bind.Bindings, args ref buffer bind.Argument, sites ref buffer bind.Call, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, i int, visit (fn parse.Node, Op, bool -> bool) -> str = {
  r.count = 0
  r.current = u32 (i + 1)
  r.reached = 0
  r.used = 0
  r.ordinary = 0
  s.definitions[i].first_call = u32 sites.len
  s.definitions[i].first_arg = u32 args.len
  push_task w Visit s.definitions[i].node
  let issue = walk w t r b args sites s p input { node op field => visit node op field }
  if issue.len != 0 then return issue
  s.definitions[i].projection_limit = r.exhausted
  r.exhausted = false
  s.definitions[i].end_call = u32 sites.len
  s.definitions[i].end_arg = u32 args.len
  ""
}

fn check t ref types.Table, r ref Scope, b ref bind.Bindings, args ref buffer bind.Argument, sites ref buffer bind.Call, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, visit (fn parse.Node, Op, bool -> bool) -> str = {
  var w = Work { }
  for i in 0..s.definitions.len {
    let issue = definition w t r b args sites s p input i { node op field => visit node op field }
    if issue.len != 0 then return issue
    var d = s.definitions[i]
    if r.collect then {
      d.count = r.reached
      d.edge = u32 b.edges.len
      s.definitions[i].count = d.count
      s.definitions[i].edge = d.edge
      for _ in 0..d.count {
        let target = r.last - 1
        push b.edges bind.Edge { target = target, source = u16 i }
        r.last = s.definitions[int target].reverse
      }
    }
    if r.reached != d.count then return "wrong source edge count"
    for j in 0..d.count {
      let target = int b.edges[int d.edge + j].target
      if s.definitions[target].mark != r.current then return "wrong source binding"
      let position = if s.definitions[target].roles == 0 then r.used else int s.definitions[target].position
      if s.definitions[target].roles == 0 then r.used = r.used + 1
      b.edges[int d.edge + position].written = u16 j
      var ordinary = int s.definitions[target].ordinary
      if s.definitions[target].roles & LIVE == 0 then {
        ordinary = r.ordinary
        r.ordinary = r.ordinary + 1
      }
      b.edges[int d.edge + ordinary].ordinary = u16 j
      b.edges[int d.edge + j].roles = s.definitions[target].roles
    }
  }
  printer_inputs r b s p input args
  ""
}

fn stored t ref types.Table, r ref Scope, b ref bind.Bindings, args ref buffer bind.Argument, sites ref buffer bind.Call, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input -> str = {
  var issue = ""
  let resolved = check t r b args sites s p input { n action field =>
    issue = reference r b s p input n action field
    issue.len == 0
  }
  if issue.len == 0 then resolved else issue
}
