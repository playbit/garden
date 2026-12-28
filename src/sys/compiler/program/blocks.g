-- A literal block belongs to the caller, even when invoked from
-- another block. Keep the lexical bindings at the call and give
-- its parameters fresh slots above the invoking function's locals.
type Scope = rec
  fnc int,
  last int,
  locals int,
  local_return u32,
  home u32,
  site u32,
  top u32,
  floor int

type Binding = rec
  prior int,
  ordinal int,
  slot int,
  name u32,
  closure u32,
  capture int,
  signature u32

type Visit = rec
  source u32,
  dest u32,
  scope Scope,
  want u32,
  list bool,
  count bool,
  parent int,
  root int,
  body u32,
  nodes int,
  lowest int,
  escape u32,
  helper int

type Fault = enum#byte Ok#0 | BodyLimit#1 | LocalLimit#2 | MissingBinding#3 | ExpectedBlock#4 | EscapingTail#5

type Expansion = rec
  nodes ref buffer parse.Node,
  tokens ref buffer lex.Token,
  refs ref buffer u32,
  extra ref buffer u32,
  inferred ref buffer u32,
  targets ref buffer u32,
  roots ref buffer u32,
  statements ref buffer u32,
  work ref buffer Visit,
  unit u32,
  error Fault,
  bindings buffer Binding

fn append e ref Expansion, node parse.Node, value u32, target u32 -> u32 = {
  if e.nodes.len >= lex.MAX then {
    e.error = BodyLimit
    return 0
  }
  let id = u32 e.nodes.len
  push e.nodes node
  push e.inferred value
  push e.targets target
  push e.statements 0
  id
}

fn token e ref Expansion, id u32, slot u32, source u32 -> u32 = {
  let result = u32 e.tokens.len
  push e.tokens e.tokens[int id]
  push e.refs slot
  push e.extra source
  result
}

fn bind e ref Expansion, scope ref Scope, name u32, closure u32, capture int = {
  let depth = e.bindings[scope.last].ordinal + 1
  if closure == 0 then scope.locals = scope.locals + 1
  if scope.locals > input.LOCALS then e.error = LocalLimit
  push e.bindings Binding { scope.last, depth, scope.locals, name, closure, capture, 0 }
  scope.last = e.bindings.len - 1
}

fn lookup e ref Expansion, scope Scope, slot u32 -> Binding = {
  var index = scope.last
  while index != 0 {
    let b = e.bindings[index]
    if b.ordinal == int (slot - 0x80000000) then return b
    index = b.prior
  }
  e.error = MissingBinding
  Binding { }
}

fn child e ref Expansion, scope Scope, source u32, list bool -> u32 = {
  if source == 0 then return 0
  let id = append e { } 0 0
  push e.work Visit { source = source, dest = id, scope = scope, list = list, lowest = input.LOCALS + 1, escape = 0xffffffff }
  id
}

-- A child whose value is the declared result want, or 0.
fn tail e ref Expansion, scope Scope, source u32, list bool, want u32 -> u32 = {
  let id = child e scope source list
  if id != 0 then e.work[e.work.len - 1].want = want
  id
}

fn names e ref Expansion, tree ref types.Source, scope ref Scope, first u32 -> u32 = {
  var name = first
  var head = u32 0
  var prior = u32 0
  while name != 0 {
    let n = tree.nodes[int name]
    let id = append e n e.inferred[int name] 0
    if prior == 0 then head = id else e.nodes[int prior].next = id
    bind e scope id 0 0
    name = n.next
    prior = id
  }
  head
}

fn selected q ref instance.Queue, t ref types.Table, sites slice instance.Call, fnc int, source u32 -> u32 = {
  let f = q.functions[fnc]
  for edge in sites[f.first..f.end] {
    if edge.node == source && edge.target != 0 then return instance.structural_target q t f edge.target
  }
  0
}

fn branches kind parse.Kind -> bool = match kind {
  parse.If | parse.IfLet | parse.Match | parse.Select | parse.Arm | parse.Case => true
  _ => false
}

-- A block's result can view what encloses the block, but not what the block
-- holds, nor a value made for the result. If the value converts to a view, a
-- parameter or a reference in the block counts as held there. One that is a
-- view already can come from a parameter: fn T -> T can return it.
-- The paths of a choice each convert where they end, so an array there stays
-- in its place. One of a fixed size is a new value, as after a nested block.
fn escapes e ref Expansion, tree ref types.Source, t ref types.Table, scope Scope, source u32, converts bool -> bool = {
  var id = source
  var n = types.operand tree id
  let part = n.kind == parse.Index && tree.nodes[int n.b].kind == parse.Range
  var refers = !converts && !part
  loop {
    if converts || id != source then match (instance.outer t e.inferred[int id]).kind {
      types.View | types.Slice | types.Ref => { refers = true }
      _ => { }
    }
    if n.kind != parse.Field && n.kind != parse.Index then break
    id = n.a
    n = types.operand tree id
  }
  if n.kind != parse.Name then return !refers
  let slot = tree.refs[int n.token]
  if slot <= 0x80000000 then return false
  (lookup e scope slot).ordinal > scope.floor && (converts || !refers)
}

-- Mark the synthetic let with its binding in c. A value parameter
-- captures its argument even if the formal name is a blank.
-- Inline parameters in argument order. A block argument occupies
-- a lexical position but has no runtime value or stack slot.
-- A synthetic parameter lives for the whole expanded call.
-- A zero target would release its stack after the initializer.
-- A parameter names the caller's place unless the call needs a copy.
-- A variable-size result could be the parameter, and is no copy of it.
-- The body's last value converts to the declared view or option there.
fn invoke e ref Expansion, q ref instance.Queue, t ref types.Table, tree ref types.Source, index int, call parse.Node, target u32, closure Binding -> u32 = {
  let current = e.work[index].scope
  var scope = Scope { locals = current.locals, local_return = e.work[index].dest, home = e.work[index].dest }
  var params = u32 0
  var code = u32 0
  var signature = u32 0
  var callee = u32 0
  if closure.closure != 0 then {
    let captured = e.work[closure.capture].scope
    scope.fnc = captured.fnc
    scope.site = captured.site
    scope.last = captured.last
    scope.home = captured.home
    scope.floor = e.bindings[scope.last].ordinal
    callee = closure.signature
    code = closure.closure
    params = tree.nodes[int code].a
  } else {
    scope.fnc = int target - 1
    let f = q.functions[scope.fnc]
    let decl = tree.nodes[int tree.definitions[int f.member].node]
    params = decl.a
    callee = f.signature
    code = decl.c
    scope.top = code
    scope.site = 1
    scope.floor = input.LOCALS
  }
  signature = t.items[int callee].a
  let grows = lending.grows t tree callee
  var head = u32 0
  var last = u32 0
  var outer = current
  var arg = call.b
  while arg != 0 {
    let formal = tree.nodes[int params]
    let param = t.items[int signature]
    if signature != 0 && (instance.outer t param.a).kind == types.Function then {
      if tree.nodes[int arg].kind != parse.Block then {
        e.error = ExpectedBlock
        return 0
      }
      bind e scope params arg index
      e.bindings[scope.last].signature = param.a
    } else {
      var value = child e outer arg false
      if (instance.outer t param.a).kind == types.Ref && (instance.outer t e.inferred[int arg]).kind != types.Ref then {
        let op = token e call.token 0 0
        e.tokens[int op].kind = lex.Ref
        value = append e { kind = parse.Prefix, token = op, a = value } param.a 0
      }
      outer.locals = outer.locals + 1
      let name = append e { kind = parse.Name, token = call.token } param.a 0
      bind e scope name 0 0
      let kept = lending.kept tree (if params != 0 then params else code)
      let lent = !grows && !kept && !lending.copied tree arg && lending.place tree arg
      let id = append e { kind = parse.Let, flags = (if lent then lending.LENT else byte 0), token = call.token, a = name, b = value, c = name } e.unit name
      if last == 0 then head = id else e.nodes[int last].next = id
      last = id
    }
    arg = tree.nodes[int arg].next
    params = formal.next
    signature = param.b
  }
  let body = child e scope code false
  let want = instance.result t callee
  let kind = (instance.outer t want).kind
  if body != 0 && (kind == types.View || kind == types.Slice || kind == types.Optional) then e.work[e.work.len - 1].want = want
  if last == 0 then return body
  e.nodes[int last].next = body
  head
}

-- Only the expression structure changes. Keep declarations and
-- member references in the original source. Copied names get a
-- fresh token when their lexical slot needs remapping.
-- Placement has closed the channel graph. Reuse the source
-- decision on each expanded occurrence of a channel constructor.
-- After inlining, cleanup in the caller resumes at the
-- invocation, even when the block was its last statement.
fn visit e ref Expansion, q ref instance.Queue, t ref types.Table, tree ref types.Source, sites slice instance.Call, index int = {
  let step = e.work[index]
  let scope = step.scope
  let id = int step.source
  var node = tree.nodes[id]
  var inner = scope
  var value = e.inferred[id]
  var target = e.targets[id]
  let f = q.functions[scope.fnc]
  for operand in t.operands[int f.first_operand..int f.end_operand] {
    if operand.node == step.source then value = operand.ty
  }
  let last = !step.list || node.next == 0 || node.kind == parse.Arm || node.kind == parse.Case
  let want = if last then step.want else 0
  let actual = (instance.outer t value).kind
  let wanted = (instance.outer t want).kind
  let views = wanted == types.View || wanted == types.Slice
  let within = if views && branches node.kind then want else 0
  if views && value != 0 && actual != types.Never then {
    let made = if within != 0 || node.kind == parse.Block then actual == types.Fixed && (within != 0 || step.list) else escapes e tree t scope step.source (actual != wanted && actual != types.View && actual != types.Slice)
    if made then {
      e.error = EscapingTail
      return
    }
  }
  if want != 0 && value != 0 && actual != types.Never && actual != wanted && (node.kind == parse.Block || within != 0) then value = want
  if node.kind == parse.Let then node.a = names e tree inner node.a
  var rest = inner
  if step.count then rest.site = rest.site + 1
  node.next = if step.list then child e rest node.next true else 0
  if node.next != 0 then {
    let next = ref e.work[e.work.len - 1]
    next.count = step.count
    next.want = step.want
  }
  match node.kind {
    parse.Call => {
      let head = tree.nodes[int node.a]
      let slot = tree.refs[int head.token]
      var closure = Binding { }
      if head.kind == parse.Name && slot > 0x80000000 then closure = lookup e scope slot
      let callee = selected q t sites scope.fnc step.source
      if closure.closure != 0 || callee != 0 && q.functions[int callee - 1].blocks[0] != 0 then {
        node.b = invoke e q t tree index node callee closure
        node.kind = parse.Block
        node.a = 0
        node.c = step.dest
        target = 0
      } else {
        if callee != 0 then {
          target = callee
          node.a = append e head e.inferred[int node.a] e.targets[int node.a]
        }
        node.b = child e scope node.b true
      }
    }
    parse.Name => {
      let slot = tree.refs[int node.token]
      if slot > 0x80000000 then {
        let b = lookup e scope slot
        node.token = token e node.token (0x80000000 + u32 b.slot) b.name
        if target & instance.NARROWED == 0 then target = b.name
      }
    }
    parse.Block | parse.Let => {
      if node.kind == parse.Block then node.a = 0
      node.b = child e scope node.b (node.kind == parse.Block)
      if node.b != 0 then {
        let first = ref e.work[e.work.len - 1]
        first.count = step.source == scope.top
        if node.kind == parse.Block then first.want = want
      }
    }
    parse.If | parse.IfLet | parse.For | parse.While | parse.Match => {
      if node.kind == parse.IfLet || node.kind == parse.For then bind e inner step.dest 0 0
      node.a = child e scope node.a false
      node.b = tail e inner node.b (node.kind == parse.Match) within
      if node.kind == parse.If || node.kind == parse.IfLet then node.c = tail e scope node.c false within
    }
    parse.Case => {
      node.d = names e tree inner node.d
      node.a = child e scope node.a false
      node.b = child e scope node.b false
      node.c = tail e inner node.c false within
    }
    parse.Arm => {
      node.a = names e tree inner node.a
      node.b = tail e inner node.b false within
    }
    parse.Binary | parse.Index | parse.Assign | parse.Range => {
      if node.kind == parse.Assign && tree.nodes[int node.a].kind == parse.Name then {
        let slot = tree.refs[int tree.nodes[int node.a].token]
        if slot > 0x80000000 then node.token = token e node.token 0 (lookup e scope slot).name
      }
      node.a = child e scope node.a false
      node.b = child e scope node.b false
    }
    parse.Select => node.a = tail e scope node.a true within
    parse.Multi | parse.Await | parse.Construct => node.a = child e scope node.a true
    parse.Return | parse.Named | parse.Prefix | parse.Assert | parse.Panic | parse.Field | parse.Loop | parse.Unary => {
      if node.kind == parse.Return then {
        node.d = if node.b == 0 then scope.local_return else scope.home
        if node.d != 0 then e.nodes[int node.d].d = node.d
      }
      node.a = child e scope node.a false
    }
    _ => { }
  }
  if t.parents.len != 0 && node.kind == parse.Call then {
    while t.parents.len <= int step.dest { push t.parents 0 }
    t.parents[int step.dest] = t.parents[id]
  }
  e.statements[int step.dest] = scope.site
  e.nodes[int step.dest] = node
  e.inferred[int step.dest] = value
  e.targets[int step.dest] = target
}

-- The call table has specialized field positions after the nodes.
-- Leave those indices intact when assigning fresh node numbers.
-- The work list is in breadth-first order. A next link is a
-- sibling, including when visit also queues its arguments.
-- The source slices keep their original lengths. Append clones
-- directly to the parser buffers so original node IDs stay valid
-- without retaining a second copy of the entire source graph.
fn expand e ref Expansion, q ref instance.Queue, t ref types.Table, tree ref types.Source, sites slice instance.Call, inferred slice u32, targets slice u32, owners view u16 = {
  e.unit = types.intern t types.Unit 0 0
  for slot in tree.refs[0..tree.input.tokens.len] { push e.refs slot }
  for extra in tree.refs[tree.input.tokens.len..tree.refs.len] { push e.extra extra }
  for value in inferred { push e.inferred value }
  for value in targets {
    push e.targets value
    push e.statements 0
  }
  while e.nodes.len < targets.len {
    push e.nodes parse.Node { }
    push e.inferred 0
  }
  push e.bindings Binding { }
  for i in 0..q.functions.len {
    push e.roots 0
    let f = q.functions[i]
    if !f.live || f.blocks[0] != 0 then continue
    for edge in sites[f.first..f.end] {
      if edge.target == 0 || q.functions[int edge.target - 1].blocks[0] == 0 then continue
      let decl = tree.nodes[int tree.definitions[int f.member].node]
      var scope = Scope { fnc = i, top = decl.c, site = 1 }
      var param = decl.a
      while param != 0 {
        bind e scope param 0 0
        param = tree.nodes[int param].next
      }
      e.roots[i] = child e scope decl.c false
      break
    }
  }
  var i = 0
  while i < e.work.len && e.error == Ok {
    let first = e.work.len
    if e.work[i].parent == 0 then e.work[i].root = i
    visit e q t tree sites i
    for j in first..e.work.len {
      e.work[j].parent = if e.work[j].dest == e.nodes[int e.work[i].dest].next then e.work[i].parent else i + 1
      e.work[j].root = e.work[i].root
    }
    i = i + 1
  }
  if e.error == Ok && e.work.len >= 4096 then outline e q t tree owners
  for extra in e.extra { push e.refs extra }
}

-- Release the expansion queue and binding chains before lowering.
-- Keep the resolver's two token tables followed by call targets,
-- inferred types, body roots and the statement for each copied node.
fn pack q ref instance.Queue, t ref types.Table, tree ref types.Source, sites slice instance.Call, inferred slice u32, targets slice u32, nodes_data ref buffer parse.Node, tokens_data ref buffer lex.Token, refs_data ref buffer u32, owners view u16 -> Fault = {
  var extra_data = buffer u32
  var inferred_data = buffer u32
  var targets_data = buffer u32
  var roots_data = buffer u32
  var statements_data = buffer u32
  var work_data = buffer Visit
  let failure = {
    var e = Expansion { nodes = nodes_data, tokens = tokens_data, refs = refs_data, extra = ref extra_data, inferred = ref inferred_data, targets = ref targets_data, roots = ref roots_data, work = ref work_data, statements = ref statements_data }
    expand e q t tree sites inferred targets owners
    e.error
  }
  for v in targets_data { push refs_data v }
  for v in inferred_data { push refs_data v }
  for v in roots_data { push refs_data v }
  for v in statements_data { push refs_data v }
  release extra_data inferred_data targets_data roots_data statements_data work_data
  failure
}

-- The last reference to the expansion has gone out of scope.
-- Return these pages to the cell before allocating the SSA scratch.
fn release extra_data ref buffer u32, inferred_data ref buffer u32, targets_data ref buffer u32, roots_data ref buffer u32, statements_data ref buffer u32, work_data ref buffer Visit = {
  trim extra_data
  trim inferred_data
  trim targets_data
  trim roots_data
  trim statements_data
  trim work_data
}

-- Bound SSA growth after expansion. Count descendants and find the
-- lowest local and earliest return target in each subtree. Ancestors
-- always have smaller node numbers. A unit invocation with no outer
-- references or exits can run in its own frame. Leave large wrappers
-- in place so their smaller nested invocations can move instead.
-- Only tokens of local uses were copied. Keep binding node IDs
-- stable and rebase those slots and the invocation's own returns.
fn outline e ref Expansion, q ref instance.Queue, t ref types.Table, tree ref types.Source, owners view u16 = {
  var i = e.work.len
  while i > 0 {
    i = i - 1
    let v = ref e.work[i]
    let n = e.nodes[int v.dest]
    v.nodes = v.nodes + 1
    if n.kind == parse.Name then {
      let slot = e.refs[int n.token]
      if slot > 0x80000000 && int (slot - 0x80000000) < v.lowest then v.lowest = int (slot - 0x80000000)
    }
    if n.kind == parse.Return then v.escape = n.d
    if v.parent == 0 then continue
    let parent = ref e.work[v.parent - 1]
    parent.nodes = parent.nodes + v.nodes
    if v.lowest < parent.lowest then parent.lowest = v.lowest
    if v.escape < parent.escape then parent.escape = v.escape
  }
  for index in 0..e.work.len {
    let v = ref e.work[index]
    let root = e.work[v.root]
    if root.nodes < 4096 || v.parent == 0 then continue
    let id = int v.dest
    let n = e.nodes[id]
    v.helper = e.work[v.parent - 1].helper
    if v.helper != 0 then {
      let h = e.work[v.helper - 1]
      if n.kind == parse.Name && e.refs[int n.token] > 0x80000000 then e.refs[int n.token] = e.refs[int n.token] - u32 h.scope.locals
      if n.kind == parse.Return && n.d == h.dest then e.nodes[id].d = h.body
      continue
    }
    if n.kind != parse.Block || n.c != v.dest || v.nodes < 128 || v.nodes >= 4096 || v.lowest <= v.scope.locals || v.escape < v.dest || e.inferred[id] != e.unit then continue
    let owner = root.scope.fnc
    let f = q.functions[owner]
    let info = tree.definitions[int f.member]
    if tree.nodes[int info.node].flags != 0 then continue
    if q.functions.len >= input.FUNCTIONS then {
      e.error = BodyLimit
      return
    }
    let signature = types.intern t types.Function 0 0
    if t.items[int signature].plain == 0 then types.normalize_range t tree (int signature) (int signature + 1)
    owners[q.functions.len] = u16 owner
    push q.functions instance.Function { member = f.member, signature = signature, live = true, suspends = f.suspends }
    let name = token e (u32 info.token) (u32 info.token + 1) 0
    let head = append e { kind = parse.Name, token = name } signature 0
    v.helper = index + 1
    v.body = append e n e.unit 0
    if e.error != Ok then return
    push e.roots v.body
    e.statements[int v.body] = e.statements[id]
    e.nodes[int v.body].next = 0
    e.nodes[int v.body].c = v.body
    if n.d == v.dest then e.nodes[int v.body].d = v.body
    e.nodes[id] = parse.Node { kind = parse.Call, token = n.token, a = head, next = n.next }
    e.targets[id] = u32 q.functions.len
  }
}
