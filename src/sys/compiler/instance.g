-- Resolve a call against its declaration before erasing type names.
-- Variable numbers are local to a signature. A replacement prelude
-- printer can receive no bindings and still use its signature letters.
type Function = rec
  member u32,
  blocks arr 4 u16,
  arity int,
  bindings arr 8 u32,
  signature u32,
  first_use u32,
  body u32,
  sources u32,
  shrinks u32,
  global_shrinks u64,
  definition u32,
  shrinking bool,
  stacks int,
  base int,
  first int,
  end int,
  first_operand u32,
  end_operand u32,
  first_slot u32,
  end_slot u32,
  previous u32,
  vertex u32,
  live bool,
  static_data bool,
  wide bool,
  far bool,
  started bool,
  initializes bool,
  suspends bool,
  reached bool,
  follows u32,
  next u32,
  rank u32

const BUCKETS int = 4096

-- Function instances and their literal blocks share one call graph.
-- Only functions have code identities. A block belongs to the syntax
-- of its enclosing function, but its calls originate at its own vertex.
-- For a block, parent is its enclosing vertex. For a function
-- (site zero), parent indexes the instance with its block arguments.
type Vertex = rec
  site u32,
  parent u16,
  next u16,
  last u32,
  initializer u16,
  effects byte,
  color byte

const SUSPENDS byte = 1
const STARTS byte = 2

-- Keep the first type in the syntax slot. A specialization
-- only needs entries for operands whose types differ.
type Operand = rec node u32, ty u32

type LocalSlot = rec token u32, position u32

-- What a function or a block does to persistent storage, or what a
-- global's initializer calls. The vertex is 0 in an initializer. The target
-- of a read or a write is a root's definition plus one, or 0 for the private
-- records of the default store. That of a started program is the spawn, and
-- that of an initializer the vertex that it calls.
type StoreKind = enum#byte Reads#0 | Writes#1 | Programs#2 | Initializes#3

type Store = rec
  vertex u32,
  owner u32,
  target u32,
  kind StoreKind

type Queue = rec
  check_only bool,
  declarations bool,
  globals int,
  entry_stacks int,
  program u32,
  clock u32,
  active u32,
  suspending_global u32,
  unchecked_trim bool,
  has_globals bool,
  peer_error u32,
  count int,
  edge_count int,
  used int,
  cursor int,
  buckets arr BUCKETS u32,
  literals arr BUCKETS u16,
  functions buffer Function

-- Keep only the typed operands that placement must revisit.
-- Type IDs fit in 16 bits. Zero first_use means no sites in
-- this body, including any block literals written in it.
type UseKind = enum#byte Layout#0 | Message#1 | Encoded#2 | Stored#3 | Spawned#4 | Mapped#5 | BoundCopy#6 | PartCopy#7 | ExplicitCopy#8 | ReadLink#9 | EscapingResult#10 | LoanCheck#11 | GlobalMove#12 | BindingStack#13 | ReleaseStack#14 | HoldStack#15 | NextArm#16 | JoinArms#17 | EndStatement#18 | Suspension#19 | Inplace#20 | EnterBlock#21 | LeaveBlock#22 | CopyStack#23

-- For LoanCheck the statement indexes the loan that carries
-- the actual statement. CopyStack claims and holds a copy that a call's
-- caller may make. HoldStack uses zero for a known place
-- or a loan index to resolve a choice. For NextArm, JoinArms and EndStatement
-- it counts pending places contributed by this expression.
type Use = rec
  statement u32,
  ty u16,
  kind UseKind,
  last bool,
  token u32,
  ordinal u32,
  stacks u64

fn use_site statement u32, value u32, kind UseKind -> Use = Use { statement, u16 value, kind, false, 0, 0, 0 }

-- A borrowed result can depend on any of the 32 parameters.
-- Callers are checked before callees. Record the possible sources
-- as we visit operands and filter each argument in callee order.
-- A direct join has no callee. A return carries its diagnostic site.
-- A join of a shrinkable global with another root is a clash, told where
-- the arms join. What reads the joined value does not tell it again.
-- At the end of a scope, end_of says which kind it is, of_record that the
-- value is a record holding the references, and unheld that a field took a
-- view of a new array, which no scope keeps. One that escaped is told there.
type Loan = rec
  root_name u32,
  caller_name u32,
  token u32,
  prior u32,
  source u32,
  retarget u32,
  link_store bool,
  link_join bool,
  arm_join bool,
  unrooted bool,
  clash bool,
  told bool,
  to_coroutine bool,
  first_closed u16,
  shrink u16,
  field byte,
  whole bool,
  undivided bool,
  affected u64,
  invalidated bool,
  callback bool,
  given bool,
  shrink_root u32,
  operation u32,
  checked_place u32,
  block_result u32,
  temporary_base bool,
  by_address bool,
  handle bool,
  handle_event bool,
  in_field bool,
  writing bool,
  global_only bool,
  live u32,
  alternatives u32,
  held u32,
  receiver u16,
  holds_root bool,
  when_called u16,
  through_parameter bool,
  whole_of u16,
  outer_count u16,
  last_local u16,
  last_fixed u16,
  last_temp u32,
  before_scope u32,
  limit u32,
  rank u32,
  scope_end bool,
  end_of byte,
  of_record bool,
  escaped bool,
  unheld bool,
  single_place bool,
  conflict bool,
  other_name u32,
  joining bool,
  stored bool,
  sources u32,
  definition u32,
  shrinking bool,
  statement u32,
  callee u16,
  argument byte,
  complete bool,
  writable bool,
  static_data bool,
  wide bool,
  far bool,
  mapping_owner u16,
  local u16

-- Results share one root. A reference inside an owned result
-- must survive storage even if the caller discards that result.
fn result_loans t ref types.Table, tree ref types.Source, signature u32 -> bool, bool = {
  var list = t.items[int signature].b
  var borrowed = false
  while list != 0 {
    let item = t.items[int list]
    if reference t item.a then borrowed = true else if contains t tree item.a Roots then return true, true else if borrows t item.a then borrowed = true
    list = item.b
  }
  borrowed, false
}

fn loan t ref types.Table, item Loan -> u32 = {
  push t.loans item
  u32 t.loans.len
}

-- A loan of a local keeps its slot through projections and calls.
-- A temporary outlives no binding, so it sorts above every
-- named slot when testing which loans cross a scope boundary.
-- Deeper bindings die first. At equal depth a fixed place
-- dies before the data stack held by the statement.
-- A fixed temporary made by a match subject can outlive an
-- inner arm but never the statement that evaluated the subject.
fn local_loan t ref types.Table, tree ref types.Source, value u32, access Access -> Loan = {
  if !access.expires then return Loan { }
  let slot = borrow_root t value access & PARTIAL - 1
  let local = if slot == 0 && access.temporary then PARTIAL else slot
  let owner = if access.owner != 0 then access.owner else value
  let held = contains t tree owner VariableSize
  let depth = if local == PARTIAL then t.scope + 1 else access.scope
  let rank = 3 * depth + (if local == PARTIAL then u32 0 else if held then u32 1 else u32 2)
  let temp = if !held && local == PARTIAL then u32 t.loans.len + 1 else u32 0
  Loan { root_name = access.token, local = local, rank = rank, last_temp = temp, last_fixed = (if held || temp != 0 then u16 0 else local) }
}

fn stored_loan t ref types.Table, tree ref types.Source, value u32, access Access -> u32 = {
  if !t.recording_body || access.loan != 0 then return access.loan
  if access.root == STATIC then return loan t { static_data = true }
  if access.expires then return loan t (local_loan t tree value access)
  0
}

-- A block or arm can keep a data stack until its statement
-- ends. A binding must also outlive that stack. Check the scope
-- even when the caller immediately consumes the returned view.
fn close_loan t ref types.Table, value u32, source u32, mark int, scope_end bool, before_scope u32 -> u32 = {
  if source == 0 || !scope_end && !reference t value then return source
  let site = loan t { source = source, before_scope = before_scope, first_closed = u16 (mark + 1), statement = t.statement, scope_end = scope_end, rank = 3 * t.scope, undivided = t.loans[int source - 1].undivided }
  push t.uses (use_site site value LoanCheck)
  site
}

-- A view of a value itself is rooted in the value, whatever it refers to.
fn viewed_loan t ref types.Table, tree ref types.Source, value u32, access Access -> u32 = {
  let own = t.recording_body && access.loan != 0 && !borrows t value
  if own && access.temporary && !contains t tree value Mapping then {
    return loan t { root_name = access.token, local = PARTIAL, rank = 3 * (t.scope + 1), last_temp = u32 t.loans.len + 1 }
  }
  if own && t.loans[int access.loan - 1].given then return loan t (local_loan t tree value access)
  stored_loan t tree value access
}

-- A record that holds references is rooted in the binding it lies in.
-- A new one is rooted where they point, which its loan says if any does.
fn held_loan t ref types.Table, tree ref types.Source, value u32, target u32, access Access -> u32 = {
  if access.loan == 0 && access.temporary && !reference t target && contains t tree value TupleRoots then return 0
  if borrows t target then viewed_loan t tree value access else stored_loan t tree value access
}

-- A place outlives the statement that stores to it. So it cannot hold a
-- reference into a temporary, also when a view field borrows an array.
-- Nor can it hold one into a binding of a rank from limit, whose scope
-- ends before the place's.
fn stored_in t ref types.Table, target u32, source u32, token u32, place u32, limit u32, before_scope u32 = {
  if !t.recording_body || source == 0 then return
  let site = loan t { source = source, token = token, operation = place, first_closed = PARTIAL, limit = limit, before_scope = before_scope, statement = t.statement }
  push t.uses (use_site site target LoanCheck)
}

-- A block's result is read after the block and its parameters are gone.
-- What the caller gave it is not (block_parameters).
fn leaves_block t ref types.Table, tree ref types.Source, value u32, result u32, access Access, scope u32 = {
  if !borrows t result && !contains t tree result TupleRoots then return
  stored_in t result (held_loan t tree value result access) 0 0 (3 * (scope + 1) + 1) 0
}

-- An array can be lent after leaving this block. Move its
-- local place onto the statement stack before the conversion.
-- The value's stack stays, but the binding's name ends here. A block that
-- a call takes ends with its result, which leaves_block checks by name.
fn leave_scope t ref types.Table, tree ref types.Source, value u32, access Access, mark int, before_scope u32, body bool -> Access = {
  var out = access
  let several = (outer t value).kind == types.Tuple
  let composite = t.recording_body && !reference t value && contains t tree value (if several then TupleRoots else Roots)
  var source = access.loan
  let varies = t.recording_body && !reference t value && contains t tree value VariableSize
  if (composite || varies) && access.expires && !access.temporary then source = stored_loan t tree value access
  if body then {
    if reference t value || composite || varies then out.loan = source
  } else if reference t value || composite then {
    if source == 0 && access.expires && access.token != 0 && reference t value then source = stored_loan t tree value access
    out.loan = close_loan t value source mark true before_scope
    if composite && !several && out.loan != 0 then t.loans[int out.loan - 1].of_record = true
  } else if varies && source != 0 then {
    out.loan = loan t { source = source, before_scope = before_scope, first_closed = u16 (mark + 1), scope_end = true, rank = 3 * t.scope, undivided = t.loans[int source - 1].undivided }
  }
  if access.expires && int (access.storage & PARTIAL - 1) > mark && sized (outer t value).kind && contains t tree value VariableSize then {
    out.storage = 0
    out.temporary = true
  }
  out
}

-- A part read through this reference counts as all of what the
-- reference is in. A var reference may also move to another field of
-- its root, so it counts as all of its root itself.
fn undivided t ref types.Table, source u32, mutable bool -> u32 = {
  if source == 0 then return 0
  let item = t.loans[int source - 1]
  loan t { source = source, field = (if mutable then byte 0 else item.field), whole = mutable, undivided = true, sources = item.sources, definition = item.definition, shrinking = item.shrinking, static_data = item.static_data, far = item.far }
}

fn join_loan t ref types.Table, prior u32, source u32 -> u32 = {
  if prior == 0 then return source
  if source == 0 || source == prior then return prior
  loan t { prior = prior, source = source }
}

-- The placement walk joins arguments and the result before it
-- enters the argument expressions. Insert the tracked targets
-- at the call's cursor. Ordinary reads append at the end.
fn join_use t ref types.Table, ty u32, cursor int -> int = {
  if !t.recording_body then return cursor
  let target = placement.tracked t ty true
  if target == 0 then return cursor
  reserve_value t target cursor
}

-- Reserve storage for a binding, branch result or synchronous
-- argument. Scalar values already have a known inline extent.
fn reserve_value t ref types.Table, value u32, cursor int -> int = {
  if !t.recording_body then return cursor
  match (outer t value).kind {
    types.Tuple | types.Named | types.Optional | types.Array | types.Fixed | types.Bound | types.Buffer | types.Slice | types.Object | types.Ref | types.Packed => return layout_use t value cursor Layout
    _ => return cursor
  }
}

-- Reserve binding storage before walking the initializer. A tuple
-- lays out each result in order. Payloads still follow evaluation.
fn layout_use t ref types.Table, target u32, cursor int, kind UseKind -> int = {
  var i = t.uses.len
  var site = use_site t.statement target kind
  site.ordinal = u32 i
  if kind == Layout && cursor < i && t.uses[cursor].kind == Layout && t.uses[cursor].ty == site.ty && t.uses[cursor].statement == site.statement then return cursor + 1
  push t.uses site
  while i > cursor {
    t.uses[i] = t.uses[i - 1]
    i = i - 1
  }
  t.uses[cursor] = site
  cursor + 1
}

fn reverse_uses sites view Use = {
  for i in 0..sites.len / 2 {
    let j = sites.len - 1 - i
    let temp = sites[i]
    sites[i] = sites[j]
    sites[j] = temp
  }
}

-- The checker needs the destination's type before checking the
-- value, and the base before its index. Placement follows evaluation
-- order. Rotate the two adjacent ranges without changing either one.
fn value_first t ref types.Table, first u32, split u32 = rotate t first split (u32 t.uses.len)

fn rotate t ref types.Table, first u32, split u32, end u32 = {
  if first >= split || split == end then return
  reverse_uses t.uses[int first..int split]
  reverse_uses t.uses[int split..int end]
  reverse_uses t.uses[int first..int end]
}

fn finish_uses t ref types.Table, first int -> u32 = {
  if first == t.uses.len then return 0
  t.uses[t.uses.len - 1].last = true
  u32 (first + 1)
}

fn bucket f Function -> int = {
  var slot = int f.member
  for block in f.blocks { slot = (slot * 131 + int block) % BUCKETS }
  for ty in f.bindings { slot = (slot * 131 + int ty) % BUCKETS }
  slot
}

fn lookup q ref Queue, f Function, slot int -> u32 = {
  var id = q.buckets[slot]
  while id != 0 {
    let other = q.functions[int id - 1]
    if other.member == f.member then {
      var same = true
      for i in 0..f.blocks.len { if other.blocks[i] != f.blocks[i] then same = false }
      for i in 0..f.bindings.len { if other.bindings[i] != f.bindings[i] then same = false }
      if same then return id
    }
    id = other.next
  }
  0
}

fn vertex q ref Queue, t ref types.Table -> u32 = {
  if q.count == 65535 then {
    types.fail t "too many function instances"
    return 0
  }
  q.count = q.count + 1
  u32 q.count
}

fn require q ref Queue, t ref types.Table, f Function -> u32 = {
  let slot = bucket f
  let found = lookup q f slot
  if found != 0 then return found
  var entry = f
  entry.vertex = vertex q t
  if entry.vertex == 0 then return 0
  entry.next = q.buckets[slot]
  push q.functions entry
  q.buckets[slot] = u32 q.functions.len
  u32 q.functions.len
}

-- Keep the syntax position of a selected call until we know which
-- instances survive erasure. The checker reserves edge zero of 2^18.
type Call = rec
  node u32,
  target u32,
  destination u16,
  caller u16,
  before u32

-- The syntax walk needs every selected call in order, even in a
-- block that is never invoked. Cycle checking follows the linked
-- edges from the actual caller, in reverse order.
fn connect q ref Queue, t ref types.Table, edges ref buffer Call, node u32, target u32, destination u32 = {
  if q.active != 0 then {
    if q.edge_count == 262143 then {
      types.fail t "too many calls"
      return
    }
    q.edge_count = q.edge_count + 1
  } else if target != 0 then store q t destination Initializes
  push edges Call { node, target, u16 destination, u16 q.active, t.read_cursor }
}

fn store q ref Queue, t ref types.Table, target u32, kind StoreKind = push t.stores Store { q.active, t.member, target, kind }

fn call q ref Queue, t ref types.Table, edges ref buffer Call, node u32, f Function -> u32 = {
  let id = require q t f
  if id != 0 then connect q t edges node id q.functions[int id - 1].vertex
  id
}

type Body = rec
  edge u32,
  end u32,
  read u32,
  stop u32,
  first_type u32,
  end_type u32,
  first_use u32,
  first_loan u32,
  end_loan u32

-- A read checks the global immediately. Calls queue their bodies.
-- Pause the enclosing body at each new global, then resume after
-- the initializer has queued its own calls. Edges of a literal
-- belong to its enclosing syntax, even when it is never called.
-- A function destination without a call target marks prog. Queue
-- it for type checking only. It contributes no call or effect.
-- Specializations before a read precede the initializer it demands.
fn discover stack ref buffer Body, count int, graph view Vertex, s ref snapshot.Snapshot, nodes slice parse.Node, edges slice Call, t ref types.Table, demanded ref buffer u32, order ref buffer u16, replay bool -> int, u32 = {
  var depth = count
  while depth != 0 {
    let v = stack[depth - 1]
    if v.first_type < v.end_type && t.concrete[int v.first_type].before <= v.read then {
      push demanded v.first_type
      stack[depth - 1].first_type = v.first_type + 1
    } else if v.read < v.stop && (v.edge == v.end || v.read < edges[int v.edge].before) then {
      let member = t.reads[int v.read]
      stack[depth - 1].read = v.read + 1
      let d = s.definitions[int member]
      if d.mark != 0 == replay && nodes[int d.node].kind == parse.Global && nodes[int d.node].b != 0 then return depth, member + 1
    } else if v.edge < v.end then {
      let edge = edges[int v.edge]
      stack[depth - 1].edge = v.edge + 1
      let dest = int edge.destination - 1
      if replay && edge.target == 0 && graph[dest].site == 0 then continue
      if graph[dest].color != 0 then continue
      graph[dest].color = 1
      if edge.target != 0 then graph[dest].parent = u16 edge.target
      push order (u16 dest)
    } else depth = depth - 1
  }
  return 0, 0
}

-- A child can introduce a shared callee before an implicit printer.
-- The complete graph picks type errors. After that, replay just the
-- executable's checked calls and reads to order suspension errors.
fn executable_order graph view Vertex, s ref snapshot.Snapshot, nodes slice parse.Node, executable slice u32, sites slice Call, bodies slice Body, t ref types.Table, demanded ref buffer u32, order ref buffer u16, stack ref buffer Body = {
  trim order
  trim demanded
  for i in 0..graph.len { graph[i].color = 0 }
  var head = 0
  var depth = 0
  var cursor = 0
  loop {
    let remaining, demand = discover stack depth graph s nodes sites t demanded order true
    depth = remaining
    var member = demand
    if member == 0 then {
      if head < order.len then {
        let body_id = graph[int order[head]].last
        head = head + 1
        if body_id != 0 then depth = save stack 0 bodies[int body_id - 1]
        continue
      }
      if cursor == executable.len then break
      member = executable[cursor] + 1
      cursor = cursor + 1
    }
    let d = s.definitions[int member - 1]
    let kind = nodes[int d.node].kind
    if kind == parse.Global && d.mark != 0 then {
      s.definitions[int member - 1].mark = 0
      depth = save stack depth bodies[int d.mark - 1]
    } else if kind == parse.Function && !d.deferred && d.reverse != 0 && graph[int d.reverse - 1].color == 0 then {
      graph[int d.reverse - 1].color = 1
      push order (u16 (d.reverse - 1))
    }
  }
}

fn earlier s ref snapshot.Snapshot, member u32, prior u32 -> bool = prior == 0 || s.definitions[int member].position < s.definitions[int prior - 1].position

-- A global runs before the first coroutine. Defer its diagnostic
-- until type and cycle checks finish. A literal block has its own
-- vertex even when written in an initializer.
fn suspend q ref Queue, graph ref buffer Vertex, t ref types.Table, s ref snapshot.Snapshot = {
  if q.active != 0 then {
    let v = ref graph[int q.active - 1]
    v.effects = v.effects | SUSPENDS
  } else if s.definitions[int t.member].roles & resolve.LIVE != 0 then {
    if earlier s t.member q.suspending_global then q.suspending_global = t.member + 1
    if let waits = t.waits then {
      if waits.len == 0 || waits[waits.len - 1] != t.member then push waits t.member
    }
  }
}

-- The checker visits the last call first and reserves half the
-- instance worklist for the edge cursors (lang/check.c check_cycles).
type Visit = rec index u32, end u32

-- A repeated literal in an unused callback can point back
-- to itself. Only a cycle through a function is recursion.
-- Revisit an ordinary call after its callee. A spawned
-- coroutine suspends on its own stack.
-- First-use order is known. Reuse each call's read cursor
-- for its predecessor in the caller's reverse list.
fn cycles graph view Vertex, t ref types.Table, tree ref types.Source, edges view Call, q ref Queue, order slice u16 = {
  var initializer = q.suspending_global
  var stack = buffer Visit
  for i in 0..graph.len {
    graph[i].color = 0
    graph[i].last = 0
  }
  for i in 0..edges.len {
    let edge = edges[i]
    if edge.caller != 0 then {
      let v = ref graph[int edge.caller - 1]
      if tree.nodes[int edge.node].kind == parse.Prefix then v.effects = v.effects | STARTS
      edges[i].before = v.last
      v.last = u32 (i + 1)
    }
  }
  for vertex_id in order {
    let root = int vertex_id
    var depth = if graph[root].color == 0 then save stack 0 Visit { u32 root, graph[root].last } else 0
    while depth != 0 {
      let id = int stack[depth - 1].index
      graph[id].color = 1
      let end = stack[depth - 1].end
      if end == 0 then {
        graph[id].color = 2
        depth = depth - 1
        continue
      }
      let edge = edges[int end - 1]
      stack[depth - 1].end = edges[int end - 1].before
      let n = tree.nodes[int edge.node]
      if n.kind == parse.Prefix && n.flags == 2 then continue
      let dest = u32 edge.destination - 1
      let color = graph[int dest].color
      if color == 1 then {
        var i = depth
        while i > 0 {
          i = i - 1
          let v = stack[i].index
          if graph[int v].site == 0 then {
            if let cycles = t.cycles then {
              while i > 0 && stack[i].index != dest { i = i - 1 }
              let first = u32 cycles.len
              for item in stack[i..depth] {
                let vertex = graph[int item.index]
                if vertex.site == 0 then push cycles q.functions[int vertex.parent - 1].member
              }
              let next = if i + 1 < depth then stack[i + 1].index else dest
              var call = graph[int stack[i].index].last
              loop {
                let site = edges[int call - 1]
                let head = tree.nodes[int site.node]
                if u32 site.destination == next + 1 && !(head.kind == parse.Prefix && head.flags == 2) then break
                call = site.before
              }
              t.member = cycles[int first]
              t.statement = 1
              types.detail t 17 "recursive call" first tree.nodes[int edges[int call - 1].node].token (u32 cycles.len)
              if types.collect t then break
            }
            types.fail t "recursive call"
            return
          }
          if v == dest then break
        }
      }
      if color == 0 then {
        if depth == 32768 then {
          types.fail t "the call graph is deeper than 32768"
          return
        }
        if n.kind != parse.Prefix then stack[depth - 1].end = end
        depth = save stack depth Visit { dest, graph[int dest].last }
      } else if n.kind != parse.Prefix then {
        graph[id].effects = graph[id].effects | graph[int dest].effects
      }
    }
    if initializer == 0 && graph[root].effects & SUSPENDS != 0 then initializer = u32 graph[root].initializer
  }
  if let waits = t.waits then {
    for member in waits {
      t.member = member
      t.statement = 1
      types.reject t 20 "global initializer suspends"
      if !types.collect t then return
    }
    for v in graph {
      if v.initializer == 0 || v.effects & SUSPENDS == 0 || v.site != 0 || v.parent == 0 then continue
      t.member = u32 v.initializer - 1
      t.statement = 1
      t.subject = q.functions[int v.parent - 1].member + 1
      types.reject t 20 "global initializer suspends"
      if !types.collect t then return
    }
    return
  }
  if initializer != 0 && !t.excess_store then {
    t.member = initializer - 1
    t.statement = 1
    for v in graph {
      if u32 v.initializer == initializer && v.effects & SUSPENDS != 0 && v.site == 0 && v.parent != 0 then {
        t.subject = q.functions[int v.parent - 1].member + 1
        break
      }
    }
    types.reject t 20 "global initializer suspends"
  }
}

-- Follow outer names only. A packed tag can lead to another
-- name, but its enum arguments retain their nominal types.
fn unnamed t ref types.Table, ty u32 -> u32 = {
  var id = ty
  while t.items[int id].kind == types.Alias && t.error.len == 0 { id = t.items[int id].first }
  id
}

fn outer t ref types.Table, ty u32 -> types.Type = t.items[int (unnamed t ty)]

fn through t ref types.Table, ty u32 -> types.Type = {
  let x = outer t ty
  if x.kind == types.Ref then outer t x.a else x
}

-- What a reference reaches, also when it is optional.
fn pointee t ref types.Table, ty u32 -> types.Type = {
  var x = outer t ty
  while x.kind == types.Optional || x.kind == types.Ref { x = outer t x.a }
  x
}

fn sized k types.Kind -> bool = k == types.Fixed || k == types.Bound || k == types.Array || k == types.Buffer || k == types.View || k == types.Slice

-- Across a single outer name, the two types have the same
-- representation. A point names its scalar, keeping the span
-- for arithmetic. A packed enum retains the next inner name.
fn across t ref types.Table, src u32, dst u32, wanted bool -> bool = {
  let source = t.items[int src]
  let target = t.items[int dst]
  if source.kind == types.Alias then {
    let body = if span t src != 0 then source.plain else source.first
    return body == dst && target.kind != types.Alias && (wanted || !numeric target.kind)
  }
  target.kind == types.Alias && target.first == src && !numeric source.kind
}

type Pair = rec pattern u32, actual u32

fn unify t ref types.Table, f ref Function, pattern u32, actual u32 -> bool = {
  let dst = t.items[int pattern]
  let src = t.items[int actual]
  if dst.kind != types.Tuple || src.kind != types.Tuple then return unify_one t f pattern actual
  var a = dst.a
  var b = src.a
  while a != 0 && b != 0 {
    let x = t.items[int a]
    let y = t.items[int b]
    if t.items[int x.a].variable then {
      if !unify_one t f x.a y.a then return false
    } else if !fits t x.a y.a true then return false
    a = x.b
    b = y.b
  }
  a == b
}

-- A value can be wrapped in an option. Under a type constructor
-- the representation is fixed, including the nominal declaration of
-- each element and the count of each fixed array or bounded buffer.
-- An absent printer letter leaves the slot for a later argument.
-- Under a supplied option tag the payload must already match.
-- Matching the declaration infers its arguments through every
-- name. Under a supplied tag only one outer name can be removed.
-- A conflict while inferring arguments takes precedence.
fn unify_one t ref types.Table, f ref Function, pattern u32, actual u32 -> bool = {
  var work = arr 65 Pair
  work[0] = Pair { pattern, actual }
  var top = 1
  var whole = true
  var keeps = true
  var tags = 0
  while top != 0 {
    top = top - 1
    let pair = work[top]
    if pair.pattern == pair.actual && !t.items[int pair.pattern].variable then continue
    if pair.pattern == 0 || pair.actual == 0 then return false
    let x = t.items[int pair.pattern]
    let y = if whole then outer t pair.actual else t.items[int pair.actual]
    if whole && y.kind == types.Never then {
      if tags > 1 then return false
      continue
    }
    if x.kind == types.Variable then {
      let old = f.bindings[int x.a]
      if old == 0 then {
        if y.kind != types.Unbound then f.bindings[int x.a] = pair.actual else if tags != 0 then return false
      } else if old != pair.actual && (!whole || !across t pair.actual old true) then {
        t.conflict = true
        t.subject = pair.pattern
        t.expected = old
        t.actual = pair.actual
        return false
      }
      continue
    }
    if whole && x.kind == types.Optional then {
      work[top] = Pair { x.a, (if y.kind == types.Optional then y.a else pair.actual) }
      top = top + 1
      if y.kind == types.Optional then tags = tags + 1 else if tags != 0 then keeps = false
      continue
    }
    if whole && x.kind == types.Link && y.kind == types.Ref then {
      if tags > 1 then keeps = false
      work[top] = Pair { x.a, y.a }
      top = top + 1
      whole = false
      continue
    }
    if whole && x.kind == types.Packed && y.kind == types.Named then {
      if tags != 0 then keeps = false
      work[top] = Pair { x.a, pair.actual }
      top = top + 1
      whole = false
      continue
    }
    if whole && (x.kind == types.Slice || x.kind == types.View) then {
      if tags != 0 && x.kind != y.kind then keeps = false
      let base = through t pair.actual
      if !sized base.kind || x.kind == types.View && base.kind == types.Slice then return false
      work[top] = Pair { x.a, base.a }
      top = top + 1
      whole = false
      continue
    } else if x.kind != y.kind then return false
    if (x.kind == types.Prog || x.kind == types.Program) && t.items[int y.a].kind == types.Unit then return false
    whole = false
    if x.kind == types.Named then {
      if x.a != y.a then return false
      if tags != 0 && t.items[int pair.actual].kind == types.Alias && !across t pair.actual (unnamed t pair.actual) true then keeps = false
      work[top] = Pair { x.b, y.b }
    } else {
      if x.kind == types.Alias || x.kind == types.Cap then return false
      if x.kind == types.List || x.kind == types.Function then {
        if top + 1 == work.len then return false
        work[top] = Pair { x.b, y.b }
        top = top + 1
      } else if x.b != y.b then return false
      work[top] = Pair { x.a, y.a }
    }
    top = top + 1
  }
  keeps
}

-- A result can itself be a tuple. Each component is a value,
-- including at a branch join where numeric names must agree.
-- A quantity can supply its number. Under an existing option tag
-- keep the payload bytes, including the elements of a tuple.
fn fits t ref types.Table, target u32, value u32, wanted bool -> bool = {
  var work = buffer Pair
  var top = 0
  var pair = Pair { target, value }
  loop {
    var src = pair.actual
    var dst = pair.pattern
    var tags = 0
    while src != dst {
      if t.items[int src].kind == types.Never then {
        if tags > 1 then return false
        break
      }
      let a = unnamed t src
      let b = unnamed t dst
      if src != a && dst != b then return false
      let x = t.items[int a]
      let y = t.items[int b]
      if a == b then {
        if !across t src dst wanted then return false
        break
      }
      if y.kind == types.Optional then {
        if x.kind == types.Optional then {
          tags = tags + 1
          src = x.a
        } else if tags != 0 then return false
        dst = y.a
        continue
      }
      if y.kind == types.Cap && tags <= 1 then {
        let any = y.a == types.capability "Any"
        if x.kind == types.Cap then {
          if !any then return false
        } else if tags != 0 || !(x.kind == types.Send || x.kind == types.Receive) || !(any || y.a == types.capability "Channel") then return false
      } else if y.kind == types.Link && x.kind == types.Ref && tags <= 1 then {
        if y.a != x.a then return false
      } else if tags != 0 then return false else if y.kind == types.Tuple && x.kind == types.Tuple then {
        var left = y.a
        var right = x.a
        while left != 0 && right != 0 {
          let l = t.items[int left]
          let r = t.items[int right]
          top = save work top Pair { l.a, r.a }
          left = l.b
          right = r.b
        }
        if left != right then return false
      } else {
        var f = Function { }
        if !unify_one t f b a then return false
      }
      break
    }
    if top == 0 then return true
    top = top - 1
    pair = work[top]
  }
}

-- Copying a whole value keeps its internal offsets. A binding
-- can be a copy of a place, and a part may point outside itself.
-- Placement decides whether its concrete type contains links.
type Origin = enum#byte Whole#0 | BoundValue#1 | Component#2

-- A temporary owns its slices. A ref or view carried in it
-- can still borrow the caller's storage.
type Access = rec
  token u32,
  parameter bool,
  link_field bool,
  linked u32,
  capture u32,
  local_array bool,
  loan u32,
  scope u32,
  owner u32,
  writable bool,
  deprecated u32,
  made bool,
  made_field u32,
  made_type u32,
  place bool,
  readonly bool,
  persistent bool,
  expires bool,
  temporary bool,
  borrowed_local bool,
  range bool,
  origin Origin,
  part bool,
  unwrapped_place bool,
  root u16,
  storage u16,
  pins u32,
  parts u32

-- Projecting a field or element does not copy it. Borrowing
-- the part keeps the owner's pin. Taking its value can add one.
fn copied access Access -> Origin = if access.part then Component else access.origin

-- A try on a place keeps the source for a later binding,
-- without making the unwrapped value assignable.
fn bound_origin access Access -> Origin = {
  if access.part then return Component
  if access.origin == Whole && (access.place || access.unwrapped_place) then return BoundValue
  access.origin
}

-- A binding aliases its referent through at most one option.
-- A fresh field can carry that borrow under further wrappers.
fn reference t ref types.Table, ty u32 -> bool = {
  var x = outer t ty
  if x.kind == types.Optional then x = outer t x.a
  x.kind == types.Ref || x.kind == types.View || x.kind == types.Slice
}

fn borrows t ref types.Table, ty u32 -> bool = {
  let kind = payload_kind t ty
  kind == types.Ref || kind == types.View || kind == types.Slice
}

fn payload_kind t ref types.Table, ty u32 -> types.Kind = {
  var x = outer t ty
  while x.kind == types.Optional { x = outer t x.a }
  x.kind
}

-- Returning or passing a view borrows its backing storage for writing.
-- Passing an existing view on does not write the field that holds it.
-- The body loop then keeps the parameters that the operand may lie in.
fn lend t ref types.Table, target u32, actual u32, access Access = {
  var formal = outer t target
  if access.range && formal.kind != types.Slice then {
    t.written = true
    if access.deprecated != 0 then types.detail t 37 "deprecated field" access.deprecated 0 0
  }
  while formal.kind == types.Optional && (outer t actual).kind != types.Optional {
    formal = outer t formal.a
  }
  if formal.kind == types.View && (through t actual).kind != types.View && fits t target actual true then {
    t.written = true
    if access.readonly then types.reject t 14 "cannot write through a slice" else if access.deprecated != 0 then types.detail t 37 "deprecated field" access.deprecated 0 0
  }
}

-- Only a writable place can supply an implicit reference. Its type
-- must match the referent exactly, even for a generic parameter.
-- Check the range in the context supplied before unification.
-- An incompatible argument can still write through a deprecated field.
fn argument t ref types.Table, f ref Function, pattern u32, actual u32, access Access -> bool = {
  if t.items[int actual].kind == types.Never then return true
  if access.deprecated != 0 && access.range && (outer t (subst t f pattern)).kind != types.Slice then {
    types.detail t 37 "deprecated field" access.deprecated 0 0
    return false
  }
  var target = pattern
  let value = outer t actual
  loop {
    if target != actual && t.items[int target].kind == types.Alias && t.items[int actual].kind == types.Alias then return false
    let wrapper = outer t target
    if wrapper.kind != types.Optional || value.kind == types.Optional then break
    target = wrapper.a
  }
  let formal = outer t target
  if formal.kind == types.Ref && value.kind != types.Ref then {
    if !access.place then return false
    t.written = true
    let borrowed = types.intern t types.Ref actual 0
    if !unify t f (unnamed t target) borrowed then return false
    if !access.writable then immutable t access false
    if access.deprecated != 0 then types.detail t 37 "deprecated field" access.deprecated 0 0
    if access.made then types.detail t 14 "field only set at construction" access.made_field 0 access.made_type
    return true
  }
  let ok = if t.items[int pattern].variable then unify t f pattern actual else fits t pattern actual true
  if ok then lend t (subst t f pattern) actual access
  ok
}

fn save stack ref buffer T, top int, item T -> int = {
  if top == stack.len then push stack item else stack[top] = item
  top + 1
}

-- Rebuild only the paths to variables. Partly bound parameters
-- supply literal context only once all their variables are known.
type Part = rec id u32, left u32, right bool

fn subst t ref types.Table, f ref Function, root u32 -> u32 = {
  var path = buffer Part
  var depth = 0
  var id = root
  while t.error.len == 0 {
    let x = t.items[int id]
    if x.kind == types.Variable then {
      let ty = f.bindings[int x.a]
      if ty != 0 then id = ty
    } else if x.variable then {
      let named = x.kind == types.Named || x.kind == types.Alias
      depth = save path depth Part { id, x.a, named }
      id = if named then x.b else x.a
      continue
    }
    while depth != 0 {
      let last = depth - 1
      let part = path[last]
      let parent = t.items[int part.id]
      if !part.right && (parent.kind == types.List || parent.kind == types.Function) then {
        path[last].left = id
        path[last].right = true
        id = parent.b
        break
      }
      depth = last
      id = if part.right then types.intern t parent.kind part.left id else types.intern t parent.kind id parent.b
    }
    if depth == 0 then return id
  }
  0
}

type Place = enum#byte Temporary#0 | Rooted#1 | Immutable#2
type ArmOrder = enum#byte InOrder#0 | TypedFirst#1 | LiteralsLast#2

type Frame = rec
  paths int,
  end_paths int,
  outer_locals int,
  before_scope u32,
  node u32,
  held u32,
  prior_hold u32,
  use_start u32,
  own_arm bool,
  arm_contents u32,
  use_split u32,
  first_arm u32,
  before_arm int,
  case_result bool,
  optional_send bool,
  access Access,
  read bool,
  broke bool,
  dropped_before byte,
  dropped_arm byte,
  reads_before arr 3 int,
  reads_arm byte,
  device bool,
  explicit bool,
  atomic bool,
  mapping bool,
  serialize bool,
  send bool,
  raw_send bool,
  payload_part u32,
  bytes_last bool,
  callbacks bool,
  local_call bool,
  block_loan u32,
  caller u32,
  order ArmOrder,
  blank bool,
  deadline bool,
  pattern_origin Origin,
  pattern_owner Origin,
  pattern_root u16,
  pattern_loan u32,
  pattern_expires bool,
  pattern_global bool,
  pattern_stored bool,
  takes_handle bool,
  copied bool,
  offered bool,
  static_data bool,
  subject u32,
  heads int,
  arg u32,
  param u32,
  expected u32,
  mark int,
  fields u32,
  deferred_field u32,
  owner_token u32,
  given arr 4 u64,
  literal bool,
  narrowed int,
  place Place,
  call Function

-- A field can introduce a named scalar before that name has
-- appeared in a signature. Resolve it before the next literal.
fn field_type t ref types.Table, tree ref types.Source, f parse.Node, bindings u32 -> u32 = {
  let start = t.items.len
  let ty = types.read_until t tree f.a bindings 0 (if f.kind == parse.Global || f.kind == parse.Persist || f.kind == parse.Constant then types.Written else types.Reuse)
  types.normalize t tree start
  ty
}

-- Each completed type is visited once even when several fields
-- share the same nested record. Only the zero variant contributes.
-- A cached subtree has to fit at its new depth. A leaf has height
-- one, leaving zero for an uncached type.
type Zero = rec ty u32, field u32, height int

-- Globals can hold an as-yet-empty handle. Keep their cached
-- answers separate from the stricter construction rule.
fn has_zero t ref types.Table, tree ref types.Source, root u32, storage bool -> bool = {
  var stack = arr 65 Zero
  var depth = 0
  var id = root
  while t.error.len == 0 {
    if depth == stack.len then return false
    let x = t.items[int id]
    var height = int (if storage then x.global_height else x.zero_height)
    if height == 0 then {
      height = 1
      match x.kind {
        types.Int | types.Byte | types.Float | types.Bool | types.I8 | types.I16 | types.I32 | types.U16 | types.U32 | types.U64 | types.F32 | types.Optional | types.Array | types.Bound | types.Buffer | types.Slice | types.Object | types.Prog => { }
        types.Fixed | types.Packed => {
          stack[depth] = Zero { id, 0, 1 }
          depth = depth + 1
          id = x.a
          continue
        }
        types.Alias => {
          id = x.plain
          continue
        }
        types.Named => {
          let body = tree.nodes[int tree.nodes[int x.a].a]
          var head = body.a
          if body.kind == parse.Enumeration then {
            if body.b != 0 then {
              while head != 0 {
                let v = tree.nodes[int head]
                let tag, ok = parse.unsigned (types.spelling tree tree.nodes[int v.b]) 0xffffffffffffffff
                if !ok then return false
                if tag == 0 then break
                head = v.next
              }
            }
            if head == 0 then return false
            head = tree.nodes[int head].a
          }
          if head != 0 then {
            let field = tree.nodes[int head]
            stack[depth] = Zero { id, field.next, 1 }
            depth = depth + 1
            id = field_type t tree field x.b
            continue
          }
        }
        types.Program => return false
        _ => { if !storage then return false }
      }
    }
    if depth + height > stack.len then return false
    loop {
      if depth == 0 then return true
      let frame = stack[depth - 1]
      if height + 1 > frame.height then stack[depth - 1].height = height + 1
      if frame.field != 0 then {
        let f = tree.nodes[int frame.field]
        stack[depth - 1].field = f.next
        id = field_type t tree f t.items[int frame.ty].b
        break
      }
      height = stack[depth - 1].height
      if storage then t.items[int frame.ty].global_height = byte height else t.items[int frame.ty].zero_height = byte height
      depth = depth - 1
    }
  }
  false
}

-- The name identifies the field list. Its owner supplies both the
-- type parameters and the nominal result, also for an enum variant.
-- A counted tail is built after the fixed operands even if it
-- was written first. In particular a fixed operand may end a loan.
fn construct t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, expected u32 = {
  let token = tree.refs[int n.token]
  if token == 0 || token >= 0x80000000 then {
    let word = types.spelling tree n
    if word.len == 1 && lex.upper word[0] then types.detail t 7 "unresolved name" n.token 0 0 else types.reject t 8 "expected a constructor"
    return
  }
  let owner = types.member tree.definitions (token - 1)
  let def = tree.definitions[owner].node
  let decl = tree.nodes[int def]
  let body = tree.nodes[int decl.a]
  if decl.kind != parse.Type then {
    types.fail t "expected a type"
    return
  }
  read_index t owner
  if t.values[owner].state != fold.VISITED then fold.require t tree def 0
  var fields = body.a
  if body.kind == parse.Enumeration then {
    while fields != 0 && tree.nodes[int fields].token != token - 1 {
      fields = tree.nodes[int fields].next
    }
    if fields == 0 then {
      types.detail t 8 "expected a variant" decl.token 0 0
      return
    }
    fields = tree.nodes[int fields].a
  } else if body.kind != parse.Record then {
    types.detail t 8 "expected a record" decl.token 0 0
    return
  }
  if n.kind == parse.Name && (body.kind != parse.Enumeration || fields != 0) then {
    types.detail t 8 (if fields != 0 then "a variant takes its fields" else "expected a variant without fields") n.token 0 0
    return
  }
  let count = boot.count tree fields
  if count > 256 then {
    types.fail t "more than 256 fields"
    return
  }
  if n.kind == parse.Construct && n.a != 0 then {
    let named = tree.nodes[int n.a].kind == parse.Named
    var arg = n.a
    var supplied = u32 0
    while arg != 0 {
      let item = tree.nodes[int arg]
      if named != (item.kind == parse.Named) then {
        types.reject t 8 "mixed field syntax"
        return
      }
      supplied = supplied + 1
      arg = item.next
    }
    if !named then {
      if supplied != count then {
        types.detail t 9 "wrong number of fields" n.token count supplied
        return
      }
      var field = fields
      while field != 0 {
        let f = tree.nodes[int field]
        if f.flags & 2 != 0 then {
          types.detail t 37 "deprecated field" f.token 0 (token - 1)
          return
        }
        field = f.next
      }
    }
  }
  let vars = types.parameters t tree decl
  frame.call.signature = types.intern t types.Named def vars
  var want = outer t expected
  for _ in 0..2 {
    if want.kind == types.Optional || want.kind == types.Packed then want = outer t want.a
  }
  if want.kind == types.Named && want.a == def then { let _ = unify t frame.call vars want.b }
  frame.fields = fields
  if n.kind != parse.Construct then return
  frame.arg = n.a
  if n.a == 0 || tree.nodes[int n.a].kind != parse.Named || vars != 0 then return
  var last = fields
  if last == 0 then return
  while tree.nodes[int last].next != 0 { last = tree.nodes[int last].next }
  let tail = tree.nodes[int last]
  if !stack_sequence (outer t (field_type t tree tail 0)).kind then return
  var named = n.a
  while named != 0 {
    let arg = tree.nodes[int named]
    if lex.same (types.spelling tree tail) (types.spelling tree arg) then {
      frame.deferred_field = named
      if named == n.a then frame.arg = arg.next
      break
    }
    named = arg.next
  }
  if frame.arg == 0 then frame.arg = frame.deferred_field
}

fn next_field t ref types.Table, tree ref types.Source, frame ref Frame, calls ref buffer u32 -> u32 = {
  let a = tree.nodes[int frame.arg]
  let named = a.kind == parse.Named
  var field = frame.fields
  var i = 0
  while field != 0 {
    let f = tree.nodes[int field]
    if named && lex.same (types.spelling tree f) (types.spelling tree a) || !named && i == frame.mark then {
      let bit = u64 1 << u64 (i % 64)
      if frame.given[i / 64] & bit != 0 then types.detail t 6 "duplicate field" f.token 0 0
      if named && f.flags & 2 != 0 then types.detail t 37 "deprecated field" f.token 0 0
      if named && calls.len != 0 then calls[int frame.arg] = u32 (i + 1)
      frame.given[i / 64] = frame.given[i / 64] | bit
      frame.mark = frame.mark + 1
      frame.subject = f.token
      frame.owner_token = f.b
      frame.param = field_type t tree f t.items[int frame.call.signature].b
      return if named then a.a else frame.arg
    }
    i = i + 1
    field = f.next
  }
  types.detail t 8 "unknown field" a.token 0 frame.call.signature
  0
}

-- A later initializer can supply the type of an earlier field.
-- Keep each operand's range until the constructor is specialized.
type FieldUse = rec token u32, pattern u32, count u32

-- Move ordinary fields before owners named by in clauses.
-- Variable fields stay at the end, in written order.
fn field_uses t ref types.Table, tree ref types.Source, frame ref Frame, ranges slice FieldUse = {
  var fixed = frame.use_start
  var owners = u32 0
  var cursor = fixed
  for span in ranges {
    let ty = subst t frame.call span.pattern
    let prior = u32 t.uses.len
    let _ = join_use t ty (int cursor)
    let count = span.count + (u32 t.uses.len - prior)
    let start = cursor
    cursor = cursor + count
    if count == 0 || contains t tree ty VariableSize then continue
    var field = frame.fields
    while field != 0 {
      let f = tree.nodes[int field]
      if f.b != 0 && lex.same (parse.spelling tree.input (int f.b)) (parse.spelling tree.input (int span.token)) then break
      field = f.next
    }
    if field == 0 then {
      rotate t fixed start cursor
      fixed = fixed + count
    } else {
      rotate t (fixed + owners) start cursor
      owners = owners + count
    }
  }
}

fn constructed q ref Queue, t ref types.Table, tree ref types.Source, frame ref Frame, calls ref buffer u32 -> u32 = {
  let ty = subst t frame.call frame.call.signature
  if t.items[int ty].variable then {
    let nominal = t.items[int ty]
    let decl = tree.nodes[int nominal.a]
    var parameter = decl.b
    var entry = nominal.b
    while parameter != 0 && entry != 0 {
      if t.items[int t.items[int entry].a].variable then {
        types.detail t 11 (if types.recovering t then "unbound field variable" else "unbound type variable") tree.nodes[int parameter].token decl.token tree.nodes[int frame.node].token
        return 0
      }
      parameter = tree.nodes[int parameter].next
      entry = t.items[int entry].b
    }
    types.reject t 11 "unbound type variable"
    return 0
  }
  var field = frame.fields
  var i = 0
  while field != 0 && t.error.len == 0 {
    let f = tree.nodes[int field]
    if frame.given[i / 64] & u64 1 << u64 (i % 64) == 0 then {
      let ft = field_type t tree f t.items[int ty].b
      if !has_zero t tree ft false then {
        types.detail t 9 "missing field without a zero value" f.token ty ft
        let _ = types.collect t
      }
    }
    i = i + 1
    field = f.next
  }
  if calls.len != 0 && ty != 0 && t.error.len == 0 then {
    if t.items[int ty].plain == 0 then types.normalize t tree (int ty)
    selection q t tree calls frame.node t.items[int ty].plain
  }
  ty
}

-- A stored offset is relative to the original field. Check the
-- owner before exposing a reference, even for a discarded read.
-- Placement orders this refusal with the surrounding expressions.
-- A field has a placement of its own. Both field and index
-- inspect the reached value for pins, stopping at a slice or link.
fn read_link t ref types.Table, ty u32, origin Origin, site parse.Kind -> u32 = {
  let x = outer t ty
  let link = if x.kind == types.Optional then outer t x.a else x
  if link.kind != types.Link then return 0
  if t.recording_body && origin == Component then {
    if site == parse.Field then { let _ = join_use t ty t.uses.len }
    if site == parse.Field || site == parse.Index then {
      let _ = reserve_value t (referent t link.a) t.uses.len
    }
    push t.uses (use_site t.statement ty ReadLink)
  }
  link.a
}

fn read_type t ref types.Table, ty u32, origin Origin, site parse.Kind -> u32 = {
  let target = read_link t ty origin site
  if target == 0 then return ty
  let elem = types.intern t types.Ref target 0
  if (outer t ty).kind == types.Optional then types.intern t types.Optional elem 0 else elem
}

-- A field position or constructor type can vary between instances.
-- Keep the first decision in the syntax slot. Only differing instances
-- need an override, even when many aliases reach a large body.
-- A field contributes five hash bytes. A length contributes one
-- plus its base, which cannot itself be a length. Allow two words
-- per two hash bytes, plus one body before duplicate elimination.
fn selection q ref Queue, t ref types.Table, tree ref types.Source, calls ref buffer u32, node u32, value u32 = {
  if calls.len == 0 then return
  let common = calls[int node]
  if common == 0 then calls[int node] = value else if common != value then {
    if q.used - tree.nodes.len == hash.MAX_BYTES + 2 * lex.MAX then {
      types.fail t "too many instance selections"
      return
    }
    q.used = save calls q.used node
    q.used = save calls q.used value
  }
}

-- Positions are one-based. Zero is an unchecked expression.
const LENGTH u32 = 0xffffffff

-- The binding still stores the option after a guard. Its narrowed
-- uses read the payload, even when that payload is itself an address.
const NARROWED u32 = 0x40000000

-- A second guard can expose a payload behind several tags. Preserve
-- the original type so reads and stores can walk the same layout.
fn narrowing t ref types.Table, declared u32 -> u32 = {
  let item = outer t declared
  if item.kind == types.Optional && (outer t item.a).kind == types.Optional then return NARROWED | declared
  NARROWED
}

-- A mapped view and the handle that owns its storage
-- are initialized together. Neither may be retargeted.
-- Length is read-only but its place still belongs to the sequence.
fn field t ref types.Table, tree ref types.Source, base u32, name str, access ref Access -> u32, u32 = {
  let x = through t base
  if sized x.kind && lex.same name "len" then {
    access = Access { storage = borrow_root t base (copy access) | PARTIAL, loan = access.loan }
    return types.intern t types.Int 0 0, LENGTH
  }
  if x.kind != types.Named then {
    types.fail t "expected a record"
    return 0, 0
  }
  let body = tree.nodes[int tree.nodes[int x.a].a]
  if body.kind == parse.Record then {
    var id = body.a
    var position = u32 1
    while id != 0 {
      let n = tree.nodes[int id]
      if lex.same (types.spelling tree n) name then {
        access.place = true
        access.origin = owner t tree base access.origin
        access.storage = borrow_root t base (copy access) | PARTIAL
        if n.flags & 2 != 0 then access.deprecated = n.token
        if n.b != 0 then access.made = true
        var other = body.a
        while other != 0 && !access.made {
          let f = tree.nodes[int other]
          if f.b != 0 && lex.same name (parse.spelling tree.input (int f.b)) then access.made = true
          other = f.next
        }
        if access.made then {
          access.made_field = n.token
          access.made_type = tree.nodes[int x.a].token
        }
        let declared = field_type t tree n x.b
        let field = read_type t declared access.origin parse.Field
        let payload = payload_kind t declared
        access.link_field = payload == types.Link
        if access.temporary && (payload == types.Ref || payload == types.View) then {
          access.expires = access.borrowed_local
          access.temporary = false
        }
        access.root = part_root t tree field (copy access)
        if access.temporary then {
          if access.owner == 0 then access.owner = base
          if payload == types.Slice then {
            access.root = 0
            access.loan = 0
          }
        }
        let given = access.loan != 0 && t.loans[int access.loan - 1].given && !borrows t base
        if given && contains t tree field Roots then access.loan = 0
        if t.recording_body && borrows t declared then {
          let source = stored_loan t tree field (copy access)
          access.loan = loan t { source = source, far = true }
        }
        access.part = copied_part t tree field
        return field, position
      }
      id = n.next
      position = position + 1
    }
  }
  types.fail t "unknown field"
  0, 0
}

fn result t ref types.Table, signature u32 -> u32 = {
  let results = t.items[int signature].b
  if results == 0 then return types.intern t types.Unit 0 0
  let first = t.items[int results]
  if first.b == 0 then first.a else types.intern t types.Tuple results 0
}

-- A unit supplies both the scale and the nominal type. The runtime
-- leaf path can reach its declaration before the ordinary constant walk.
fn quantity t ref types.Table, tree ref types.Source, n parse.Node -> u32, fold.Number = {
  let index = fold.declaration tree tree.nodes[int n.a]
  if index >= 0 then {
    let node = tree.definitions[index].node
    let decl = tree.nodes[int node]
    if decl.kind == parse.Constant then {
      if t.values[index].state != fold.FOLDED then {
        let _ = fold.count t tree node 0
        if types.recovering t && lex.same t.error[0..t.error.len] "constant contains itself" then {
          t.error = buffer 128 byte
          t.code = 0
          return field_type t tree decl 0, fold.Number { }
        }
      }
      let unit = t.values[index]
      if unit.state == fold.FOLDED then {
        let ty = field_type t tree decl 0
        if !numeric (outer t ty).kind then {
          types.reject t 10 "expected a numeric unit"
          return 0, fold.Number { }
        }
        if span t ty != 0 then types.detail t 10 "a point is not a unit" tree.nodes[int n.a].token 0 ty
        let value = fold.scale t (types.spelling tree n) fold.Number { unit.magnitude, unit.negative } (outer t ty).kind
        if !fold.valid value (outer t ty).kind then types.fail t "integer constant overflow"
        return ty, value
      }
    }
  }
  types.reject t 10 "expected a numeric unit"
  return 0, fold.Number { }
}

-- Retain first uses until the body check succeeds. A later
-- diagnostic must not hide an earlier initializer failure.
-- During initializer traversal, keep each body's own reads.
fn read_data t ref types.Table, tree ref types.Source, n parse.Node, unit bool = {
  if t.error.len != 0 then return
  let index = fold.declaration tree n
  if index < 0 then return
  let d = tree.nodes[int tree.definitions[index].node]
  if d.kind != parse.Constant && (unit || d.kind != parse.Global && d.kind != parse.Persist) then return
  if t.store_limit == u32 index + 1 then fold.store_error t tree (u32 index) else read_index t index
}

-- Signatures between specializations have no shared body span.
fn read_index t ref types.Table, index int = {
  if !t.recording_body then {
    if t.values[index].mark != 2 then push t.reads (u32 index)
    return
  }
  if t.values[index].mark != 0 then return
  t.values[index].mark = 3
  if int t.read_cursor == t.reads.len then push t.reads (u32 index) else if t.reads[int t.read_cursor] != u32 index then {
    types.fail t "inconsistent initializer reads"
    return
  }
  t.read_cursor = t.read_cursor + 1
}

fn unit_type t ref types.Table, tree ref types.Source, n parse.Node -> u32 = {
  read_data t tree tree.nodes[int n.a] true
  let ty, _ = quantity t tree n
  if types.recovering t && t.error.len != 0 then {
    let unit = tree.nodes[int n.a]
    if lex.same t.error[0..t.error.len] "expected a numeric unit" then t.subject = unit.token else if ty != 0 && t.code == 0 then {
      if lex.same t.error[0..t.error.len] "integer constant overflow" then {
        t.error = buffer 128 byte
        types.fail t "quantity overflow"
      }
      t.subject = n.token
      t.expected = unit.token
      t.actual = ty
    }
  }
  if t.error.len != 0 && t.code == 0 then t.code = 10
  ty
}

fn literal t ref types.Table, tree ref types.Source, n parse.Node, expected u32, negative bool -> u32 = {
  var target = expected
  let hint = outer t target
  if hint.kind == types.Optional || hint.kind == types.IntOperand then target = hint.a
  let kind = (outer t target).kind
  if n.kind == parse.Decimal then {
    if hint.kind == types.IntOperand || !numeric kind then return types.intern t types.Float 0 0
    if kind != types.Float && kind != types.F32 then types.detail t 10 "decimal needs a floating point type" n.token 0 target
    return target
  }
  var limit = fold.maximum kind
  if kind == types.Float || kind == types.F32 then limit = 0xffffffffffffffff else if limit == 0 then {
    target = types.intern t types.Int 0 0
    limit = fold.maximum types.Int
  }
  if negative && kind != types.Float && kind != types.F32 then {
    if !fold.signed (outer t target).kind then {
      types.detail t 10 "expected a signed integer" n.token 1 target
      return 0
    }
    limit = limit + 1
  }
  let _, ok = parse.unsigned (types.spelling tree n) limit
  if !ok then types.detail t 10 "integer literal out of range" n.token (if negative then 1 else 0) target
  target
}

fn empty t ref types.Table, tree ref types.Source, node u32 -> u32 = {
  let start = t.items.len
  let ty = types.read_until t tree node 0 0 types.Written
  types.normalize t tree start
  let kind = t.items[int ty].kind
  if kind == types.Array then types.detail t 8 "array needs a count" 0 0 ty
  if kind == types.Fixed && !has_zero t tree ty false then types.detail t 9 "array element has no zero value" 0 0 ty
  ty
}

fn discard t ref types.Table, tree ref types.Source, value u32 = {
  var list = if t.items[int value].kind == types.Tuple then t.items[int value].a else u32 0
  loop {
    let item = if list == 0 then value else t.items[int list].a
    let k = (outer t item).kind
    if k == types.Bool || k == types.Optional || contains t tree item Handles then {
      t.actual = item
      types.reject t 13 "discarded result"
      let _ = types.collect t
      return
    }
    if list == 0 then break
    list = t.items[int list].b
    if list == 0 then break
  }
}

-- The prelude supplies the result of monotime. Check the signature
-- once for the closure, even when no body reads the clock.
fn clock_type t ref types.Table, tree ref types.Source, b ref bind.Bindings, s ref snapshot.Snapshot -> u32 = {
  let owner = (bind.lookup b s tree.input "MonoTime").owner
  if owner == 0 then return types.intern t types.Int 0 0
  let node = tree.definitions[int owner - 1].node
  let decl = tree.nodes[int node]
  if decl.kind == parse.Type && decl.b == 0 && tree.nodes[int decl.a].kind == parse.Constructor then {
    let start = t.items.len
    fold.require t tree node 0
    let ty = types.intern t types.Alias node 0
    types.normalize t tree start
    if span t ty != 0 && (outer t ty).kind == types.Int then return ty
  }
  types.fail t "expected an integer point for MonoTime"
  0
}

-- A type operand ends in a single atom, even when it names a
-- generic application. Distinguish it from a variant or value call
-- in the same argument list. A bare letter keeps its written ordinal.
const TYPE_WORD u32 = 0x80000000

fn type_word q ref Queue, t ref types.Table, tree ref types.Source, ordinals slice u32, calls ref buffer u32, start u32, end u32, value u32 = {
  if calls.len == 0 || t.error.len != 0 then return
  var id = start
  while id != 0 && tree.nodes[int id].next != end { id = tree.nodes[int id].next }
  let item = tree.nodes[int id]
  if item.kind == parse.Name && tree.refs[int item.token] == 0 then {
    let name = types.spelling tree item
    if name.len == 1 && lex.upper name[0] then calls[int id] = ordinals[int name[0] - 65]
    return
  }
  var ty = value
  while t.items[int ty].kind != types.Named && t.items[int ty].kind != types.Alias {
    let x = t.items[int ty]
    if x.kind == types.Cap || x.a == 0 then {
      types.fail t "expected a named type operand"
      return
    }
    ty = x.a
  }
  if t.items[int ty].plain == 0 then types.normalize t tree (int ty)
  if t.error.len == 0 then selection q t tree calls id (TYPE_WORD | t.items[int ty].plain)
}

fn typed_signature q ref Queue, t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, word str, ordinals slice u32, calls ref buffer u32 -> u32 = {
  let head = tree.nodes[int n.a]
  let rest = tree.refs[tree.input.tokens.len + int head.token]
  frame.arg = rest
  let first = tree.nodes[int n.b]
  if n.b == 0 || n.b == rest || first.kind == parse.Call && tree.input.tokens[int tree.nodes[int first.a].token].kind != lex.Upper then {
    types.reject t 8 "expected a type"
    return 0
  }
  let start = t.items.len
  let ty = types.read_until t tree n.b 0 rest types.Written
  if t.error.len != 0 && lex.same word "std.display.info" && first.kind == parse.Name && tree.input.tokens[int first.token].kind == lex.Lower then {
    if types.recovering t then {
      trim t.error
      types.detail t 5 "unknown type operand" first.token 0 0
      if types.collect t && rest == 0 then types.reject t 9 "std.display.info takes a type and a capability"
      return 0
    }
  }
  types.normalize t tree start
  type_word q t tree ordinals calls n.b rest ty
  if t.error.len != 0 then return 0
  if head.kind == parse.Field then {
    if lex.same word "std.atomic.load" then {
      if fold.maximum (outer t ty).kind == 0 then types.detail t 8 "atomic load takes an integer type" 0 0 ty
      if rest == 0 || tree.nodes[int rest].next == 0 then types.reject t 9 "wrong number of arguments to std.atomic.load"
    } else if t.recording_body then push t.uses (use_site t.statement ty Message)
    frame.call.bindings[0] = ty
    return frame.call.signature
  }
  var args = buffer 2 u32
  var results = buffer 2 u32
  if lex.same word "channel" then {
    let carries = t.parents.len != 0 && contains t tree ty Handles
    if carries then push t.projections routes.Field { frame.node, ty, 0 }
    if rest != 0 then {
      let capacity = tree.nodes[int rest]
      if !(capacity.kind == parse.Integer && capacity.a == 0 || capacity.kind == parse.Name && tree.input.tokens[int capacity.token].kind == lex.Upper) then {
        types.detail t 10 (if capacity.kind == parse.Integer && capacity.a != 0 then "unit in channel depth" else "channel capacity needs a literal or constant") capacity.token 0 0
        return 0
      }
      if capacity.kind == parse.Name then read_data t tree capacity true
      let count = fold.count t tree rest 0
      if count > 65535 then types.reject t 10 "channel capacity exceeds 65535"
      if carries && count > 0 then { let _ = routes.join t frame.node 0 }
      frame.arg = tree.nodes[int rest].next
      if frame.arg != 0 then types.reject t 9 "channel has too many arguments"
    }
    if t.recording_body then push t.uses (use_site t.statement ty Message)
    push results (types.intern t types.Send ty 0)
    push results (types.intern t types.Receive ty 0)
  } else if lex.same word "map" then {
    push args (types.intern t types.Cap (types.capability "Memory") 0)
    let element = outer t ty
    if t.recording_body then push t.uses (use_site t.statement ty Mapped)
    if element.kind == types.Slice then push results ty else push results (types.intern t types.Optional (types.intern t types.View ty 0) 0)
  } else {
    push args (types.intern t types.Slice (types.intern t types.Byte 0 0) 0)
    if lex.same word "load" then {
      if !numeric (outer t ty).kind then types.detail t 8 "load takes a number type" 0 0 ty
      if rest == 0 || tree.nodes[int rest].next == 0 then types.reject t 9 "wrong number of arguments"
      push args (types.intern t types.Int 0 0)
      push results ty
    } else {
      let value = types.intern t types.Optional ty 0
      if t.recording_body then push t.uses (use_site t.statement ty Message)
      push results value
    }
  }
  types.intern t types.Function (types.list_of t args[0..args.len]) (types.list_of t results[0..results.len])
}

fn belongs name str, namespace str -> bool = name.len > namespace.len && lex.same name[0..namespace.len] namespace

-- Packet is the declaration in std.mailbox, even if another record
-- has exactly the same fields. Check the name before using its type.
fn mailbox_signature t ref types.Table, tree ref types.Source, word str, signature u32 -> u32 = {
  let letter = types.intern t types.Variable 0 0
  let boolean = types.intern t types.Bool 0 0
  let integer = types.intern t types.Int 0 0
  let octet = types.intern t types.Byte 0 0
  let bytes = types.intern t types.Array octet 0
  var args = buffer 4 u32
  var results = buffer 2 u32
  if lex.same word "post" then {
    push args (types.intern t types.Send letter 0)
    push args letter
    push results boolean
  } else if lex.same word "valid" then {
    push args (types.intern t types.Ref (types.intern t types.Receive letter 0) 0)
    push results boolean
  } else if lex.same word "prefetch" then {
    push args (types.intern t types.Ref (types.intern t types.Receive bytes 0) 0)
    push args integer
    push results boolean
  } else if lex.same word "packets" then {
    let first = t.items[int signature].b
    let second = t.items[int first].b
    let endpoint = t.items[int t.items[int second].a]
    if endpoint.kind != types.Receive then return 0
    let packet = t.items[int endpoint.a]
    if packet.kind != types.Named || packet.b != 0 then return 0
    let d = tree.definitions[types.member tree.definitions tree.nodes[int packet.a].token]
    if !lex.same tree.input.source[d.name..d.end] "std.mailbox.Packet" then return 0
    push args (types.intern t types.Cap (types.capability "Mailbox") 0)
    push results (types.intern t types.Send bytes 0)
    push results (types.intern t types.Receive endpoint.a 0)
  } else {
    let item = if lex.same word "share" then letter else bytes
    push args (types.intern t types.Ref (types.intern t types.Send item 0) 0)
    push args (types.intern t types.Slice octet 0)
    if lex.same word "submit_many" then {
      push args integer
      push args (types.intern t types.View integer 0)
      push results boolean
    } else {
      push results integer
      if lex.same word "offer" then push results (types.intern t types.Optional (types.intern t types.Cap (types.capability "Mailbox") 0) 0) else if lex.same word "share" then {
        push args (types.intern t types.Ref (types.intern t types.Cap (types.capability "Memory") 0) 0)
      } else if !lex.same word "submit" then return 0
    }
  }
  types.intern t types.Function (types.list_of t args[0..args.len]) (types.list_of t results[0..results.len])
}

-- sendraw accepts only a Memory capability or a sending handle
-- as a gift. The opt cap Any signature supplies the hint for None.
fn check_gift t ref types.Table, tree ref types.Source, arg u32, value u32 = {
  let gift = tree.nodes[int arg]
  if gift.kind == parse.Name && lex.same (types.spelling tree gift) "None" then return
  var ty = outer t value
  if ty.kind == types.Optional then ty = outer t ty.a
  if ty.kind == types.Send || ty.kind == types.Cap && ty.a == types.capability "Memory" then return
  types.detail t 8 "expected a Memory or sending handle gift" 0 0 (if (outer t value).kind == types.Optional then (outer t value).a else value)
}

-- All record operations return a status or byte count first.
-- Only hash, grant and map also return a value.
fn record_signature t ref types.Table, word str -> u32 = {
  let integer = types.intern t types.Int 0 0
  let octet = types.intern t types.Byte 0 0
  let bytes = types.intern t types.Slice octet 0
  let dst = types.intern t types.View octet 0
  let space = types.intern t types.Cap (types.capability "Space") 0
  var args = buffer 5 u32
  var results = buffer 2 u32
  push results integer
  if lex.same word "recordmount" then push args space else if lex.same word "recordmap" then {
    push args space
    push args integer
    push results bytes
  } else if lex.same word "recordstage" || lex.same word "recordretry" then push args integer else if lex.same word "recordwrite" then {
    push args integer
    push args bytes
  } else if lex.same word "recordedit" || lex.same word "recordeditread" || lex.same word "recordadopt" then {
    push args integer
    push args integer
    if lex.same word "recordedit" then push args bytes
    if lex.same word "recordeditread" then push args dst
  } else if lex.same word "recordread" then {
    push args bytes
    push args integer
    push args dst
  } else if lex.same word "recordhash" || lex.same word "recordhashstep" then {
    let step = lex.same word "recordhashstep"
    if step then push args integer
    push args bytes
    push args integer
    push args integer
    if step then push args dst else push results (types.intern t types.Fixed octet 32)
  } else {
    push args bytes
    if lex.same word "recordgrant" then push results (types.intern t types.Optional space 0)
  }
  types.intern t types.Function (types.list_of t args[0..args.len]) (types.list_of t results[0..results.len])
}

-- Ordinary builtins use the same argument and result checker
-- as a G function. A generic builtin has exactly one signature letter
-- and never enters the queue of function bodies.
fn system_signature t ref types.Table, clock u32, word str -> u32 = {
  if bind.record_call word then return record_signature t word
  let integer = types.intern t types.Int 0 0
  var args = buffer 4 u32
  var output = u32 0
  if lex.same word "yield" || lex.same word "std.atomic.fence" then return types.intern t types.Function 0 0
  if lex.same word "exit" then push args integer else if lex.same word "monotime" then output = clock else if bind.integer_query word then output = integer else {
    let elem = types.intern t types.Byte 0 0
    let bytes = types.intern t types.Slice elem 0
    let dst = types.intern t types.View elem 0
    let boolean = types.intern t types.Bool 0 0
    if lex.same word "sendraw" then {
      push args (types.intern t types.Cap (types.capability "Channel") 0)
      push args bytes
      push args (types.intern t types.Optional (types.intern t types.Cap (types.capability "Any") 0) 0)
      output = boolean
    } else if lex.same word "write" then push args bytes else if lex.same word "sha256" then {
      push args bytes
      output = types.intern t types.Fixed elem 32
    } else if lex.same word "std.blit" then {
      push args dst
      push args bytes
    } else if lex.same word "randombytes" || lex.same word "erasebytes" then {
      push args dst
      if lex.same word "randombytes" then output = boolean
    } else if lex.same word "memcreate" then {
      push args integer
      output = types.intern t types.Optional (types.intern t types.Cap (types.capability "Memory") 0) 0
    } else if lex.same word "memread" || lex.same word "memwrite" || lex.same word "memsize" || lex.same word "map" then {
      push args (types.intern t types.Cap (types.capability "Memory") 0)
      if lex.same word "memsize" then output = integer else if lex.same word "map" then output = types.intern t types.Optional dst 0 else {
        push args integer
        push args (if lex.same word "memread" then dst else bytes)
        output = boolean
      }
    } else {
      let ty = types.intern t types.Variable 0 0
      if lex.same word "send" then {
        push args (types.intern t types.Send ty 0)
        push args ty
        output = boolean
      } else if lex.same word "recv" then {
        push args (types.intern t types.Receive ty 0)
        output = types.intern t types.Optional ty 0
      } else if lex.same word "encode" then {
        push args ty
        output = types.intern t types.Array elem 0
      } else if lex.same word "store" || lex.same word "std.atomic.store" || lex.same word "std.atomic.add" || lex.same word "std.atomic.swap" || lex.same word "std.atomic.cas" then {
        push args dst
        push args integer
        push args ty
        if lex.same word "std.atomic.cas" then {
          push args ty
          output = boolean
        } else if lex.same word "std.atomic.add" || lex.same word "std.atomic.swap" then output = ty
      } else {
        types.fail t "expected a direct function call"
        return 0
      }
    }
  }
  if output != 0 then output = types.intern t types.List output 0
  types.intern t types.Function (types.list_of t args[0..args.len]) output
}

-- The parser wraps every program target in prog. Only a named
-- entry keeps the wrapper. Other operands already supply the value.
fn program_head tree ref types.Source, target parse.Node -> u32 = {
  let name = tree.nodes[int target.a].b
  let head = types.operand tree name
  let i = fold.declaration tree head
  if head.kind == parse.Name && i >= 0 then {
    let entry = tree.nodes[int tree.definitions[i].node]
    if entry.kind == parse.Function && entry.c != 0 then return target.a
  }
  name
}

-- The token of the name that a chain of fields starts from.
fn base tree ref types.Source, first u32 -> u32 = {
  var id = first
  while tree.nodes[int id].kind == parse.Field { id = tree.nodes[int id].a }
  tree.nodes[int id].token
}

-- A bare function starts with no arguments. A leading string
-- names a cell and is never passed to its entry function.
fn start_call t ref types.Table, tree ref types.Source, n parse.Node -> parse.Node = {
  let target = resolve.invocation tree.nodes n
  let original = tree.nodes[int n.a]
  if original.kind == parse.Call && original.b != target.b then {
    let name = types.spelling tree tree.nodes[int original.b]
    var valid = name.len >= 3 && name.len <= 65
    for c in name[1..name.len - 1] { if !lex.word c && c != 45 then valid = false }
    if !valid then {
      t.subject = tree.nodes[int original.b].token
      types.reject t 10 "invalid cell name"
    }
  }
  if n.flags == 3 then return target
  let head = types.operand tree target.a
  let i = fold.declaration tree head
  if head.kind != parse.Name || i < 0 || tree.nodes[int tree.definitions[i].node].kind != parse.Function || tree.nodes[int tree.definitions[i].node].c == 0 then {
    types.detail t 8 (if n.flags == 1 then "spawn coro starts a function of the program" else "spawn cell starts a function of the program; a prog is started by spawn prog") (base tree target.a) 0 0
  }
  target
}

fn begin_call q ref Queue, t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, context u32, ordinals slice u32, calls ref buffer u32 = {
  let head = tree.nodes[int n.a]
  let token = tree.refs[int head.token]
  let word = types.spelling tree head
  frame.arg = n.b
  if head.kind == parse.Name && token == 0 then {
    frame.serialize = lex.same word "encode" || lex.same word "store"
    frame.send = lex.same word "send"
    frame.raw_send = lex.same word "sendraw"
    frame.mapping = lex.same word "map"
    frame.bytes_last = lex.same word "load" || lex.same word "store"
    if resolve.typed word tree.nodes[int n.b].next then {
      frame.explicit = lex.same word "load" || lex.same word "decode"
      frame.call.signature = typed_signature q t tree frame n word ordinals calls
    } else if parse.primitive word || parse.constructor word || word.len == 1 && lex.upper word[0] then {
      types.detail t 7 "unresolved function" head.token 0 0
      return
    } else {
      frame.call.signature = system_signature t q.clock word
      if t.recording_body && lex.same word "map" then {
        let element = types.intern t types.Byte 0 0
        push t.uses (use_site t.statement element Mapped)
      }
    }
    if t.items[int frame.call.signature].variable then frame.call.arity = 1
  } else {
    if head.kind != parse.Name && head.kind != parse.Field || token == 0 || token >= 0x80000000 then {
      types.detail t 8 "the head of a call is a name" (base tree n.a) 0 0
      return
    }
    let i = types.member tree.definitions (token - 1)
    let d = tree.definitions[i]
    let callee = tree.nodes[int d.node]
    let name = tree.input.source[d.name..d.end]
    if callee.kind != parse.Function then {
      types.detail t 8 "expected a function parameter" head.token 0 0
      return
    }
    frame.call.member = u32 i
    if callee.c != 0 then frame.call.first_use = u32 (t.uses.len + 1)
    frame.call.signature = types.declared t tree callee
    frame.call.arity = t.variables.len
    if callee.c == 0 then {
      frame.device = true
      frame.send = lex.same name "std.mailbox.post"
      frame.atomic = belongs name "std.atomic."
      frame.mapping = lex.same name "std.display.map"
      frame.bytes_last = frame.atomic
      frame.explicit = resolve.typed_device name
      if frame.explicit then { let _ = typed_signature q t tree frame n name ordinals calls }
    }
  }
  frame.expected = if t.items[int context].kind == types.IntOperand then t.items[int context].a else context
  frame.param = t.items[int frame.call.signature].a
  if !frame.explicit && types.count t frame.param != boot.count tree frame.arg then types.detail t 9 "wrong number of arguments" tree.nodes[int n.a].token (types.count t frame.param) (boot.count tree frame.arg)
}

-- Calls without a regular signature check their first operand
-- directly. A conversion supplies its expected scalar type and
-- Some passes the enclosing optional's type down to its value.
fn operand_call t ref types.Table, tree ref types.Source, frame ref Frame, word str, n parse.Node, context u32 -> bool = {
  if lex.same word "push" || lex.same word "trim" then {
    let expected = if lex.same word "push" then 2 else 1
    if boot.count tree n.b != u32 expected then types.detail t 9 "wrong number of arguments" tree.nodes[int n.a].token (u32 expected) (boot.count tree n.b)
  } else if lex.same word "drop" || lex.same word "clone" || lex.same word "lend" then {
    if n.b == 0 || tree.nodes[int n.b].next != 0 then types.detail t 9 "expected one handle argument" tree.nodes[int n.a].token 0 (boot.count tree n.b)
  } else if lex.same word "Some" then {
    if n.b == 0 || tree.nodes[int n.b].next != 0 then types.detail t 9 "conversion takes one argument" tree.nodes[int n.a].token 0 (boot.count tree n.b)
    let want = outer t context
    if want.kind == types.Optional then frame.param = want.a
  } else if numeric (types.scalar word) then {
    if n.b == 0 || tree.nodes[int n.b].next != 0 then types.detail t 9 "conversion takes one argument" tree.nodes[int n.a].token 0 (boot.count tree n.b)
    let kind = types.scalar word
    frame.expected = types.intern t kind 0 0
    frame.param = if fold.maximum kind != 0 then types.intern t types.IntOperand frame.expected 0 else frame.expected
  } else if persistent_call word then {
    if lex.same word "commit" then {
      if t.items[int context].kind != types.Unit then types.reject t 8 "commit is a statement"
      if n.b == 0 then types.reject t 9 "commit takes at least one persistent root"
    } else {
      let arity = if lex.same word "moveobj" || lex.same word "newobj" then u32 2 else u32 1
      if boot.count tree n.b != arity then types.reject t 9 "wrong number of arguments"
    }
    frame.arg = n.b
  } else return false
  true
}

-- Check the receiver before giving the new element its context.
-- A reference grants write access even when the binding is a let.
fn buffer_element t ref types.Table, value u32, access Access, pushing bool -> u32 = {
  let xs = through t value
  if xs.kind != types.Buffer && xs.kind != types.Bound then {
    types.detail t 8 "expected a buffer" (if pushing then 0 else 1) 0 value
    return 0
  }
  t.written = true
  if (outer t value).kind != types.Ref && !access.writable then {
    if access.readonly || access.token != 0 then immutable t access false else types.reject t 14 "buffer is not writable"
  }
  if access.deprecated != 0 then types.detail t 37 "deprecated field" access.deprecated 0 0
  if access.made then types.detail t 14 "field only set at construction" access.made_field 0 access.made_type
  xs.a
}

-- A print expands after all its arguments have been checked. Its
-- implicit calls have no written arguments, including when a user
-- supplies a generic replacement for a prelude printer. The last checks
-- of a program name a printer that the prelude lacks.
fn implicit q ref Queue, t ref types.Table, tree ref types.Source, b ref bind.Bindings, s ref snapshot.Snapshot, edges ref buffer Call, name str = {
  let owner = (bind.lookup b s tree.input name).owner
  if owner == 0 || tree.nodes[int tree.definitions[int owner - 1].node].kind != parse.Function then return
  let decl = tree.nodes[int tree.definitions[int owner - 1].node]
  let sig = types.declared t tree decl
  let _ = call q t edges 0 { member = owner - 1, signature = sig, arity = t.variables.len }
}

-- A wide print operand can still have a precise set of places.
-- Follow projections through each choice to its named bindings.
-- A call or a departed local leaves the conservative hold intact.
-- A parameter keeps its binding beside what it refers to. They are
-- one place, not two.
fn print_places t ref types.Table, tree ref types.Source, first u32, locals slice Local, prior u32 -> u32 = {
  var result = prior
  var work = buffer u32
  var count = save work 0 first
  var choice = false
  while count != 0 {
    count = count - 1
    var n = tree.nodes[int work[count]]
    while n.kind == parse.Index || n.kind == parse.Field || n.kind == parse.Prefix && tree.input.tokens[int n.token].kind == lex.Try {
      n = tree.nodes[int n.a]
    }
    match n.kind {
      parse.Block => {
        var last = n.b
        if last == 0 then return 0
        while tree.nodes[int last].next != 0 { last = tree.nodes[int last].next }
        count = save work count last
      }
      parse.If | parse.IfLet => {
        choice = true
        count = save work count n.b
        if n.c != 0 then count = save work count n.c
      }
      parse.Match | parse.Select => {
        choice = true
        var arm = if n.kind == parse.Select then n.a else n.b
        while arm != 0 {
          let branch = tree.nodes[int arm]
          count = save work count (if n.kind == parse.Select then branch.c else branch.b)
          arm = branch.next
        }
      }
      parse.Return | parse.Panic | parse.Break | parse.Continue => { }
      _ => {
        if !choice then return 0
        while n.kind == parse.Prefix || n.kind == parse.Field || n.kind == parse.Index {
          n = tree.nodes[int n.a]
        }
        if n.kind != parse.Name then return 0
        let slot = local_slot tree locals n
        if slot < 0 then return 0
        let local = locals[slot]
        result = loan t { live = result, local = u16 (slot + 1), source = local.loan, root_name = local.token, through_parameter = true }
      }
    }
  }
  if result == prior then 0 else result
}

-- Print evaluates all arguments before invoking the first
-- printer. Earlier references and variable-size sequences
-- must still be readable after evaluating the last argument.
fn printable t ref types.Table, tree ref types.Source, frame ref Frame, arg parse.Node, locals slice Local, value u32, access Access -> types.Kind = {
  let kind = (outer t value).kind
  let inline = kind == types.Fixed || kind == types.Bound && (arg.kind == parse.Index || arg.kind == parse.Field)
  if t.recording_body && arg.next != 0 && (reference t value || kind == types.Array || kind == types.Buffer || inline && !access.temporary) then {
    let source = stored_loan t tree value access
    if source != 0 then {
      let item = t.loans[int source - 1]
      let alternatives = if !chosen t source || item.callee != 0 then u32 0 else print_places t tree frame.arg locals frame.held
      frame.held = loan t { source = source, live = frame.held, first_closed = u16 (locals.len + 1), alternatives = alternatives, by_address = inline }
    }
  }
  let x = through t value
  if sized x.kind && t.items[int x.a].kind != types.Byte || (resolve.printer x.kind).len == 0 then types.mismatch t "cannot print this type" 0 value
  x.kind
}

-- A blob is a byte slice, but the compiler only has its digest.
-- Only literal text can name a binary or bypass the print functions.
fn byte_constant tree ref types.Source, decl parse.Node -> bool = {
  if decl.kind != parse.Constant then return false
  let value = tree.nodes[int decl.b].kind
  value == parse.String || value == parse.Blob
}

fn string_constant tree ref types.Source, n parse.Node -> bool = {
  if n.kind != parse.Name then return false
  let i = fold.declaration tree n
  if i < 0 then return false
  let decl = tree.nodes[int tree.definitions[i].node]
  decl.kind == parse.Constant && tree.nodes[int decl.b].kind == parse.String
}

fn string_type t ref types.Table, tree ref types.Source, constant parse.Node -> u32 = {
  let start = t.items.len
  let value = types.read t tree constant.a 0
  types.normalize t tree start
  let x = outer t value
  if x.kind != types.Slice || t.items[int x.a].kind != types.Byte then types.mismatch t "expected a string constant" 0 value
  value
}

-- A program reference selects a hash dependency without making
-- an ordinary call. A direct call can use the same instance.
-- Repeat the signature reads in every specialization of the
-- referencing body. Only the target instance is cached.
fn checked_program_target t ref types.Table, tree ref types.Source, d snapshot.Definition -> bool = {
  let n = tree.nodes[int d.node]
  if !types.entry tree n then return false
  let sig = types.declared t tree n
  let first = t.items[int sig].a
  !t.items[int sig].variable && (first == 0 || boot.transferable (outer t t.items[int first].a).kind)
}

fn program q ref Queue, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, member int, checked bool -> u32 = {
  let decl = tree.nodes[int tree.definitions[member].node]
  if decl.kind != parse.Function || decl.c == 0 then {
    types.detail t 8 "prog needs a function" decl.token (if decl.kind == parse.Type then 1 else 2) 0
    return 0
  }
  let sig = types.declared t tree decl
  if t.error.len != 0 then return 0
  if s.definitions[member].mark != 0 then return s.definitions[member].mark
  let signature = t.items[int sig]
  if checked then {
    var param = signature.a
    var generic = signature.variable
    while param != 0 {
      let item = t.items[int param]
      if (outer t item.a).kind == types.Function then generic = true
      param = item.b
    }
    if generic then {
      types.detail t 11 "a program with type variables or block parameters has no code hash" decl.token 0 0
      return 0
    }
    if !types.entry tree decl then {
      types.detail t 8 "a program needs a body, no result and at most one transferable argument" decl.token 0 0
      return 0
    }
    let first = t.items[int signature.a].a
    if first != 0 && !boot.transferable (outer t first).kind then {
      types.reject t 8 "invalid program argument"
      return 0
    }
  } else if signature.variable then {
    types.fail t "generic program"
    return 0
  }
  let id = require q t { member = u32 member, signature = sig }
  s.definitions[member].mark = id
  id
}

fn program_site q ref Queue, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, graph ref buffer Vertex, edges ref buffer Call, calls ref buffer u32, node u32 = {
  let member = fold.declaration tree tree.nodes[int tree.nodes[int node].b]
  let target = s.definitions[member].mark
  if calls.len != 0 then calls[int node] = target
  let dest = q.functions[int target - 1].vertex
  while graph.len < int dest { push graph Vertex { } }
  if graph[int dest - 1].color != 0 then return
  graph[int dest - 1].parent = u16 target
  push edges Call { destination = u16 dest, before = t.read_cursor }
}

-- A foundation digest belongs to the first statement of a program.
-- It contributes to the body hash but never selects a binary pin.
fn binary_input t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, expected u32 -> u32, u32 = {
  var context = expected
  let op = tree.input.tokens[int n.token].kind
  match op {
    lex.Eq | lex.Ne | lex.Lt | lex.Le | lex.Gt | lex.Ge => context = 0
    lex.And | lex.Or => context = types.intern t types.Bool 0 0
    _ => {
      frame.expected = hint t context
      context = beside t op frame.expected
    }
  }
  let reverse = op != lex.And && op != lex.Or && resolve.literal tree.nodes tree.input n.a && !resolve.literal tree.nodes tree.input n.b
  let id = if reverse then n.b else n.a
  frame.arg = if reverse then n.a else n.b
  id, context
}

fn check_operand t ref types.Table, tree ref types.Source, word str, fnc Function, decl parse.Node, site u32, n parse.Node = {
  if lex.same word "binary" then {
    let arg = types.operand tree n.b
    if n.b == 0 || arg.kind != parse.Name || arg.next != 0 then types.reject t 8 "binary needs a named string constant"
  } else foundation_site t tree fnc decl site n.b
}

fn foundation_site t ref types.Table, tree ref types.Source, f Function, decl parse.Node, site u32, args u32 = {
  let sig = t.items[int f.signature]
  let body = tree.nodes[int decl.c]
  let input = t.items[int sig.a]
  if decl.kind != parse.Function || f.arity != 0 || sig.b != 0 || input.b != 0 || !boot.transferable (outer t input.a).kind || body.kind != parse.Block || body.b != site || args == 0 || tree.nodes[int args].next != 0 then {
    types.reject t 8 "bedrock takes one digest as a root function's first statement"
  }
}

fn foundation_digest t ref types.Table, tree ref types.Source, args u32 = {
  var literal = types.operand tree args
  if string_constant tree literal then {
    let d = tree.definitions[fold.declaration tree literal]
    let constant = tree.nodes[int d.node]
    literal = tree.nodes[int constant.b]
  }
  if literal.kind == parse.String then {
    if let _ = reach.pin (types.spelling tree literal) then return
  }
  types.reject t 10 "invalid bedrock digest"
}

-- These operands name declarations. No call or argument evaluation
-- enters the named body. A direct call can still check it separately.
fn operand q ref Queue, pins ref buffer arr 32 byte, s ref snapshot.Snapshot, t ref types.Table, tree ref types.Source, word str, args u32 -> u32 = {
  let arg = types.operand tree args
  let index = fold.declaration tree arg
  if args == 0 || arg.next != 0 || arg.kind != parse.Name then {
    types.fail t "expected one declaration name"
    return 0
  }
  if lex.same word "binary" && !string_constant tree arg then {
    types.reject t 10 "binary needs a named string constant"
    return 0
  }
  if index < 0 then {
    if lex.same word "prog" then types.detail t 8 "prog needs a function" arg.token (if tree.refs[int arg.token] == 0 then 4 else 3) 0 else types.fail t "expected one declaration name"
    return 0
  }
  let node = tree.definitions[index].node
  let decl = tree.nodes[int node]
  if tree.refs[int arg.token] != decl.token + 1 then {
    types.fail t "expected a declaration, not a variant"
    return 0
  }
  if lex.same word "prog" then {
    let target = program q t tree s index true
    if target == 0 then return 0
    let sig = t.items[int q.functions[int target - 1].signature]
    let payload = if sig.a == 0 then types.intern t types.Unit 0 0 else t.items[int sig.a].a
    return types.intern t types.Prog payload 0
  }
  if lex.same word "binary" then {
    if s.definitions[index].mark == 0 then {
      if let pin = reach.pin (types.spelling tree tree.nodes[int decl.b]) then {
        push pins pin
        s.definitions[index].mark = u32 pins.len
      } else types.reject t 10 "invalid binary digest"
    }
  } else if decl.kind != parse.Type && (decl.kind != parse.Function || decl.c == 0) then {
    types.fail t "sourceof needs a function or type"
    return 0
  }
  let elem = types.intern t types.Byte 0 0
  types.intern t types.Fixed elem 32
}

type Binding = enum#byte Let#0 | Var#1 | BlockParam#2

-- A reference can be retargeted within the same local. Its
-- root still matters when joining two references, even when it
-- no longer reaches the whole value. Slots use 1..resolve.LOCALS.
const PARTIAL u16 = 0x8000

-- Zero means storage we cannot identify. None and divergent
-- arms contribute no storage and cannot widen another root.
const ABSENT u16 = 0xffff

const STATIC u16 = 0xfffe

-- Target is the bound vertex for a function, a declared type
-- for a block parameter, or a root slot for a reference.
type Local = rec
  parameter bool,
  node u32,
  effect moves.Effect,
  pending_move u32,
  kept u32,
  offered u32,
  declaration u32,
  loan u32,
  scope u32,
  active u32,
  ty u32,
  token u32,
  target u16,
  binding Binding,
  expires bool,
  origin Origin,
  group u16,
  endpoint byte,
  late bool,
  outer_count u16,
  unused u32

-- A name that a pattern binds belongs to the branch or the pass, which
-- ends before the block that holds the statement.
fn branch_local t ref types.Table, tree ref types.Source, scope slice Local, narrowed int, token u32, ty u32, mutable bool -> Local = {
  var local = declare t tree scope narrowed token ty mutable
  local.scope = t.scope + 1
  local
}

-- The opening brace is the binding site for an implicit parameter.
fn local_name tree ref types.Source, token u32 -> str = {
  if tree.input.tokens[int token].kind == lex.Lbrace then "it" else parse.spelling tree.input (int token)
}

-- Resolution reserves a position for an implicit callback parameter
-- in every argument block. The code hash keeps that position, but
-- an ordinary value block has no such binding in the checked scope.
fn local_slot tree ref types.Source, scope slice Local, name parse.Node -> int = {
  let slot = tree.refs[int name.token]
  if slot <= 0x80000000 then return -1
  var i = int (slot - 0x80000000)
  if i > scope.len then i = scope.len
  let word = types.spelling tree name
  while i != 0 {
    i = i - 1
    if lex.same word (local_name tree scope[i].token) then return i
  }
  -1
}

-- Keep the resolver's numbering for hashing. Ordinary argument
-- blocks omit the implicit callback parameter during emission.
fn record_slot t ref types.Table, tree ref types.Source, name parse.Node, position int = {
  let slot = 0x80000000 + u32 position
  if tree.refs[int name.token] != slot then push t.slots LocalSlot { name.token, slot }
}

-- Slot zero is reserved only during checking. A source-only body
-- can still use all the resolver slots.
-- A narrowing also occupies one scope slot, even for a blank
-- binder that leaves scope before a deferred literal is checked.
fn declare t ref types.Table, tree ref types.Source, scope slice Local, narrowed int, token u32, ty u32, mutable bool -> Local = {
  let blank = tree.input.tokens[int token].kind == lex.Blank
  if !blank then {
    let name = local_name tree token
    for local in scope {
      if lex.same name (local_name tree local.token) then {
        types.detail t 6 "name already bound" token 0 0
        break
      }
    }
  }
  if scope.len + narrowed + 1 >= resolve.LOCALS then types.fail t "too many visible bindings"
  let implicit = blank || tree.input.tokens[int token].kind == lex.Lbrace
  Local { scope = t.scope, ty = ty, token = token, binding = (if mutable then Var else Let), origin = Whole, outer_count = u16 scope.len, unused = (if implicit then u32 0 else t.statement) }
}

-- Scope exit points back to the declaration's outer statement.
fn check_used t ref types.Table, local Local, message str = {
  if local.unused != 0 && t.error.len == 0 then {
    let statement = t.statement
    t.subject = local.token
    t.statement = local.unused
    types.reject t 38 message
    if types.collect t then t.statement = statement
  }
}

-- Reserve each variable-size destination before its initializer.
-- A nested block in that initializer must not reuse the same slot.
fn stack_binding t ref types.Table, ty u32 -> bool = match (outer t ty).kind {
  types.Tuple | types.Named | types.Fixed | types.Array | types.Buffer | types.Optional | types.Packed => true
  _ => false
}

fn pattern_binding t ref types.Table, ty u32, token u32 = {
  let start = t.uses.len
  if open_binding t ty start != start then t.uses[start].token = token
}

fn open_binding t ref types.Table, ty u32, cursor int -> int = {
  if !t.recording_body || !stack_binding t ty then return cursor
  layout_use t ty cursor BindingStack
}

-- In a destructuring binding the variable-size results
-- reserve their stacks before the initializer. Tuple parts
-- follow it. Pop the two groups in reverse allocation order.
fn close_bindings t ref types.Table, locals slice Local, message str, keep int, source u32, mark int -> int = {
  for local in locals { check_used t local message }
  if !t.recording_body then return 0
  var pending = 0
  var end = locals.len
  while end > 0 {
    let group = int locals[end - 1].group
    let first = end - (if group == 0 then 1 else group)
    for pass in 0..(if group == 0 then 1 else 2) {
      for i in first..end {
        let j = first + end - i - 1
        let local = locals[j]
        if group != 0 && local.late != (pass == 0) then continue
        if !stack_binding t local.ty then continue
        if source == 0 && keep != j then {
          push t.uses (use_site t.statement local.ty ReleaseStack)
        } else {
          let site = if source == 0 then u32 0 else loan t { source = source, first_closed = u16 (mark + 1), receiver = u16 (mark + j + 1) }
          push t.uses (use_site site local.ty HoldStack)
          pending = pending + 1
        }
      }
    }
    end = first
  }
  pending
}

fn tuple_borrows t ref types.Table, value u32 -> bool = {
  if (outer t value).kind != types.Tuple then return false
  var list = (outer t value).a
  while list != 0 {
    if borrows t t.items[int list].a then return true
    list = t.items[int list].b
  }
  false
}

fn bind_results t ref types.Table, tree ref types.Source, locals view Local, start int, narrowed int, stack slice Frame, n parse.Node, value u32, access Access, before_scope u32, first int -> int = {
  var count = start
  if t.items[int value].kind == types.Unit || t.items[int value].kind == types.Never then {
    types.detail t 8 "binding has no value" tree.nodes[int n.a].token 0 0
    return count
  }
  if t.items[int value].kind == types.Range then {
    types.reject t 8 "a range is not a value"
    return count
  }
  var linked = if access.linked != 0 then n.a else u32 0
  while linked != 0 {
    let site = loan t { source = access.linked, stored = true, link_store = true, token = linked, statement = t.statement }
    push t.uses (use_site site value LoanCheck)
    linked = tree.nodes[int linked].next
  }
  let init = types.operand tree n.b
  let mutable = tree.input.tokens[int n.token].kind == lex.Var
  var name = n.a
  var list = if t.items[int value].kind == types.Tuple then t.items[int value].a else u32 0
  let together = list != 0 && access.loan != 0 && contains t tree value TupleRoots
  let arity = if list == 0 then u32 1 else types.count t list
  if boot.count tree name != arity then {
    types.detail t 9 "wrong number of bindings" 0 arity (boot.count tree name)
    return count
  }
  let scoped = stack.len != 0 && tree.nodes[int stack[stack.len - 1].node].kind == parse.Block
  let port = split_port tree tree.nodes[int n.b]
  let split = port != 0 && tree.nodes[int port].kind == parse.Name && tree.refs[int tree.nodes[int port].token] == 0x80000001
  var cursor = first
  while name != 0 {
    let item = if list == 0 then value else t.items[int list].a
    var payload = outer t item
    while payload.kind == types.Optional { payload = outer t payload.a }
    if payload.kind == types.Tuple then {
      let _ = open_binding t item t.uses.len
    } else {
      let prior = cursor
      cursor = open_binding t item cursor
      if cursor != prior then t.uses[prior].token = tree.nodes[int name].token
    }
    let _ = join_use t item t.uses.len
    locals[count] = declare t tree locals[0..count] narrowed tree.nodes[int name].token item mutable
    locals[count].declaration = name
    if split then locals[count].endpoint = byte (count - start + 1)
    locals[count].late = payload.kind == types.Tuple
    if scoped then {
      let parent = if stack.len >= 2 && stack[stack.len - 2].callbacks then 2 else 1
      locals[count].outer_count = u16 stack[stack.len - parent].mark
    }
    if list == 0 then locals[count].origin = bound_origin access else {
      let index = count - start
      let pinned_result = index < 32 && access.pins & u32 1 << u32 index != 0
      if pinned_result || access.part && contains t tree item AnyLinks then locals[count].origin = Component else if access.place || access.unwrapped_place then locals[count].origin = BoundValue
    }
    if t.recording_body && list != 0 && access.local_array && (init.kind == parse.If || init.kind == parse.Match) && tuple_borrows t value then {
      push t.uses Use { t.statement, u16 item, EscapingResult, false, 0, locals[count].token, 0 }
    }
    if borrows t item then {
      let source = stored_loan t tree item access
      locals[count].loan = if reference t item && (mutable || list != 0) then undivided t source mutable else source
    }
    if reference t item then {
      let slot = int (access.root & PARTIAL - 1)
      let closed = slot > start && slot <= resolve.LOCALS
      if t.recording_body && (closed || access.temporary && access.expires) then {
        push t.uses Use { t.statement, u16 item, EscapingResult, false, 0, locals[count].token, 0 }
      }
      locals[count].target = if mutable || list != 0 then access.root | PARTIAL else access.root
      locals[count].expires = access.expires
      let closed_site = close_loan t item access.loan start false before_scope
      if closed_site != 0 && closed_site != access.loan then t.loans[int closed_site - 1].token = locals[count].token
    } else if together || contains t tree item Roots then stored_in t item access.loan locals[count].token 0 0 before_scope
    if t.error.len != 0 then return count
    count = count + 1
    name = tree.nodes[int name].next
    list = t.items[int list].b
  }
  if count > start + 1 then locals[count - 1].group = u16 (count - start)
  count
}

type Property = enum#byte Handles#0 | Objects#1 | VariableSize#2 | DirectLinks#3 | AnyLinks#4 | Mapping#5 | HeldLinks#6 | Roots#7 | StackResult#8 | InlineSlice#9 | Resizable#10 | TupleRoots#11 | Reached#12 | Grants#13 | Tasks#14

-- A view declared in a sibling handle borrows no outside
-- storage. It still contributes to layout and other properties.
fn contained_fields t ref types.Table, tree ref types.Source, work ref buffer u32, head u32, bindings u32, part Property = {
  if part != Roots && part != TupleRoots then {
    types.fields t tree work lex.MAX head bindings
    return
  }
  var id = head
  while id != 0 && t.error.len == 0 {
    let f = tree.nodes[int id]
    if f.b == 0 then types.append_field t work lex.MAX (types.read t tree f.a bindings)
    id = f.next
  }
}

fn grant kind types.Kind -> bool = kind == types.Cap || kind == types.Cell || kind == types.Program

-- Follow owned fields and elements, stopping at views and links.
-- Discarding a temporary checks for handles. Copying checks for
-- object fields, which must move even when their container is copied.
-- Breadth first visits each type on its shortest path. A handle
-- at depth 64 counts. Cached layouts may admit longer paths,
-- so pin and address checks visit every reachable type once.
-- A tuple has a fixed header even for sized parts. It still
-- carries mappings, which keep a choice of its owner by address.
-- Roots stops at a tuple, and TupleRoots looks into it.
-- A pinned tuple can carry its pin through a reference
-- even when none of the results stores a link inline.
-- Generic records and enums have no declared layout until
-- specialized. A fixed array or option can still declare a
-- link even when the type it reaches is a variable.
-- Reached finds a handle behind references, views and links too,
-- and takes a type deeper than 64 to have one. Grants finds the
-- handles whose rights only Bedrock can check. A channel end counts
-- as holding what its messages do for Tasks alone.
fn contains t ref types.Table, tree ref types.Source, root u32, part Property -> bool = {
  let links = part == DirectLinks || part == AnyLinks || part == HeldLinks
  match (outer t root).kind {
    types.Task => return part == Handles || part == Reached || part == Tasks
    types.Send | types.Receive => {
      if part != Tasks then return part == Handles || part == Reached
    }
    types.Cap | types.Program | types.Opened | types.Cell => {
      if part != Mapping then return part == Handles || part == Reached || part == Grants && grant (outer t root).kind
    }
    types.Object => return part == Objects
    types.Ref | types.View => if part != Reached then return part == Roots || part == StackResult || part == TupleRoots
    types.Slice => if part != Reached then return part == StackResult
    types.Link => if part != Reached then return links
    types.Fixed | types.Array | types.Bound | types.Buffer | types.Optional | types.Packed | types.Named | types.Tuple => { }
    _ => return false
  }
  var header = outer t root
  while header.kind == types.Optional { header = outer t header.a }
  let indirect = part == HeldLinks && header.kind == types.Tuple
  let sized_part = part == VariableSize || part == Resizable
  var work = buffer u32
  var seen = arr 1024 u64
  push work root
  var i = 0
  var end = work.len
  var depth = 0
  while i < work.len && t.error.len == 0 {
    if i == end then {
      depth = depth + 1
      end = work.len
    }
    let id = int work[i]
    i = i + 1
    let mask = u64 1 << u64 (id % 64)
    if seen[id / 64] & mask != 0 then continue
    seen[id / 64] = seen[id / 64] | mask
    let x = outer t (u32 id)
    match x.kind {
      types.Task => { if part == Handles || part == Reached || part == Tasks then return true }
      types.Send | types.Receive => {
        if part == Handles || part == Reached then return true
        if part == Tasks then types.append_field t work lex.MAX x.a
      }
      types.Cap | types.Program | types.Opened | types.Cell => {
        if part == Handles || part == Reached || part == Grants && grant x.kind then return true
        if part == Mapping then {
          if x.kind == types.Opened then return true
          if x.kind == types.Cap && (x.a == types.capability "Memory" || x.a == types.capability "Display" || x.a == types.capability "Any") then return true
        }
      }
      types.Object => { if part == Objects then return true }
      types.Link => { if links then return true }
      types.Ref | types.View => {
        if indirect || part == Roots || part == StackResult || part == TupleRoots then return true
      }
      types.Array | types.Buffer | types.Packed => {
        if sized_part || part == StackResult then return true
      }
      types.Slice => {
        if part == TupleRoots then types.append_field t work lex.MAX x.a
        if part == StackResult || part == InlineSlice || part == VariableSize && depth != 0 then return true
      }
      _ => { }
    }
    if depth == 64 && part == Reached then return true
    if depth == 64 && (part == Objects || part == Handles) then continue
    if part == InlineSlice && (x.kind == types.Array || x.kind == types.Buffer || x.kind == types.Packed || x.kind == types.Tuple) then continue
    if part == DirectLinks && (x.kind == types.Array || x.kind == types.Buffer || x.kind == types.Named && x.variable) then continue
    match x.kind {
      types.Fixed | types.Array | types.Bound | types.Buffer | types.Optional | types.Packed => types.append_field t work lex.MAX x.a
      types.Ref | types.View | types.Slice | types.Link => if part == Reached then types.append_field t work lex.MAX x.a
      types.Tuple => if !sized_part && part != Roots then types.signature t work lex.MAX x.a
      types.Named => {
        let before = t.items.len
        let body = tree.nodes[int tree.nodes[int x.a].a]
        if body.kind == parse.Record then contained_fields t tree work body.a x.b part else {
          var v = body.a
          while v != 0 && t.error.len == 0 {
            contained_fields t tree work tree.nodes[int v].a x.b part
            v = tree.nodes[int v].next
          }
        }
        types.normalize t tree before
      }
      _ => { }
    }
  }
  false
}

-- Projecting an address preserves any existing pin. A tuple
-- of references can carry a pin too, but copying it creates
-- one only when the tuple itself owns links.
fn copied_part t ref types.Table, tree ref types.Source, ty u32 -> bool = {
  let kind = payload_kind t ty
  if kind == types.Tuple then return contains t tree ty AnyLinks
  kind != types.Ref && kind != types.View && kind != types.Slice
}

-- A reference may itself reach a stored optional reference.
-- Follow each such wrapper to the value that carries the pin.
fn referent t ref types.Table, ty u32 -> u32 = {
  var id = ty
  loop {
    let x = outer t id
    if x.kind != types.Optional && x.kind != types.Ref && x.kind != types.View then return id
    id = x.a
  }
}

fn pinned t ref types.Table, tree ref types.Source, ty u32, origin Origin -> bool = {
  if origin == Whole then return false
  if origin == BoundValue then return contains t tree ty DirectLinks
  contains t tree (referent t ty) HeldLinks
}

-- Storing a value can move links outside their original storage.
-- A view borrows its backing part without copying the elements.
fn copy_use t ref types.Table, value u32, destination u32, access Access, node u32, context u32 = {
  if !t.recording_body then return
  let origin = if destination != 0 && reference t destination then access.origin else copied access
  if origin == Whole then {
    link_use t value access node context
    return
  }
  let kind = if origin == Component then PartCopy else BoundCopy
  let target = if kind == PartCopy && payload_kind t value != types.Tuple then referent t value else value
  push t.uses Use { t.statement, u16 target, kind, false, node, context, 0 }
}

-- A new value that holds a link lies in no root yet. Say where it
-- would go, a place in the source or one of the contexts of a copy.
fn link_use t ref types.Table, value u32, access Access, node u32, context u32 = {
  if access.linked == 0 then return
  let site = loan t { source = access.linked, stored = true, link_store = true, token = node, caller_name = context, statement = t.statement }
  push t.uses (use_site site value LoanCheck)
}

-- The links of one value reach one root. Keep the last, as each
-- branch or field after the first is compared with those before it.
fn join_link t ref types.Table, value u32, prior u32, source u32 -> u32 = {
  if source == 0 then return prior
  let site = loan t { source = source, retarget = prior, link_join = true, stored = true, statement = t.statement }
  if t.recording_body then push t.uses (use_site site value LoanCheck)
  site
}

-- A stored borrow cannot track later changes to a shrinkable
-- global. Callback results have the same restriction because
-- their caller only tracks roots supplied by the callback inputs.
-- A slice copied into storage owns its elements.
fn stored_use t ref types.Table, tree ref types.Source, value u32, target u32, access Access, token u32, owner u32, node u32, context u32 = {
  copy_use t value target access node context
  if !t.recording_body || access.loan == 0 || context == 5 && access.linked != 0 then return
  if !borrows t target && (outer t target).kind != types.Tuple && !contains t tree target Roots then return
  let site = loan t { source = access.loan, statement = t.statement, stored = true, token = token, caller_name = owner }
  push t.uses (use_site site value LoanCheck)
}

-- A reference field points into storage. Reading the field
-- does not copy the value reached by that reference.
fn owner t ref types.Table, tree ref types.Source, base u32, origin Origin -> Origin = {
  if t.recording_body && pinned t tree base origin then Component else Whole
}

-- Some preserves the payload's storage. A block or choice copies
-- a fixed-size part to a temporary, except for results kept by address.
fn temporary_value access Access -> Access = {
  Access { link_field = access.link_field, capture = access.capture, local_array = access.local_array, linked = access.linked, token = access.token, loan = access.loan, scope = access.scope, owner = access.owner, origin = access.origin, part = access.part, root = access.root, storage = access.storage, pins = access.pins, parts = access.parts, expires = access.expires, temporary = access.temporary, borrowed_local = access.borrowed_local }
}

-- An option of a value that owns slices is built anew, so a slice read
-- out of it is the temporary's.
fn wraps_copy t ref types.Table, tree ref types.Source, value u32 -> bool = !reference t value && contains t tree value InlineSlice

-- A choice or a block that gives a fixed array gives a copy, unless its
-- elements contain mappings. A mapped handle keeps its original place.
fn copied_array t ref types.Table, tree ref types.Source, value u32 -> bool = {
  let kind = (outer t value).kind
  (kind == types.Fixed || kind == types.Bound) && !contains t tree value Mapping
}

-- A scalar copied out of a block or choice no longer aliases the place.
fn yielded t ref types.Table, tree ref types.Source, value u32, access Access -> Access = {
  var result = temporary_value access
  var payload = outer t value
  while payload.kind == types.Optional { payload = outer t payload.a }
  let fixed = !contains t tree value VariableSize && !contains t tree value Mapping
  if fixed && (payload.kind == types.Fixed || payload.kind == types.Bound || payload.kind == types.Named) then {
    if !access.temporary && access.expires && contains t tree value Roots then result.borrowed_local = true
    result.expires = true
    result.temporary = true
  }
  if fixed then result.storage = 0
  if copied_array t tree value && !contains t tree value Roots then result.loan = 0
  if numeric payload.kind || payload.kind == types.Bool then result.loan = 0
  if !access.part || !t.recording_body then return result
  if reference t value then result.part = false else if fixed && (outer t value).kind != types.Tuple then {
    result.origin = Component
    result.part = false
  }
  result
}

-- A stored tuple has a single owner. Unwrapping it across a
-- branch can lose its place but must keep the owner's pin on
-- every link-bearing part. Fresh tuples keep individual pins.
fn stored_pins t ref types.Table, tree ref types.Source, ty u32, origin Origin -> u32 = {
  if origin == Whole then return 0
  var target = outer t ty
  while target.kind == types.Optional { target = outer t target.a }
  if target.kind != types.Tuple then return 0
  if pinned t tree ty origin then 0xffffffff else 0
}

fn persistent_call word str -> bool = lex.same word "commit" || lex.same word "openobj" || lex.same word "newobj" || lex.same word "moveobj" || lex.same word "objref"

-- Only fields, single indices and a redundant ref on an existing
-- reference preserve the persistent root through a place expression.
fn object_field t ref types.Table, arg parse.Node, value u32, access Access, expected u32 -> u32 = {
  let ty = outer t value
  if arg.kind != parse.Field || ty.kind != types.Object || !access.persistent then {
    types.reject t 19 "expected a persistent object field"
    return 0
  }
  if expected != 0 && ty.a != expected then types.reject t 8 "incompatible object fields"
  if access.deprecated != 0 then types.detail t 37 "deprecated field" access.deprecated 0 0
  if access.made then types.detail t 14 "field only set at construction" access.made_field 0 access.made_type
  ty.a
}

-- The definition whose field or element an operand is, or -1.
fn place_root tree ref types.Source, node u32 -> int = {
  var n = types.operand tree node
  while n.kind == parse.Field || n.kind == parse.Index { n = types.operand tree n.a }
  fold.declaration tree n
}

-- Advance through the roots or slots in source order. Only the
-- initializer of a new object takes its type from the previous slot.
fn persistent_argument t ref types.Table, tree ref types.Source, word str, frame ref Frame, value u32, access Access -> u32, u32 = {
  let arg = types.operand tree frame.arg
  frame.arg = arg.next
  if lex.same word "commit" then {
    let index = fold.declaration tree arg
    if arg.kind != parse.Name || index < 0 || tree.nodes[int tree.definitions[index].node].kind != parse.Persist then {
      types.reject t 19 "commit takes persistent roots by name"
    }
  } else if lex.same word "objref" then {
    let handle = outer t value
    if handle.kind != types.Opened then types.reject t 8 "expected an opened object"
    let result = types.intern t types.Ref handle.a 0
    frame.access = Access { root = access.storage, expires = true, token = access.token, loan = stored_loan t tree value access, writable = true }
    let _ = join_use t result t.uses.len
    return result, 0
  } else if frame.param != 0 && lex.same word "newobj" then {
    lend t frame.param value access
    if !fits t frame.param value true then types.reject t 8 "incompatible object initializer"
    copy_use t value 0 access 0 4
    let _ = join_use t value t.uses.len
  } else {
    let elem = object_field t arg value access frame.param
    if lex.same word "openobj" then {
      let handle = types.intern t types.Opened elem 0
      return types.intern t types.Optional handle 0, 0
    }
    frame.param = elem
    if lex.same word "newobj" then return 0, elem
  }
  return types.intern t types.Unit 0 0, 0
}

-- A field or single index reads only the selected value. A range
-- reads its base. Check an owned result when it leaves that place.
-- Commit names each whole place without copying its value.
fn place_operand tree ref types.Source, stack slice Frame, node u32 -> bool = {
  if stack.len == 0 then return false
  let frame = stack[stack.len - 1]
  let parent = tree.nodes[int frame.node]
  if parent.kind == parse.Call && frame.arg == node then {
    let head = tree.nodes[int parent.a]
    if head.kind != parse.Name || tree.refs[int head.token] != 0 then return false
    let word = types.spelling tree head
    return lex.same word "commit" || lex.same word "openobj" || lex.same word "moveobj" || lex.same word "newobj" && node == parent.b
  }
  parent.a == node && (parent.kind == parse.Field || parent.kind == parse.Index && tree.nodes[int parent.b].kind != parse.Range)
}

-- A plain assignment does not read its local. Check other places
-- as expressions before giving the right side its context.
fn assignment_target t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, locals slice Local, facts slice Narrowing, inferred opt view u32, calls ref buffer u32, arity int -> u32, u32 = {
  let target = types.operand tree n.a
  if target.kind != parse.Name then return n.a, 0
  let index = fold.declaration tree target
  if index >= 0 then {
    let kind = tree.nodes[int tree.definitions[index].node].kind
    if kind != parse.Global && kind != parse.Persist then types.reject t 19 "not a place"
    return n.a, 0
  }
  let slot = local_slot tree locals target
  if slot < 0 then {
    types.detail t 7 "expected a local" target.token 0 0
    return 0, 0
  }
  frame.mark = slot + 1
  frame.access.token = n.a
  frame.access.loan = locals[slot].loan
  frame.param = refined tree facts n.a locals[slot].ty
  if let result_types = inferred then {
    if frame.param != locals[slot].ty then calls[int n.a] = narrowing t locals[slot].ty
    record_slot t tree target frame.mark
    record_operand t result_types arity n.a frame.param
  }
  var expected = frame.param
  if (outer t frame.param).kind == types.Function then types.reject t 15 "a function is not a value"
  if reference t frame.param then {
    let ty = outer t frame.param
    expected = if ty.kind == types.Ref && resolve.literal tree.nodes tree.input n.b then ty.a else 0
  } else if locals[slot].binding != Var then types.detail t 14 "immutable binding" locals[slot].token 0 (if locals[slot].parameter then 1 else 0)
  return n.b, expected
}

-- A variable element needs its slot before construction.
-- Fixed elements are evaluated before the buffer. Both the
-- element and the returned reference join the buffer's storage.
fn push_result t ref types.Table, tree ref types.Source, frame ref Frame, value u32 -> u32 = {
  if frame.use_start < frame.use_split && int frame.use_split < t.uses.len then {
    if !contains t tree frame.param VariableSize then value_first t frame.use_start frame.use_split
  }
  let _ = join_use t value t.uses.len
  let result = if (outer t frame.param).kind == types.Slice then frame.param else types.intern t types.Ref frame.param 0
  let _ = join_use t result t.uses.len
  result
}

-- An indexed holder is built in place. A handle-bearing global
-- instead needs the new value aside before dropping the old one.
fn order_assignment t ref types.Table, tree ref types.Source, frame ref Frame, target u32 = {
  if frame.use_start >= frame.use_split || int frame.use_split == t.uses.len then return
  var node = tree.nodes[int target]
  var indexed = false
  while node.kind == parse.Field || node.kind == parse.Index {
    if node.kind == parse.Index then indexed = true
    node = tree.nodes[int node.a]
  }
  if indexed && contains t tree frame.param VariableSize then {
    let owner = fold.declaration tree node
    if owner < 0 || tree.nodes[int tree.definitions[owner].node].kind != parse.Global || !contains t tree frame.param Handles then return
  }
  value_first t frame.use_start frame.use_split
}

-- A binding declared before what it now refers to holds a loan
-- that its place in the scope does not show.
fn keep_loan t ref types.Table, tree ref types.Source, locals view Local, owner int, ty u32, source u32 = {
  if source == 0 || owner == 0 || owner > locals.len || reference t locals[owner - 1].ty then return
  if !reference t ty && !contains t tree ty Roots then return
  locals[owner - 1].kept = join_loan t locals[owner - 1].kept source
  for i in owner - 1..locals.len { locals[i].active = 0 }
}

-- A place loses what it holds, to a new value or to what takes it.
-- Replacing a fixed handle invalidates earlier operands, but leaves
-- references into the containing record valid.
-- What was read out of a value is refused as that, and by nothing else.
-- What was mapped from the value stays valid where it is kept. The
-- function's caller loses it all the same.
fn replaces t ref types.Table, tree ref types.Source, locals view Local, slot int, target u32, value u32, destination Access, held u32, taking bool, kept bool = {
  let whole = (through t target).kind
  let binding_index = if slot != 0 then slot else int (destination.storage & PARTIAL - 1)
  let parameter = binding_index > 0 && binding_index <= locals.len && locals[binding_index - 1].parameter
  let resized = !kept && (whole == types.Buffer || whole == types.Array || contains t tree (referent t target) Mapping || contains t tree (referent t target) Resizable)
  var read_out = false
  if !reference t value && destination.loan != 0 && (contains t tree value Mapping || whole == types.Buffer || taking) then {
    read_out = t.loans[int destination.loan - 1].far || slot != 0 && reference t target && !reference t locals[slot - 1].ty && !locals[slot - 1].parameter
  }
  if (resized || (stack_sequence whole || contains t tree (referent t target) Handles) && !taking) && !reference t value && destination.loan != 0 then {
    let through = if slot != 0 then u16 slot else reference_base t tree locals tree.nodes[int destination.token]
    if resized && !read_out && through != 0 then {
      let site = loan t { source = destination.loan, checked_place = destination.token, statement = t.statement }
      push t.uses (use_site site value LoanCheck)
    }
    global_shrink t tree locals destination.loan 0 0 held 0 through false
    if !resized && t.recording_body then t.loans[t.loans.len - 1].live = 0
  }
  let replaces_handle = parameter && contains t tree value Handles
  if !read_out && !reference t value && (resized || replaces_handle) then {
    let before = t.uses.len
    let dst = tree.nodes[int destination.token]
    let base = if dst.kind == parse.Field || dst.kind == parse.Index then binding_of tree locals dst else u16 0
    let receiver_slot = if base == ABSENT then 0 else int base
    var target_slot = if slot != 0 then slot else if receiver_slot != 0 then receiver_slot else int (destination.storage & PARTIAL - 1)
    if target_slot == 0 && destination.loan != 0 then target_slot = int (destination.root & PARTIAL - 1)
    if (target_slot == 0 || target_slot > locals.len) && destination.loan != 0 then {
      target_slot = 0
      var source = destination.loan
      while source != 0 && target_slot == 0 {
        let item = t.loans[int source - 1]
        target_slot = int item.local
        source = item.source
      }
    }
    let part = if slot == 0 && (receiver_slot != 0 || taking) && destination.loan != 0 then t.loans[int destination.loan - 1].field else byte 0
    shrink t tree locals target_slot 0 0 (if resized then held else 0) 0 part
    if t.uses.len > before then {
      if slot == 0 && receiver_slot != 0 then t.uses[before].ordinal = destination.token
      if !resized then t.loans[int t.uses[before].statement - 1].live = 0
    }
  }
  if read_out then {
    let far = t.loans[int destination.loan - 1].far
    let site = loan t { source = destination.loan, statement = t.statement, checked_place = destination.token, root_name = (if far then 0 else locals[slot - 1].token) }
    push t.uses (use_site site value LoanCheck)
  }
}

-- Retargeting a local cursor keeps any pin it has acquired.
-- The read type is a reference. The field stores a relative offset.
fn assign t ref types.Table, tree ref types.Source, locals view Local, slot int, target u32, value u32, access Access, destination Access, held u32, rhs_node u32, before_scope u32 = {
  if !reference t value && contains t tree value Handles then {
    holds.event t destination.token destination.loan (if slot != 0 then u16 slot else destination.storage & PARTIAL - 1) held true
  }
  replaces t tree locals slot target value destination held false false
  if access.linked != 0 then {
    let owner = if slot != 0 then slot else int (destination.storage & PARTIAL - 1)
    let own = destination.loan == 0 && owner != 0 && owner <= locals.len && !reference t locals[owner - 1].ty
    let place = if own then loan t { root_name = locals[owner - 1].token, local = u16 owner } else destination.loan
    let site = loan t { source = access.linked, stored = true, link_store = true, token = destination.token, retarget = place, holds_root = contains t tree value Handles, statement = t.statement }
    push t.uses (use_site site value LoanCheck)
  }
  var stored = access
  stored.linked = 0
  var place = target
  var expected = place
  if slot != 0 && reference t place then {
    expected = 0
    let local = ref locals[slot - 1]
    if reference t value then {
      if local.binding != Var then { types.detail t 14 "immutable binding" local.token 0 2 }
    } else {
      let ty = outer t place
      if ty.kind != types.Ref then {
        types.mismatch t "incompatible assignment" place value
        return
      }
      local.unused = 0
      place = ty.a
    }
  }
  lend t expected value access
  if !fits t place value true then types.mismatch t "incompatible assignment" place value
  if slot != 0 && reference t target && reference t value then {
    if access.origin == Component then locals[slot - 1].origin = Component
    let prior = locals[slot - 1]
    let rhs = stored_loan t tree value access
    if prior.loan != 0 && rhs != 0 then {
      let site = loan t { source = rhs, retarget = prior.loan, statement = t.statement, token = prior.token }
      push t.uses (use_site site value LoanCheck)
      return
    }
    locals[slot - 1].loan = join_loan t prior.loan (undivided t rhs true)
    for i in slot - 1..locals.len { locals[i].active = 0 }
    let changed = prior.target != PARTIAL && access.root != 0 && access.root != PARTIAL && prior.target != access.root | PARTIAL
    if t.recording_body && (changed || access.expires != prior.expires) && access.root != ABSENT then push t.uses Use { t.statement, u16 value, EscapingResult, false, access.token, 0, 0 }
  } else if destination.link_field then {
    copy_use t value place stored rhs_node 0
    if !t.recording_body || access.root == ABSENT || !reference t value then return
    let rhs = stored_loan t tree value access
    if destination.loan != 0 && rhs != 0 then {
      let site = loan t { source = rhs, retarget = destination.loan, link_store = true, token = rhs_node, caller_name = destination.token, statement = t.statement }
      push t.uses (use_site site value LoanCheck)
    }
  } else if (outer t place).kind != types.Slice then {
    let owner = int (destination.storage & PARTIAL - 1)
    if !destination.link_field then keep_loan t tree locals (if slot != 0 then slot else owner) place access.loan
    if t.recording_body && destination.token != 0 && !destination.link_field && (reference t place || contains t tree place Roots) then {
      let holder = if slot != 0 then slot else owner
      let source = held_loan t tree value place access
      let named = slot != 0 && !reference t locals[slot - 1].ty
      if destination.loan != 0 && source != 0 && !named then {
        stored_in t place source 0 destination.token 0 before_scope
        let dst = t.loans[int destination.loan - 1]
        let site = loan t { source = source, retarget = (if dst.far then dst.source else destination.loan), operation = destination.token, statement = t.statement, root_name = access.token }
        push t.uses (use_site site value LoanCheck)
      } else {
        let known = holder != 0 && holder <= locals.len && !reference t locals[holder - 1].ty
        stored_in t place source 0 destination.token (3 * (if known then locals[holder - 1].scope + 1 else 1)) before_scope
      }
    }
    stored_use t tree value place stored 0 destination.token rhs_node 0
  }
}

-- Check the type and binding here. Movement, the lifetime of a
-- loan and cleanup after an early drop belong to placement.
fn awaited t ref types.Table, tree ref types.Source, arg u32, single bool, value u32 -> u32 = {
  let x = outer t value
  if x.kind == types.Cell then return types.intern t types.Optional (types.intern t types.Int 0 0) 0
  if x.kind == types.Task then {
    if t.items[int x.a].kind == types.Unit then return types.intern t types.Bool 0 0
    return types.intern t types.Optional x.a 0
  }
  if x.kind == types.Cap && (x.a == types.capability "Memory" || x.a == types.capability "Display") then {
    if !single || (types.operand tree arg).kind != parse.Name then types.reject t 19 "await a lent binding on its own"
    return types.intern t types.Unit 0 0
  }
  types.reject t 8 "await takes a task, cell, lent Memory or lent Display"
  0
}

-- Negative depth marks a callback. Its caller may enter it repeatedly,
-- but break and continue cannot cross its boundary.
fn loop_depth tree ref types.Source, stack slice Frame -> int = {
  var i = stack.len
  while i != 0 {
    let kind = tree.nodes[int stack[i - 1].node].kind
    if stack[i - 1].callbacks then return -i
    if kind == parse.Loop || kind == parse.While || kind == parse.For then return i
    i = i - 1
  }
  0
}

-- Only a resolved device declaration consumes a mailbox here.
-- The type argument can span several nodes, as in arr byte.
fn split_port tree ref types.Source, n parse.Node -> u32 = {
  if n.kind != parse.Call || n.b == 0 then return 0
  let id = tree.refs[int tree.nodes[int n.a].token]
  if id == 0 || id >= 0x80000000 then return 0
  let d = tree.definitions[types.member tree.definitions (id - 1)]
  let name = tree.input.source[d.name..d.end]
  if tree.nodes[int d.node].c != 0 || !lex.same name "std.mailbox.split" && !lex.same name "std.mailbox.packets" then return 0
  var arg = n.b
  while tree.nodes[int arg].next != 0 { arg = tree.nodes[int arg].next }
  arg
}

-- The boot handle has index zero. Splitting it creates one writer
-- and one reader. A branch can move any subset of these three.
fn consume q ref Queue, t ref types.Table, tree ref types.Source, stack slice Frame, locals slice Local, arg u32 -> byte = {
  if arg == 0 || tree.nodes[int arg].kind != parse.Name then return 0
  let slot = local_slot tree locals tree.nodes[int arg]
  if slot < 0 || slot != 0 && locals[slot].endpoint == 0 then return 0
  if q.peer_error == 0 && loop_depth tree stack != 0 then q.peer_error = t.statement
  byte 1 << locals[slot].endpoint
}

-- Every send operand runs before the chosen body. A later
-- operand can therefore invalidate a read in an earlier arm.
fn select_input q ref Queue, t ref types.Table, tree ref types.Source, frame ref Frame, value u32, values ref buffer u32, used ref int, reads arr 3 int, dropped ref byte = {
  let arm = tree.nodes[int frame.arg]
  if frame.subject != 0 && frame.subject == arm.a && arm.d != 0 then {
    var channel_type = outer t value
    if channel_type.kind == types.Optional then channel_type = outer t channel_type.a
    if channel_type.kind == types.Send || channel_type.kind == types.Receive then {
      used = save values (copy used) channel_type.a
      if t.parents.len != 0 && contains t tree channel_type.a Handles then {
        let other = if arm.b != 0 then arm.b else u32 tree.nodes.len + tree.nodes[int arm.d].token
        let _ = routes.join t arm.a other
      }
    }
  }
  if frame.subject != 0 && frame.subject == arm.c then {
    for i in 0..reads.len {
      if reads[i] != frame.reads_before[i] then frame.reads_arm = frame.reads_arm | byte 1 << byte i
    }
    frame.dropped_arm = frame.dropped_arm | copy dropped
    dropped = frame.dropped_before
  } else {
    if copy dropped & frame.reads_arm != 0 && q.peer_error == 0 then q.peer_error = t.statement
    frame.dropped_before = copy dropped
  }
  frame.reads_before = reads
}

fn handle_value t ref types.Table, tree ref types.Source, scope slice Local, word str, arg u32, value u32 -> u32 = {
  let x = outer t value
  let memory = x.kind == types.Cap && x.a == types.capability "Memory"
  if lex.same word "clone" then {
    if !memory && x.kind != types.Send && x.kind != types.Receive then types.mismatch t "clone needs a channel or Memory" 0 value
    return value
  }
  let node = tree.nodes[int arg]
  let slot = if node.kind == parse.Name then local_slot tree scope node else -1
  let owns = slot >= 0 && !borrows t scope[slot].ty
  if lex.same word "lend" then {
    if !owns || scope[slot].ty != value || !(memory || x.kind == types.Cap && x.a == types.capability "Display") then types.reject t 19 "lend needs a Memory or Display binding"
    return value
  }
  if !contains t tree value Handles then types.mismatch t "drop needs a handle" 0 value else if !owns then types.reject t 19 "drop needs a local owner"
  types.intern t types.Unit 0 0
}

fn tag_only tree ref types.Source, x types.Type -> bool = {
  if x.kind != types.Named then return false
  let body = tree.nodes[int tree.nodes[int x.a].a]
  if body.kind != parse.Enumeration || body.b == 0 then return false
  var id = body.a
  while id != 0 {
    let variant = tree.nodes[int id]
    if variant.a != 0 then return false
    id = variant.next
  }
  true
}

-- Visible bindings cannot shadow each other. Even it can have a
-- different resolver slot inside an ordinary argument block.
fn same_fields tree ref types.Source, left u32, right u32 -> bool = {
  var a = tree.nodes[int left]
  var b = tree.nodes[int right]
  while a.kind == parse.Field && b.kind == parse.Field {
    if !lex.same (types.spelling tree a) (types.spelling tree b) then return false
    a = tree.nodes[int a.a]
    b = tree.nodes[int b.a]
  }
  a.kind == parse.Name && b.kind == parse.Name && lex.same (types.spelling tree a) (types.spelling tree b)
}

-- Keep the declaration intact for an assignment. A test refines
-- reads of the same immutable name or chain of fields until the
-- enclosing scope pops. A second assertion can refine a nested opt.
type Narrowing = rec node u32, ty u32

fn refined tree ref types.Source, facts slice Narrowing, node u32, declared u32 -> u32 = {
  var i = facts.len
  while i > 0 {
    i = i - 1
    if same_fields tree node facts[i].node then return facts[i].ty
  }
  declared
}

fn numeric kind types.Kind -> bool = fold.maximum kind != 0 || kind == types.Float || kind == types.F32

fn hint t ref types.Table, expected u32 -> u32 = {
  let x = outer t expected
  if x.kind == types.Optional && t.items[int x.a].kind == types.Alias && numeric (outer t x.a).kind then return x.a
  if numeric x.kind || x.kind == types.IntOperand then expected else u32 0
}

-- A conversion types integer literals with its destination, leaving
-- decimals floating and giving a typed arm priority over the hint.
fn arm_hint t ref types.Table, context u32, prior u32 -> u32 = {
  let k = t.items[int prior].kind
  if prior == 0 || k == types.Never || k == types.Unit then return context
  if context == 0 || t.items[int context].kind == types.IntOperand then prior else context
}

fn convertible t ref types.Table, tree ref types.Source, target u32, value u32 -> bool = {
  var x = outer t value
  if numeric x.kind then return true
  if x.kind == types.Packed then x = outer t x.a
  if x.kind != types.Named then return false
  let body = tree.nodes[int tree.nodes[int x.a].a]
  body.kind == parse.Enumeration && body.b != 0 && types.scalar (types.spelling tree tree.nodes[int body.b]) == t.items[int target].kind
}

fn span t ref types.Table, ty u32 -> u32 = {
  let x = t.items[int ty]
  if x.kind == types.Alias && t.items[int x.first].kind == types.Alias && numeric t.items[int x.plain].kind then x.first else u32 0
}

fn comparison op lex.Kind -> bool = op == lex.Eq || op == lex.Ne || op == lex.Lt || op == lex.Le || op == lex.Gt || op == lex.Ge

-- A product expects a scalar on either side. A point supplies its
-- span to adjacent arithmetic and its own type to a comparison.
fn beside t ref types.Table, op lex.Kind, ty u32 -> u32 = {
  if op == lex.Star || op == lex.Slash then return unnamed t ty
  let step = span t ty
  if step != 0 && !comparison op then step else ty
}

fn binary t ref types.Table, tree ref types.Source, op lex.Kind, token u32, left u32, right u32, a bool, b bool, expected u32 -> u32 = {
  let compare = comparison op
  let x = outer t left
  let y = outer t right
  if op == lex.And || op == lex.Or then {
    let boolean = types.intern t types.Bool 0 0
    if x.kind != types.Bool && x.kind != types.Never then types.mismatch t "expected boolean operands" boolean left else if y.kind != types.Bool && y.kind != types.Never then types.mismatch t "expected boolean operands" boolean right
    return boolean
  }
  if span t left != 0 || span t right != 0 then {
    let point = if span t left != 0 then left else right
    let step = span t point
    let sum = op == lex.Plus || op == lex.Minus
    let literal = if sum then step else if compare then point else unnamed t point
    let l = if a && left == unnamed t point then literal else left
    let r = if b && right == unnamed t point then literal else right
    if compare && l == r then return types.intern t types.Bool 0 0
    if op == lex.Minus && l == r then return step
    if sum && l == point && r == step || op == lex.Plus && l == step && r == point then return point
    types.detail t 8 "incompatible point operands" token l r
    return 0
  }
  let bits = op == lex.Amp || op == lex.Bar || op == lex.Caret || op == lex.Shl || op == lex.Shr
  if bits && (fold.maximum x.kind == 0 || fold.signed x.kind) then types.detail t 8 "expected unsigned operands" token 0 left
  let equal = (op == lex.Eq || op == lex.Ne) && (x.kind == types.Bool || tag_only tree x)
  if !numeric x.kind && !equal then types.detail t 8 "expected numeric operands" token 0 left
  let scale = op == lex.Star || op == lex.Slash
  let named_left = t.items[int left].kind == types.Alias
  let named_right = t.items[int right].kind == types.Alias
  var result = left
  if left != right then {
    if named_left == named_right || !numeric x.kind || x.kind != y.kind then types.mismatch t "incompatible operands" left right else if scale then {
      if !named_left && op == lex.Slash then types.detail t 8 "cannot divide a scalar by a quantity" token 0 right
    } else if !(if named_left then b else a) then types.mismatch t "incompatible operands" left right
    if named_right then result = right
  } else if scale && named_left then {
    if op == lex.Star then types.detail t 8 "cannot multiply two quantities" token left right
    result = unnamed t left
  } else if a && b && (scale && unnamed t expected == left || span t expected == left) then result = expected
  if compare then types.intern t types.Bool 0 0 else result
}

-- Fresh results carry their joined roots through options and
-- constructions. A stored record with borrowed fields is itself
-- a possible root. A stored tuple header owns its parts instead.
fn result_root t ref types.Table, tree ref types.Source, value u32, access Access -> u16 = {
  if access.root != 0 then return access.root
  if reference t value || contains t tree value Roots then return 0
  var x = outer t value
  while x.kind == types.Optional { x = outer t x.a }
  if x.kind == types.Tuple && !access.place && !access.unwrapped_place then 0 else ABSENT
}

-- Static data beside a slice does not shorten its lifetime.
-- A tuple shares this exception only if every borrow is read-only.
fn writable_result t ref types.Table, tree ref types.Source, value u32 -> bool = {
  var result = outer t value
  if result.kind == types.Ref then result = outer t result.a
  if result.kind != types.Tuple then return result.kind != types.Slice
  var list = result.a
  while list != 0 {
    let item = t.items[int list]
    let x = outer t item.a
    let part = if x.kind == types.Ref then x.a else item.a
    if (outer t part).kind != types.Slice && (reference t part || contains t tree part Roots) then return true
    list = item.b
  }
  false
}

-- Wait for the common result type. A later arm can turn an
-- earlier view into a slice. Only mark this choice's own joins.
-- A conflicting join fails here even when a later call
-- discards this argument or a projection reads just its length.
fn choice_result t ref types.Table, tree ref types.Source, value u32, access Access, contents u32 -> Access = {
  if copied_array t tree value then {
    var result = yielded t tree value access
    result.loan = contents
    return result
  }
  if access.loan != 0 && t.loans[int access.loan - 1].prior != 0 && (borrows t value || contains t tree value VariableSize || contains t tree value Mapping) then {
    let site = loan t { source = access.loan, statement = t.statement, joining = true }
    push t.uses (use_site site value LoanCheck)
  }
  if access.loan != 0 && writable_result t tree value then {
    var id = access.loan
    while id != 0 {
      t.loans[int id - 1].writable = true
      id = t.loans[int id - 1].prior
    }
  }
  yielded t tree value access
}

-- Whether several arms or results gave a loan. A field read in place
-- keeps the choice it was read from.
fn chosen t ref types.Table, source u32 -> bool = {
  let item = t.loans[int source - 1]
  item.prior != 0 || item.field != 0 && item.source != 0 && t.loans[int item.source - 1].prior != 0
}

-- A choice and a tuple keep the one common root, if any.
-- An additional result cannot promise a whole borrow.
fn join_root prior u16, root u16 -> u16 = {
  if prior == ABSENT then return root | PARTIAL
  if root != ABSENT && prior | PARTIAL != root | PARTIAL then return 0
  prior
}

-- A divergent arm supplies no value. A literal can take the
-- nominal type of a producing arm with the same representation.
-- The first arm needs storage even if a later arm determines
-- its type. Select moves later operands before all the bodies.
-- An if starts with its then value. Match and select accumulate
-- possible roots without promising a whole referent.
-- Keep the lifetime of each payload before joining holders.
-- A payload-free alternative cannot turn a borrow into a local.
-- Whichever arm supplies the view type, convert the array
-- arm to a borrow before joining their possible roots.
-- The first arm says whether the result is all of its root (lang/roots.c rtop).
-- A new value of the statement's own has no loan. The global that
-- another arm gives clashes with it as with any temporary. A link read in
-- one arm beside None in another is a copy of the link, no reference.
fn join_arm t ref types.Table, tree ref types.Source, frame ref Frame, value u32, all_literal bool, access Access = {
  if t.recording_body && pinned t tree value access.origin then frame.access.origin = Component
  frame.access.local_array = frame.access.local_array || access.local_array
  frame.access.part = frame.access.part || access.part
  frame.access.link_field = frame.access.link_field || access.link_field
  frame.access.pins = frame.access.pins | access.pins
  frame.access.parts = frame.access.parts | access.parts
  let prior = frame.fields
  if t.items[int value].kind != types.Never && access.linked != 0 then frame.access.linked = join_link t value frame.access.linked access.linked
  if t.items[int value].kind != types.Never then {
    let unrooted = access.temporary && access.loan == 0 && contains t tree value Roots
    let by_address = access.expires && !unrooted && (contains t tree value VariableSize || contains t tree value Mapping)
    let source = if reference t value || sized (outer t value).kind || by_address then stored_loan t tree value access else access.loan
    if contains t tree value Roots then frame.arm_contents = join_loan t frame.arm_contents (held_loan t tree value value access)
    if source != 0 then {
      let earlier = frame.access.loan
      let first = if prior == 0 then source else earlier
      let form = tree.nodes[int frame.node].kind
      let whole = form == parse.Match || form == parse.Select || first == 0 || t.loans[int first - 1].undivided
      let holds = reference t value || sized (outer t value).kind || by_address || borrows t value || contains t tree value VariableSize || contains t tree value Roots
      let joined = earlier != 0 && holds
      frame.access.loan = loan t { prior = earlier, source = source, undivided = whole, told = joined }
      if joined && !frame.own_arm then {
        let site = loan t { source = frame.access.loan, statement = t.statement, joining = true, arm_join = true }
        push t.uses (use_site site value LoanCheck)
      }
    }
    let own = source == 0 && access.root != STATIC && !reference t value && (sized (outer t value).kind || contains t tree value VariableSize)
    let rooted = if own then frame.access.loan else source
    if rooted != 0 && own != frame.own_arm then {
      let site = loan t { source = rooted, statement = t.statement, joining = true, arm_join = true, unrooted = true }
      push t.uses (use_site site value LoanCheck)
    }
    frame.own_arm = frame.own_arm || own
    if access.expires && frame.access.token == 0 then frame.access.token = access.token
    frame.access.expires = frame.access.expires || access.expires
    if access.borrowed_local || !access.temporary && access.expires && contains t tree value Roots then frame.access.borrowed_local = true
    frame.access.temporary = frame.access.temporary || access.temporary
  }
  var root = if t.items[int value].kind == types.Never then ABSENT else access.root
  if prior == 0 then frame.access.root = ABSENT else if t.items[int prior].kind != types.Never && t.items[int value].kind != types.Never then {
    if reference t prior && !reference t value then {
      root = access.storage | PARTIAL
      if access.expires && access.temporary && (outer t value).kind == types.Fixed then {
        types.detail t 21 "reference outlives its block" 0 0 0
        let _ = types.collect t
      }
    }
    if !reference t prior && reference t value then frame.access.root = frame.access.storage | PARTIAL
    if (outer t prior).kind == types.Slice || (outer t value).kind == types.Slice then {
      if frame.access.root == STATIC then frame.access.root = root
      if root == STATIC then root = frame.access.root
    }
  }
  frame.access.root = join_root frame.access.root root
  if prior == 0 || t.items[int prior].kind == types.Never then {
    frame.access.storage = access.storage
  } else if t.items[int value].kind != types.Never then {
    frame.access.storage = join_root frame.access.storage access.storage
  }
  if prior == 0 then frame.first_arm = u32 t.uses.len - frame.use_start
  if prior == 0 || t.items[int prior].kind == types.Never then {
    frame.fields = value
    frame.literal = all_literal
    return
  }
  if t.items[int value].kind == types.Never then return
  let linked = payload_kind t value == types.Link
  if frame.access.link_field && linked != (payload_kind t prior == types.Link) then {
    frame.access.part = false
    frame.access.origin = BoundValue
    if linked then frame.fields = value
    return
  }
  let kind = (outer t value).kind
  if frame.literal != all_literal && numeric kind && (outer t prior).kind == kind then {
    if !all_literal then frame.fields = value
  } else if !fits t prior value false then {
    if !fits t value prior false then types.mismatch t "incompatible branches" prior value
    frame.fields = value
  }
  frame.literal = frame.literal && all_literal
}

-- Only the result of a leading literal waits. Check every head
-- in source order, immediately before its arm.
fn arm_order tree ref types.Source, start u32 -> ArmOrder = {
  if start == 0 || !resolve.literal tree.nodes tree.input tree.nodes[int start].b then return InOrder
  var id = tree.nodes[int start].next
  while id != 0 {
    let arm = tree.nodes[int id]
    if !resolve.literal tree.nodes tree.input arm.b then return TypedFirst
    id = arm.next
  }
  InOrder
}

fn number_heads t ref types.Table, tree ref types.Source, frame ref Frame, seen ref buffer u64, count int -> int = {
  let ty = frame.subject
  let limit = fold.maximum (outer t ty).kind
  let arm = tree.nodes[int frame.arg]
  if arm.a != 0 then types.reject t 9 "a value binds no name"
  var top = count
  var head = arm.c
  while head != 0 {
    let n = tree.nodes[int head]
    var bits = u64 0
    if n.kind == parse.Integer then {
      let v, ok = parse.unsigned (types.spelling tree n) limit
      if !ok then types.detail t 10 "integer literal out of range" n.token 0 ty
      bits = v
    } else {
      read_data t tree n true
      let index = fold.declaration tree n
      if index >= 0 && tree.nodes[int tree.definitions[index].node].kind == parse.Type then {
        let node = tree.definitions[index].node
        if tree.refs[int n.token] == tree.nodes[int node].token + 1 then types.detail t 8 "type in pattern" n.token 0 0 else types.mismatch t "incompatible pattern type" ty (types.intern t types.Named node 0)
        return top
      }
      if index >= 0 && t.values[index].state != fold.FOLDED then {
        let _ = fold.count t tree tree.definitions[index].node 0
      }
      if index < 0 || t.values[index].state != fold.FOLDED then {
        if index < 0 && (types.spelling tree n).len == 1 then types.detail t 7 "unresolved name" n.token 0 0 else types.fail t "expected an integer constant"
        return top
      }
      let decl = tree.nodes[int tree.definitions[index].node]
      let declared = field_type t tree decl 0
      if declared != ty then types.mismatch t "incompatible pattern type" ty declared
      let v = t.values[index]
      bits = if v.negative == 0 then v.magnitude else 0xffffffffffffffff - v.magnitude + 1
    }
    for previous in seen[frame.heads..top] {
      if bits == previous then types.detail t 6 "duplicate pattern" n.token 0 0
    }
    if t.error.len != 0 then return top
    top = save seen top bits
    head = n.next
  }
  top
}

-- A place is taken only by an arm that binds a handle. Other
-- subjects need a layout up front to decide whether to move.
fn match_subject t ref types.Table, tree ref types.Source, frame ref Frame, node u32, value u32, access Access -> u32 = {
  frame.pattern_root = access.root
  frame.pattern_loan = if reference t value then stored_loan t tree value access else access.loan
  frame.pattern_expires = access.expires
  frame.pattern_owner = owner t tree value access.origin
  frame.pattern_origin = bound_origin access
  let source = matched_place tree node
  frame.pattern_stored = t.recording_body && (access.place || access.unwrapped_place || (outer t value).kind == types.Ref)
  frame.pattern_global = frame.pattern_stored && source.kind == parse.Name && (outer t value).kind != types.Ref && fold.declaration tree source >= 0
  if source.kind != parse.Name && source.kind != parse.Field && source.kind != parse.Index then {
    let _ = reserve_value t value (int frame.use_start)
  }
  var ty = if (outer t value).kind == types.Ref then (outer t value).a else value
  if (outer t ty).kind == types.Packed then ty = (outer t ty).a
  let subject = outer t ty
  if subject.kind == types.Named then {
    let body = tree.nodes[int tree.nodes[int subject.a].a]
    if body.kind == parse.Enumeration then {
      if frame.pattern_stored then frame.pattern_loan = stored_loan t tree value access
      if access.temporary then frame.pattern_expires = access.borrowed_local
      if boot.count tree body.a > 256 then types.fail t "more than 256 variants"
      if subject.plain == 0 then types.normalize t tree (int ty)
      return ty
    }
  } else if subject.kind == types.Optional || fold.maximum subject.kind != 0 && span t ty == 0 then return ty
  types.detail t 8 "expected an integer, option or enum match" 0 0 ty
  0
}

-- Resolve each head against the concrete subject. A variant with
-- the same spelling from another enum cannot bind these fields.
fn enum_heads q ref Queue, t ref types.Table, tree ref types.Source, frame ref Frame, calls ref buffer u32, locals view Local -> int = {
  let subject = outer t frame.subject
  let body = tree.nodes[int tree.nodes[int subject.a].a]
  let arm = tree.nodes[int frame.arg]
  var end = frame.mark - 1
  var id = arm.c
  while id != 0 && t.error.len == 0 {
    let head = tree.nodes[int id]
    var variant = body.a
    var i = 0
    while variant != 0 && tree.nodes[int variant].token + 1 != tree.refs[int head.token] {
      variant = tree.nodes[int variant].next
      i = i + 1
    }
    if head.kind != parse.Name || variant == 0 then {
      types.detail t 8 "expected a variant of the matched enum" head.token 0 frame.subject
      return end
    }
    let bit = u64 1 << u64 (i % 64)
    if frame.given[i / 64] & bit != 0 then types.detail t 6 "duplicate pattern" head.token 0 0
    frame.given[i / 64] = frame.given[i / 64] | bit
    selection q t tree calls id subject.plain
    var field = tree.nodes[int variant].a
    var name = arm.a
    if boot.count tree field != boot.count tree name then {
      types.detail t 9 "wrong number of pattern bindings" 0 (u32 (boot.count tree name)) (u32 (boot.count tree field))
      return end
    }
    while name != 0 && t.error.len == 0 {
      let f = tree.nodes[int field]
      let declared = field_type t tree f subject.b
      if contains t tree declared Handles then frame.takes_handle = true
      let ty = read_type t declared frame.pattern_owner parse.Match
      let binding = tree.nodes[int name]
      let _ = reserve_value t ty t.uses.len
      pattern_binding t ty binding.token
      locals[end] = branch_local t tree locals[0..end] frame.narrowed binding.token ty false
      locals[end].origin = if copied_part t tree ty then Component else frame.pattern_owner
      if reference t ty then {
        locals[end].loan = frame.pattern_loan
        if frame.pattern_stored && borrows t declared then locals[end].loan = loan t { source = frame.pattern_loan, far = true }
        locals[end].target = frame.pattern_root | PARTIAL
        locals[end].expires = frame.pattern_expires
      }
      end = end + 1
      field = f.next
      name = binding.next
    }
    if frame.takes_handle && frame.pattern_loan != 0 then {
      let slot = int t.loans[int frame.pattern_loan - 1].local
      if slot != 0 && slot <= frame.mark then shrink t tree locals[0..end] slot 0 0 frame.held 0 0
    }
    id = head.next
  }
  end
}

-- A match takes a named place only when an arm binds a
-- handle. An option unwrap preserves the underlying place.
fn matched_place tree ref types.Source, node u32 -> parse.Node = {
  var subject = types.operand tree node
  while subject.kind == parse.Prefix && tree.input.tokens[int subject.token].kind == lex.Try {
    subject = types.operand tree subject.a
  }
  subject
}

-- A block supplies the value of its last expression.
fn sequence_tail tree ref types.Source, node u32 -> u32 = {
  var id = node
  while id != 0 && tree.nodes[int id].kind == parse.Block {
    id = tree.nodes[int id].b
    while id != 0 && tree.nodes[int id].next != 0 { id = tree.nodes[int id].next }
  }
  id
}

-- Save the values that a choice gives, one for each arm. A node that is not
-- a choice saves none.
fn save_arms tree ref types.Source, rest ref buffer u32, top int, node u32 -> int = {
  let n = tree.nodes[int node]
  var next = top
  if n.kind == parse.If || n.kind == parse.IfLet then {
    next = save rest next n.b
    next = save rest next n.c
  } else if n.kind == parse.Match || n.kind == parse.Select then {
    var arm = if n.kind == parse.Match then n.b else n.a
    while arm != 0 {
      let a = tree.nodes[int arm]
      next = save rest next (if n.kind == parse.Match then a.b else a.c)
      arm = a.next
    }
  }
  next
}

-- Whether a node can give a name or a part of one, which holds the value
-- already. In a choice one such arm is enough: an arm that gives a new value
-- beside it is refused (unbound temporary handle).
fn named_part tree ref types.Source, node u32 -> bool = {
  var rest = buffer u32
  var waiting = save rest 0 node
  while waiting > 0 {
    waiting = waiting - 1
    let id = sequence_tail tree rest[waiting]
    let next = save_arms tree rest waiting id
    if next == waiting then {
      let n = types.operand tree id
      if n.kind == parse.Name then return true
      let inside = n.kind == parse.Field || n.kind == parse.Index || n.kind == parse.Prefix && tree.input.tokens[int n.token].kind == lex.Try
      if inside then waiting = save rest waiting n.a
    } else waiting = next
  }
  false
}

-- Check the heads in source order, even when a leading literal
-- needs the type of a later arm. A deferred literal cannot use its
-- binder. Only a blank name can survive that scope check.
fn unmatched_handle t ref types.Table, tree ref types.Source, frame ref Frame, subject types.Type = {
  if !frame.blank || frame.pattern_stored && !frame.takes_handle then return
  if subject.kind == types.Optional then {
    if frame.given[0] & 1 == 0 && contains t tree subject.a Handles then types.reject t 13 "unmatched handle"
  } else if subject.kind == types.Named then {
    var id = tree.nodes[int tree.nodes[int subject.a].a].a
    var i = 0
    while id != 0 {
      let variant = tree.nodes[int id]
      if frame.given[i / 64] & u64 1 << u64 (i % 64) == 0 then {
        var field = variant.a
        while field != 0 {
          let n = tree.nodes[int field]
          if contains t tree (field_type t tree n subject.b) Handles then {
            types.detail t 13 "unmatched handle" variant.token 0 0
            return
          }
          field = n.next
        }
      }
      id = variant.next
      i = i + 1
    }
  }
}

fn next_arm q ref Queue, t ref types.Table, tree ref types.Source, frame ref Frame, calls ref buffer u32, patterns ref buffer u64, start int, locals view Local -> int, int = {
  let subject = outer t frame.subject
  let count = frame.mark - 1
  var heads = start
  while t.error.len == 0 {
    if frame.arg == 0 then {
      if frame.order != TypedFirst then break
      frame.order = LiteralsLast
      frame.arg = tree.nodes[int frame.node].b
    }
    let arm = tree.nodes[int frame.arg]
    let literal = resolve.literal tree.nodes tree.input arm.b
    if frame.order == LiteralsLast then {
      if literal then break
      frame.arg = arm.next
      continue
    }
    frame.blank = arm.c == 0
    var end = count
    if subject.kind == types.Optional && !frame.blank then {
      var id = arm.c
      while id != 0 && t.error.len == 0 {
        let head = tree.nodes[int id]
        let name = types.spelling tree head
        let some = lex.same name "Some"
        if head.kind != parse.Name || head.a != 0 || !some && !lex.same name "None" then {
          types.reject t 8 "expected Some or None"
          break
        }
        let bit = if some then u64 1 else u64 2
        if frame.given[0] & bit != 0 then types.reject t 6 "duplicate pattern"
        frame.given[0] = frame.given[0] | bit
        if boot.count tree arm.a != (if some then 1 else 0) then types.detail t 9 "wrong number of pattern bindings" 0 (u32 (boot.count tree arm.a)) (if some then 1 else 0)
        id = head.next
      }
      if t.error.len != 0 then break
      if arm.a != 0 then {
        let _ = read_link t subject.a frame.pattern_owner parse.Match
        let _ = reserve_value t subject.a t.uses.len
        pattern_binding t subject.a tree.nodes[int arm.a].token
        locals[count] = branch_local t tree locals[0..count] frame.narrowed tree.nodes[int arm.a].token subject.a false
        locals[count].origin = frame.pattern_origin
        if reference t subject.a then {
          locals[count].loan = undivided t frame.pattern_loan false
          locals[count].target = frame.pattern_root | PARTIAL
          locals[count].expires = frame.pattern_expires
        }
        end = count + 1
      }
    } else if subject.kind == types.Named && !frame.blank then {
      end = enum_heads q t tree frame calls locals
    } else if !frame.blank then heads = number_heads t tree frame patterns heads
    if frame.pattern_global && t.error.len == 0 then {
      for i in count..end { push t.uses (use_site t.statement locals[i].ty GlobalMove) }
    }
    if frame.order == InOrder || !literal then return heads, end
    let _ = close_bindings t locals[count..end] "unused binding" (-1) 0 0
    frame.arg = arm.next
  }
  if frame.arg == 0 then {
    unmatched_handle t tree frame subject
    if subject.kind == types.Optional then {
      if frame.given[0] == 3 && frame.blank then types.reject t 6 "duplicate pattern"
      if frame.given[0] != 3 && !frame.blank then types.detail t 12 "incomplete option match" (u32 frame.given[0]) 0 frame.subject
    } else if subject.kind == types.Named then {
      let body = tree.nodes[int tree.nodes[int subject.a].a]
      var missing = body.a
      for i in 0..int (boot.count tree body.a) {
        if frame.given[i / 64] & u64 1 << u64 (i % 64) == 0 then break
        missing = tree.nodes[int missing].next
      }
      if missing == 0 && frame.blank then types.detail t 6 "duplicate pattern" 0 0 frame.subject
      if missing != 0 && !frame.blank then types.detail t 12 "incomplete enum match" tree.nodes[int missing].token 0 frame.subject
    } else if !frame.blank then types.detail t 12 "integer match needs a default arm" 0 0 frame.subject
  }
  return heads, count
}

-- An ordinary guard can narrow the original binding. An if let
-- introduces its own name instead.
fn narrow t ref types.Table, tree ref types.Source, n parse.Node, value u32, place Place, access Access, count int, facts ref buffer Narrowing, start int -> int = {
  var narrowed = start
  let condition = outer t value
  if condition.kind != types.Bool && condition.kind != types.Optional then {
    types.detail t 8 "expected a boolean condition" 0 0 value
    return narrowed
  }
  let test = tree.nodes[int n.a]
  if condition.kind == types.Optional && place == Temporary && !access.writable && contains t tree value Handles then {
    types.detail t 13 "discarded temporary handle" 0 0 value
    return narrowed
  }
  if condition.kind == types.Optional && place == Immutable then {
    if test.kind == parse.Name || test.kind == parse.Field && (outer t condition.a).kind != types.Optional then {
      if count + narrowed + 1 >= resolve.LOCALS then types.fail t "too many visible bindings"
      narrowed = save facts narrowed Narrowing { n.a, condition.a }
    }
  }
  narrowed
}

-- An instance can use a type letter in a value such as buffer T.
-- The code hash uses the signature position of a written
-- letter even when two bindings have the same type.
-- A printer letter in a type expression can stand for none even
-- though its parameter stays symbolic. Reserve zero for missing names.
-- Only a block in the declared signature consumed a literal.
fn parameters t ref types.Table, tree ref types.Source, fnc Function, decl parse.Node, locals ref arr resolve.LOCALS Local, ordinals ref arr 26 u32 -> int = {
  var formal = decl.a
  var count = 0
  var blocks = 0
  var bound = 0
  let signature = if fnc.arity == 0 then fnc.signature else types.declared t tree decl
  var written = t.items[int signature].a
  var param = t.items[int fnc.signature].a
  while param != 0 {
    let item = t.items[int param]
    let p = tree.nodes[int formal]
    locals[count] = declare t tree locals[0..count] 0 p.token item.a false
    locals[count].outer_count = 0
    locals[count].origin = BoundValue
    locals[count].parameter = true
    locals[count].node = formal
    if borrows t item.a then {
      locals[count].target = u16 (count + 1) | PARTIAL
      if t.recording_body then locals[count].loan = loan t { root_name = p.token, sources = u32 1 << u32 count }
    }
    if (outer t item.a).kind == types.Function then {
      if blocks == fnc.blocks.len then {
        types.reject t 4 "more than 4 block parameters"
        return 0
      }
      blocks = blocks + 1
      if (outer t t.items[int written].a).kind == types.Function then {
        locals[count].target = fnc.blocks[bound]
        bound = bound + 1
      }
    }
    written = t.items[int written].b
    formal = p.next
    count = count + 1
    param = item.b
  }
  for i in 0..t.letters.len { t.letters[i] = 0 }
  if fnc.arity != 0 then {
    for i in 0..t.variables.len {
      let name = parse.spelling tree.input (int t.variables[i])
      if name.len == 1 && lex.upper name[0] then {
        ordinals[int name[0] - 65] = u32 i + 1
        let binding = fnc.bindings[i]
        t.letters[int name[0] - 65] = if binding == 0 then types.intern t types.Unbound 0 0 else binding
      }
    }
  }
  count
}

-- All operands precede all bodies. Only then does each case
-- join its message followed by the same select result. The
-- first case can be a default, deadline or cell wait.
fn select_uses t ref types.Table, tree ref types.Source, first u32, messages slice u32, result u32 = {
  let arm = tree.nodes[int first]
  var index = 0
  if arm.d != 0 && tree.input.tokens[int arm.token].kind != lex.Await && messages.len != 0 then {
    let _ = join_use t messages[0] t.uses.len
    index = 1
  }
  let _ = join_use t result t.uses.len
  for item in messages[index..messages.len] { let _ = join_use t item t.uses.len }
}

-- A case evaluates its endpoint and optional send value before
-- introducing the result binding. Only its body sees the binding.
-- Unlike match, select checks even literal bodies in written order.
-- Endpoint uses move ahead of every case. Their places
-- are live on entry to each arm.
fn next_case t ref types.Table, tree ref types.Source, clock u32, frame ref Frame, locals view Local, count int, value u32, access Access, literal bool, held ref int -> u32, int = {
  var arm = tree.nodes[int frame.arg]
  let previous = frame.subject
  if previous != 0 && previous != arm.c then {
    if previous == arm.b then {
      copy_use t value 0 access 0 2
      let _ = reserve_value t value t.uses.len
      if t.items[int value].kind != types.Never && frame.expected != value then {
        let _ = reserve_value t frame.expected t.uses.len
      }
    }
    frame.before_arm = copy held - (if frame.case_result then 1 else 0)
    value_first t frame.use_start frame.use_split
    frame.use_start = frame.use_start + (u32 t.uses.len - frame.use_split)
  }
  frame.use_split = u32 t.uses.len
  if previous == 0 || previous == arm.c then {
    if previous != 0 then {
      if !frame.read || !access.range then lend t frame.expected value access
      let statement = t.items[int frame.param].kind == types.Unit
      if statement then discard t tree value
      held = close_scope t tree frame.mark locals[0..count] value access (copy held) statement
      if !statement then {
        let left = leave_scope t tree value access frame.mark frame.before_scope false
        if left.loan != 0 && t.loans[int left.loan - 1].scope_end then t.loans[int left.loan - 1].end_of = 3
        join_arm t tree frame value literal left
      }
      held = arm_places t frame (copy held) (arm.next == 0)
      frame.case_result = copy held > frame.before_arm
      frame.arg = arm.next
      if frame.arg == 0 then return 0, frame.mark
      arm = tree.nodes[int frame.arg]
      frame.use_split = u32 t.uses.len
    }
    if arm.a == 0 then frame.blank = true else {
      frame.expected = 0
      if arm.d == 0 then frame.expected = if tree.nodes[int arm.a].kind == parse.Integer then clock else types.intern t types.Optional clock 0
      return arm.a, frame.mark
    }
  } else {
    lend t frame.expected value access
    let operand = outer t value
    let ty = if operand.kind == types.Optional then operand.a else value
    if arm.d == 0 then {
      if !fits t clock ty true then types.mismatch t "expected a clock reading" clock ty
      if frame.deadline then types.reject t 34 "select has more than one until case"
      frame.deadline = true
    } else {
      var binding = types.intern t types.Bool 0 0
      if previous == arm.a then {
        let wait = tree.input.tokens[int arm.token].kind == lex.Await
        let want = if wait then types.Cell else if arm.b == 0 then types.Receive else types.Send
        let channel_type = outer t ty
        if channel_type.kind != want then {
          types.detail t 8 "wrong select operand" arm.token 0 ty
          return 0, frame.mark
        }
        if arm.b != 0 then {
          frame.optional_send = operand.kind == types.Optional
          frame.expected = channel_type.a
          return arm.b, frame.mark
        }
        let item = if wait then types.intern t types.Int 0 0 else channel_type.a
        binding = types.intern t types.Optional item 0
      } else if !fits t frame.expected value true then types.mismatch t "incompatible send value" frame.expected value
      let _ = reserve_value t binding t.uses.len
      pattern_binding t binding tree.nodes[int arm.d].token
      locals[frame.mark] = branch_local t tree locals[0..frame.mark] frame.narrowed tree.nodes[int arm.d].token binding false
    }
  }
  frame.expected = arm_hint t frame.param frame.fields
  return arm.c, frame.mark + (if arm.d == 0 then 0 else 1)
}

fn program_argument t ref types.Table, tree ref types.Source, value u32, arg u32 -> u32 = {
  let program = outer t value
  if program.kind != types.Prog && program.kind != types.Program then {
    types.reject t 8 "spawn prog takes a main function, a prog or a program capability"
    return 0
  }
  if t.items[int program.a].kind == types.Unit then {
    if arg != 0 then types.reject t 9 "this program takes no arguments"
  } else if arg == 0 || tree.nodes[int arg].next != 0 then types.reject t 9 "a program spawn takes one argument"
  program.a
}

fn loop_element t ref types.Table, value u32, mutable bool, origin Origin -> u32 = {
  let source = outer t value
  if source.kind == types.Receive then return source.a
  if mutable then {
    types.reject t 8 "for var needs a receive channel"
    return 0
  }
  if source.kind == types.Range then return types.intern t types.Int 0 0
  let base = through t value
  if sized base.kind then return read_type t base.a origin parse.For
  types.mismatch t "expected a range, collection or receive channel" 0 value
  0
}

-- Keep the collection's place while checking the bounds.
-- A range borrows the original storage. A view alone
-- cannot distinguish a held data stack from a fixed array.
fn index_base t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, value u32, access Access, place Place -> u32 = {
  let index = tree.nodes[int n.b]
  let range = index.kind == parse.Range
  let base = through t value
  if !sized base.kind then {
    types.detail t 8 "expected an array, buffer, view or slice" 0 0 value
    return 0
  }
  frame.access = access
  frame.access.storage = borrow_root t value access | PARTIAL
  let given = access.loan != 0 && t.loans[int access.loan - 1].given && !borrows t value
  if given && contains t tree base.a Roots then frame.access.loan = 0
  if range then {
    frame.access.root = frame.access.storage
    frame.access.loan = viewed_loan t tree value access
  }
  frame.access.place = !range
  frame.access.origin = owner t tree value access.origin
  frame.access.part = false
  frame.access.range = range
  if range then frame.access.persistent = false
  let via = base.kind == types.View || (outer t value).kind == types.Ref
  if base.kind == types.Slice || range && access.readonly then {
    frame.access.readonly = true
    frame.access.deprecated = 0
  }
  if via || range || base.kind == types.Slice then frame.access.made = false
  frame.access.writable = !range && !frame.access.readonly && (access.writable || via)
  if !range && place != Temporary then frame.place = Rooted
  if range then {
    let kind = if frame.access.readonly then types.Slice else types.View
    frame.param = types.intern t kind base.a 0
    return n.b
  } else {
    frame.param = read_type t base.a frame.access.origin parse.Index
    frame.access.link_field = payload_kind t base.a == types.Link
    frame.access.root = part_root t tree frame.param frame.access
    if t.recording_body && borrows t base.a then {
      let source = stored_loan t tree frame.param frame.access
      frame.access.loan = loan t { source = source, far = true }
    }
    frame.access.part = copied_part t tree frame.param
    return n.b
  }
}

-- A link or reference in stored data may reach any part of its
-- owner. A fresh construction still carries the original borrow.
fn part_root t ref types.Table, tree ref types.Source, ty u32, access Access -> u16 = {
  if !reference t ty && !contains t tree ty Roots then return 0
  if access.storage == PARTIAL then access.root | PARTIAL else access.storage
}

-- A place and a reference stored in it need not have the same
-- root. A range or implicit view borrows the former for an array.
fn borrow_root t ref types.Table, value u32, access Access -> u16 = {
  if reference t value then access.root else access.storage
}

-- An in clause names another field. Its initializer must be a
-- binding, even when a named view appears before the handle.
fn mapping_owner tree ref types.Source, frame ref Frame, locals slice Local -> u16 = {
  let name = parse.spelling tree.input (int frame.owner_token)
  var arg = tree.nodes[int frame.node].a
  var field = frame.fields
  while arg != 0 {
    let init = tree.nodes[int arg]
    let named = init.kind == parse.Named
    if !named && field == 0 then return ABSENT
    let key = if named then init else tree.nodes[int field]
    if lex.same (types.spelling tree key) name then {
      let value = if named then tree.nodes[int init.a] else init
      if value.kind != parse.Name then return ABSENT
      let slot = local_slot tree locals value
      if slot < 0 then return ABSENT
      return u16 (slot + 1)
    }
    if !named then field = key.next
    arg = init.next
  }
  ABSENT
}

-- Constant records are serialized without executing their constructor.
fn constant_field t ref types.Table, tree ref types.Source, frame ref Frame, target u32 = {
  let arg = tree.nodes[int frame.arg]
  let id = if arg.kind == parse.Named then arg.a else frame.arg
  var n = tree.nodes[int id]
  let ty = outer t target
  if ty.kind == types.Bound then {
    if string_constant tree n then {
      let d = tree.definitions[fold.declaration tree n]
      n = tree.nodes[int tree.nodes[int d.node].b]
    }
    if n.kind != parse.String then {
      types.detail t 10 "string field requires literal" frame.subject 0 0
      return
    }
    if tree.input.tokens[int n.token].bad_escape then {
      types.detail t 10 "unknown escape in field" frame.subject 0 0
      return
    }
    let text = types.spelling tree n
    var size = u32 0
    var i = 1
    while i + 1 < text.len {
      if text[i] == 92 then i = i + 1
      size = size + 1
      i = i + 1
    }
    if size > ty.b then types.detail t 10 "string field too long" frame.subject ty.b size
  } else if ty.kind == types.Prog || ty.kind == types.Program then {
    if n.kind != parse.Call || !lex.same (types.spelling tree tree.nodes[int n.a]) "prog" then types.detail t 10 "program field requires prog" frame.subject 0 0
  } else if numeric ty.kind then {
    let _ = fold.numeric t tree id 0 ty.kind true
    if t.error.len != 0 && t.code == 0 then {
      t.code = 10
      t.actual = target
      if n.kind == parse.Name then t.subject = n.token
    }
  }
}

-- A slice field copies its elements. A view keeps a borrow of
-- the original array even if there is no explicit ref expression.
fn accept_field t ref types.Table, tree ref types.Source, frame ref Frame, value u32, access Access, locals slice Local = {
  var actual = access
  actual.place = false
  t.conflict = false
  if t.items[int value].kind == types.Unit || !argument t frame.call frame.param value actual then {
    if t.conflict && types.recovering t then {
      types.reject t 11 "incompatible argument"
      return
    }
    let want = outer t frame.param
    let got = outer t value
    if want.kind == types.Bound && int t.member < tree.definitions.len && tree.nodes[int tree.definitions[int t.member].node].kind == parse.Constant && t.items[int want.a].kind == types.Byte && got.kind == types.Slice && got.a == want.a then {
      constant_field t tree frame frame.param
      return
    }
    types.mismatch t "incompatible field" frame.param value
    return
  }
  let target = subst t frame.call frame.param
  if tree.nodes[int tree.definitions[int t.member].node].kind == parse.Constant then {
    constant_field t tree frame target
    return
  }
  if (outer t target).kind == types.Slice then {
    copy_use t value target access frame.arg 0
    return
  }
  if frame.owner_token != 0 then {
    copy_use t value target access frame.arg 0
    if t.recording_body then {
      let owner = mapping_owner tree frame locals
      let site = loan t { source = stored_loan t tree value access, statement = t.statement, stored = true, mapping_owner = owner, caller_name = frame.call.signature, token = frame.subject }
      push t.uses (use_site site value LoanCheck)
    }
    return
  }
  if payload_kind t target == types.Link && access.root != ABSENT then frame.access.linked = join_link t value frame.access.linked (stored_loan t tree value access)
  stored_use t tree value target access frame.subject frame.call.signature frame.arg 0
  if borrows t target then {
    let source = stored_loan t tree value access
    if source != 0 && access.temporary && !borrows t value then t.loans[int source - 1].unheld = true
    frame.access.loan = join_loan t frame.access.loan source
  } else if contains t tree target Roots then frame.access.loan = join_loan t frame.access.loan (held_loan t tree value target access)
  if access.borrowed_local || access.expires && (reference t target || !access.temporary && contains t tree target Roots) then frame.access.borrowed_local = true
  var root = result_root t tree value access
  if reference t target && !reference t value then { root = access.storage }
  frame.access.root = join_root frame.access.root root
}

-- Copying a stored address preserves its existing pin. It does
-- not copy the referent. A pinned whole pins each result on use.
fn prefix t ref types.Table, tree ref types.Source, op lex.Kind, value u32, access Access -> u32, Access = {
  let operand = outer t value
  let temporary = Access { }
  if op == lex.Ref then {
    if operand.kind == types.Ref then {
      var borrowed = access
      borrowed.place = false
      return value, borrowed
    }
    lend t 0 value access
    t.written = true
    if !access.place then types.reject t 19 "ref needs a place"
    if !access.writable then immutable t access true
    if access.deprecated != 0 then types.detail t 37 "deprecated field" access.deprecated 0 0
    if access.made then types.detail t 14 "field only set at construction" access.made_field 0 access.made_type
    let target = borrow_root t value access
    let holds = t.recording_body && pinned t tree value access.origin
    return types.intern t types.Ref value 0, Access { loan = stored_loan t tree value access, scope = access.scope, owner = access.owner, root = target, origin = (if holds then Component else Whole), expires = access.expires }
  }
  if op == lex.Try then {
    lend t 0 value access
    if operand.kind == types.Bool then return types.intern t types.Unit 0 0, temporary
    if operand.kind == types.Optional then {
      var result = temporary_value access
      result.unwrapped_place = access.place || access.unwrapped_place
      return operand.a, result
    }
    types.detail t 8 "try needs a boolean or option" 0 0 value
    return 0, temporary
  }
  if operand.kind == types.Ref then {
    let whole = access.root != 0 && access.root & PARTIAL == 0
    let links = if whole then DirectLinks else AnyLinks
    var result = Access { loan = access.loan, scope = access.scope, owner = access.owner, expires = access.expires }
    if reference t operand.a || contains t tree operand.a Roots then result.root = access.root | PARTIAL
    if !contains t tree operand.a VariableSize then {
      result.storage = access.root | PARTIAL
      if access.loan != 0 && !reference t operand.a then result.loan = loan t { source = access.loan, single_place = true }
    } else {
      result.expires = true
      result.temporary = true
      if !contains t tree operand.a Roots then result.loan = 0
      result.borrowed_local = access.expires
    }
    if t.recording_body && (pinned t tree value access.origin || contains t tree operand.a links) then {
      result.origin = Component
      result.pins = 0xffffffff
    }
    return operand.a, result
  }
  if operand.kind == types.View || operand.kind == types.Slice then return types.intern t types.Array operand.a 0, Access { loan = (if contains t tree operand.a Roots then stored_loan t tree value access else 0), origin = Component, expires = true, temporary = true }
  types.detail t 8 "copy needs a reference, view or slice" 0 0 value
  return 0, temporary
}

-- A parameter call has a signature but no independently named body.
-- The caller keeps the written block and its captures.
-- A function-typed parameter of an uncalled literal has a
-- signature to check but no block bound to it.
-- A callback can return a capture instead of an argument.
-- Its own binding is the root visible to the caller.
fn local_call t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, scope view Local, facts slice Narrowing = {
  let index = local_slot tree scope tree.nodes[int n.a]
  let ty = if index < 0 then u32 0 else refined tree facts n.a scope[index].ty
  if index < 0 || (outer t ty).kind != types.Function then {
    types.detail t 8 "expected a function parameter" tree.nodes[int n.a].token 0 0
    return
  }
  if ty != scope[index].ty || scope[index].binding != BlockParam && scope[index].target == 0 then {
    types.reject t 15 "a function-typed value has no block to call"
    return
  }
  scope[index].unused = 0
  frame.local_call = true
  if scope[index].binding == BlockParam then {
    frame.fields = unnamed t (u32 scope[index].target)
    frame.subject = t.items[int frame.fields].a
  } else frame.call.vertex = u32 scope[index].target
  frame.call.signature = unnamed t scope[index].ty
  if t.recording_body then {
    let borrowed, _ = result_loans t tree frame.call.signature
    if borrowed then frame.block_loan = loan t { root_name = tree.nodes[int n.a].token, local = u16 (index + 1) }
  }
  frame.arg = n.b
  frame.param = t.items[int frame.call.signature].a
  if types.count t frame.param != boot.count tree frame.arg then types.detail t 9 "wrong number of arguments" tree.nodes[int n.a].token (types.count t frame.param) (boot.count tree frame.arg)
}

-- A callback borrows tuple parts by its declaration, before
-- substitution of variables inferred at this particular call.
fn block_result t ref types.Table, param u32 -> u32 = result t (unnamed t t.items[int param].a)

-- The value is copied before store evaluates its destination.
-- Keep the check next to that argument when uses are reordered.
-- A reference borrows the part. A value parameter declared
-- with direct links is pinned on entry. Both still reject
-- an argument that was already pinned before the call.
-- A generic parameter has no layout at the declaration.
-- A synchronous call can pin this parameter in place.
-- The first such part copied to a cell fails at transfer,
-- after evaluating every argument.
-- The mapped view borrows the handle even though the
-- formal parameter is a capability taken by value.
-- A callee's fields are those of its parameter's type. An argument
-- of another type than the binding it is in, in a field not known
-- here, is left to placement. So is a view, whose elements are the
-- parameter's type. A record passed by value lends what its fields
-- refer to until the call returns.
fn accept_argument t ref types.Table, tree ref types.Source, frame ref Frame, value u32, access Access, locals slice Local = {
  let item = t.items[int frame.param]
  if frame.callbacks then {
    let output = block_result t frame.param
    var returned = access
    returned.place = false
    if t.items[int output].kind != types.Unit then {
      if !argument t frame.call output value returned then types.mismatch t "wrong block result" (subst t frame.call output) value
      let given = subst t frame.call output
      leaves_block t tree value given access t.scope
      stored_use t tree value given access 0 0 0 5
    }
  } else {
    if frame.atomic && frame.subject == 0 && t.items[int item.a].kind == types.Variable then frame.subject = value
    t.conflict = false
    if t.items[int value].kind == types.Unit || !argument t frame.call item.a value access then {
      if t.conflict then types.reject t 11 "incompatible argument" else {
        types.mismatch t "incompatible argument" (subst t frame.call item.a) value
        if t.items[int value].kind != types.Unit && frame.call.arity != 0 && (frame.expected == 0 || t.items[int frame.expected].kind == types.Unit) then {
          let output = result t frame.call.signature
          if t.items[int output].variable && types.collect t then types.detail t 11 "unbound type variable" tree.nodes[int tree.nodes[int frame.node].a].token 0 output
        }
      }
      return
    }
    let call = tree.nodes[int frame.node]
    if t.recording_body && call.kind == parse.Prefix && call.flags == 1 && t.items[int value].kind != types.Never && (borrows t (subst t frame.call item.a) || contains t tree value Roots) then {
      let source = held_loan t tree value (subst t frame.call item.a) access
      let site = loan t { source = source, to_coroutine = true, stored = true, statement = t.statement }
      if source != 0 then push t.uses (use_site site value LoanCheck)
    }
    if frame.mapping && frame.param == t.items[int frame.call.signature].a then {
      frame.access.loan = stored_loan t tree value access
      if access.loan != 0 && t.loans[int access.loan - 1].temporary_base then frame.access.loan = loan t { local = PARTIAL, last_temp = u32 t.loans.len + 1 }
    } else if t.recording_body && (access.expires || access.loan != 0 || access.root == STATIC) && borrows t (subst t frame.call item.a) then {
      let index = types.count t t.items[int frame.call.signature].a - types.count t frame.param
      var input = local_loan t tree value access
      input.prior = frame.access.loan
      let made = access.temporary && !contains t tree value Mapping
      input.source = if !borrows t value && access.loan != 0 && (made || t.loans[int access.loan - 1].given) then 0 else access.loan
      input.static_data = access.root == STATIC
      input.argument = byte index
      var formal = outer t (subst t frame.call item.a)
      while formal.kind == types.Optional { formal = outer t formal.a }
      input.token = frame.arg
      if formal.kind == types.Ref || formal.kind == types.View then {
        let ty = (outer t formal.a).kind
        let trimmed = frame.local_call && (contains t tree formal.a VariableSize || contains t tree formal.a Mapping)
        if trimmed || ty == types.Buffer || ty == types.Bound || ty == types.Fixed || ty == types.Array || ty == types.Named || contains t tree formal.a Handles then {
          input.receiver = receiver tree tree.nodes[int frame.arg] access
          if input.receiver == 0 then {
            if access.loan != 0 then input.field = t.loans[int access.loan - 1].field
            if access.loan == 0 || input.field != 0 then input.receiver = borrow_root t value access & PARTIAL - 1
          }
          let base = reference_base t tree locals tree.nodes[int frame.arg]
          if base != 0 then input.receiver = base
          if input.receiver == 0 && access.root != 0 then input.receiver = access.root & PARTIAL - 1
          let apart = base == 0 && input.field == 0 && access.loan != 0 && input.receiver != 0 && int input.receiver <= locals.len
          if apart && (formal.kind == types.View || !same_type (outer t formal.a) (pointee t locals[int input.receiver - 1].ty)) then input.receiver = 0
          input.shrink_root = access.loan
          if frame.local_call then input.writable = trimmed
        }
      }
      frame.held = loan t { source = input.source, local = input.local, live = frame.held, token = frame.node, argument = input.argument }
      input.held = frame.held
      frame.access.loan = loan t input
    } else if t.recording_body && access.loan != 0 && contains t tree (subst t frame.call item.a) Roots then {
      let index = types.count t t.items[int frame.call.signature].a - types.count t frame.param
      frame.held = loan t { source = access.loan, live = frame.held, token = frame.node, argument = byte index }
    }
    if frame.call.first_use != 0 then {
      let next = join_use t value (int frame.call.first_use - 1)
      frame.call.first_use = u32 (next + 1)
    }
    if frame.local_call && frame.subject != 0 then {
      let formal = t.items[int frame.subject]
      if !borrows t formal.a then { let _ = reserve_value t value t.uses.len }
      frame.subject = formal.b
    }
    if frame.send && item.b == 0 then {
      let _ = reserve_value t value t.uses.len
      let message = frame.call.bindings[0]
      if message != value && (outer t message).kind == types.Optional then {
        let _ = reserve_value t message t.uses.len
      }
    }
    let site = tree.nodes[int frame.node]
    if (frame.send || frame.serialize) && item.b == 0 then {
      copy_use t value 0 access frame.arg (if frame.send then 2 else 0)
    } else if t.recording_body && (frame.local_call || frame.call.first_use != 0) then {
      let part = access.part && !reference t item.a && contains t tree value AnyLinks
      if pinned t tree value access.origin || part && !contains t tree item.a DirectLinks then {
        copy_use t value item.a access frame.arg 0
      } else if access.linked != 0 then {
        if !borrows t (subst t frame.call item.a) then link_use t value access frame.arg 0
      } else if part && site.kind == parse.Prefix && site.flags == 2 && frame.payload_part == 0 then {
        frame.payload_part = value
      }
    }
    if frame.raw_send then {
      if frame.arg == tree.nodes[int frame.node].b then frame.use_start = u32 t.uses.len else if item.b != 0 then frame.use_split = u32 t.uses.len else if tree.nodes[int frame.arg].next == 0 then check_gift t tree frame.arg value
    } else if frame.bytes_last then {
      frame.use_split = u32 t.uses.len
      frame.bytes_last = false
    }
  }
  frame.param = item.b
  frame.arg = tree.nodes[int frame.arg].next
}

-- A literal captures the environment where it appears. If recursion
-- brings us back to this literal under a deeper environment, close
-- that edge without merging the other arguments at the same call.
fn block_vertex q ref Queue, graph ref buffer Vertex, t ref types.Table, site u32, caller u32 -> u32 = {
  let bucket_index = int site % BUCKETS
  var id = u32 q.literals[bucket_index]
  var seen = false
  while id != 0 {
    let v = graph[int id - 1]
    if v.site == site then {
      if u32 v.parent == caller then return id
      seen = true
    }
    id = u32 v.next
  }
  if seen then {
    id = caller
    while id != 0 {
      let v = graph[int id - 1]
      if v.site != 0 then {
        if v.site == site then return id
        id = u32 v.parent
      } else {
        let blocks = q.functions[int v.parent - 1].blocks
        if blocks[0] == 0 then break
        for block in blocks {
          if block != 0 && graph[int block - 1].site == site then return u32 block
        }
        id = u32 graph[int blocks[0] - 1].parent
      }
    }
  }
  id = vertex q t
  if id == 0 then return 0
  while graph.len < int id - 1 { push graph Vertex { } }
  push graph Vertex { site = site, parent = u16 caller, next = q.literals[bucket_index] }
  q.literals[bucket_index] = u16 id
  id
}

-- Check values first. A later argument can bind a type needed by
-- an earlier block.
-- A literal precedes the calls in its body even if never
-- invoked. Record creation without a caller or a code edge.
-- The block binds its declared parameters. A read of a
-- parameter in the body uses its specialized layout.
fn next_argument q ref Queue, graph ref buffer Vertex, t ref types.Table, tree ref types.Source, edges ref buffer Call, frame ref Frame, n parse.Node, start bool -> u32 = {
  if frame.callbacks && t.check_only && t.recording_body then {
    push t.uses Use { kind = LeaveBlock, token = frame.caller }
  }
  loop {
    if frame.param == 0 != (frame.arg == 0) then {
      types.reject t 9 "wrong number of arguments"
      return 0
    }
    if frame.param == 0 then {
      if frame.callbacks then q.active = frame.caller
      if frame.heads == 0 || frame.callbacks then return 0
      frame.caller = q.active
      frame.heads = 0
      frame.callbacks = true
      frame.param = t.items[int frame.call.signature].a
      frame.arg = if start then (resolve.invocation tree.nodes n).b else n.b
    }
    let item = t.items[int frame.param]
    let block = (outer t item.a).kind == types.Function
    if block == frame.callbacks then {
      let arg = tree.nodes[int frame.arg]
      let wanted = subst t frame.call item.a
      if !block then {
        if arg.kind == parse.Block && !frame.explicit then types.detail t 8 "expected a value argument" 0 0 wanted
        return wanted
      }
      if arg.kind != parse.Block then types.mismatch t "expected a block argument" 0 item.a
      if frame.local_call then types.fail t "a block cannot take another block"
      if frame.heads == 4 then types.reject t 4 "more than 4 block parameters"
      if t.error.len != 0 then return 0
      let prior = q.count
      q.active = block_vertex q graph t frame.arg frame.caller
      if q.count != prior then push edges Call { node = (if q.check_only then frame.arg else 0), destination = u16 q.active, before = t.read_cursor }
      if t.check_only && t.recording_body then push t.uses Use { kind = EnterBlock, ty = u16 wanted, token = q.active, ordinal = frame.arg }
      frame.call.blocks[frame.heads] = u16 q.active
      frame.heads = frame.heads + 1
      if t.recording_body then {
        var list = (outer t item.a).a
        while list != 0 {
          let part = t.items[int list]
          push t.uses (use_site t.statement part.a Layout)
          list = part.b
        }
      }
      frame.fields = (outer t wanted).a
      if t.items[int frame.fields].variable then types.reject t 11 "unknown block parameter type"
      frame.subject = result t (unnamed t wanted)
      return frame.subject
    }
    if block then {
      if start then {
        if n.flags == 1 then types.reject t 21 "a block -> the coroutine" else if t.items[int (result t frame.call.signature)].kind == types.Unit then types.reject t 8 "spawn cell starts a function with no block parameter"
        let _ = types.collect t
      }
      frame.heads = frame.heads + 1
    }
    frame.arg = tree.nodes[int frame.arg].next
    frame.param = item.b
  }
}

-- Each formal or tuple item starts at layout depth zero.
-- Reserve them before evaluating even the first operand.
fn reserve_items t ref types.Table, sig u32, first int = {
  if !t.recording_body then return
  var cursor = first
  let tuple = t.items[int sig].kind == types.Tuple
  var list = t.items[int sig].a
  while list != 0 {
    let item = t.items[int list]
    cursor = if tuple then layout_use t item.a cursor Layout else reserve_value t item.a cursor
    list = item.b
  }
}

-- An arm that binds a handle takes it out of the value matched on, which
-- is then gone on every path.
fn arms_take t ref types.Table, tree ref types.Source, first u32, value u32 -> bool = {
  var subject = outer t value
  if reference t value || !contains t tree value Handles then return false
  if subject.kind == types.Packed then subject = outer t subject.a
  var id = first
  while id != 0 {
    let arm = tree.nodes[int id]
    id = arm.next
    if arm.a == 0 then continue
    if subject.kind != types.Named then return true
    let body = tree.nodes[int tree.nodes[int subject.a].a]
    var variant = body.a
    while variant != 0 && tree.nodes[int variant].token + 1 != tree.refs[int tree.nodes[int arm.c].token] {
      variant = tree.nodes[int variant].next
    }
    if variant == 0 then continue
    var field = tree.nodes[int variant].a
    while field != 0 {
      let f = tree.nodes[int field]
      if contains t tree (field_type t tree f subject.b) Handles then return true
      field = f.next
    }
  }
  false
}

type Consumption = enum#byte Read#0 | Move#1 | Discard#2

-- The destination may supply storage, take ownership or both.
-- A call without storage needs its result before its operands.
-- A move through try takes the option after the operand completes.
-- An arm can acquire its option only at the join. Only unwrap
-- known options here. The prefix checks the joined operand later.
-- A record owning slice bytes needs separate backing for the
-- option before try copies the payload into its destination.
-- Only a place can survive a match that binds nothing.
fn destination t ref types.Table, tree ref types.Source, stack slice Frame, node u32, value u32, global_init bool, result_type u32 -> bool, Consumption = {
  var implied = value
  var child = node
  var depth = stack.len
  var wrapped = false
  while depth != 0 {
    depth = depth - 1
    let parent = tree.nodes[int stack[depth].node]
    match parent.kind {
      parse.Let => return wrapped || tree.nodes[int parent.a].next == 0, Move
      parse.Return => return wrapped, Move
      parse.Assign => return wrapped || parent.b == child && (outer t stack[depth].param).kind != types.Slice, if parent.b == child then Move else Read
      parse.Multi => { }
      parse.Block => if tree.nodes[int child].next != 0 then return wrapped, Discard
      parse.If | parse.IfLet | parse.Match => {
        if child == parent.a then {
          if parent.kind == parse.Match then {
            let subject = matched_place tree child
            if subject.kind != parse.Name && subject.kind != parse.Field && subject.kind != parse.Index then return wrapped, Move
            if arms_take t tree parent.b implied then return wrapped, Move
          }
          return wrapped, if parent.kind == parse.IfLet then Move else Read
        }
        if parent.kind != parse.Match && parent.c == 0 then return wrapped, Discard
      }
      parse.Loop | parse.For | parse.While => return wrapped, if child == parent.b || parent.kind == parse.Loop then Discard else Read
      parse.Select => {
        let arm = tree.nodes[int stack[depth].arg]
        if arm.c != child then return wrapped, if arm.b == child then Move else Read
      }
      parse.Prefix => {
        if parent.flags == 3 then return wrapped, if stack[depth].param != 0 then Move else Read
        if parent.flags == 1 || parent.flags == 2 then return wrapped, if !borrows t t.items[int stack[depth].param].a then Move else Read
        if tree.input.tokens[int parent.token].kind != lex.Try then return wrapped, Read
        let operand = outer t implied
        if operand.kind == types.Optional then {
          implied = operand.a
          if (outer t implied).kind == types.Named && contains t tree implied InlineSlice then {
            let arg = tree.nodes[int parent.a]
            let part = depth != 0 && tree.nodes[int stack[depth - 1].node].kind == parse.Field
            if part && named_part tree parent.a then return wrapped, Read
            if arg.kind != parse.Await && !(arg.kind == parse.Call && tree.refs[int tree.nodes[int arg.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int arg.a]) "recv") then return wrapped, Move
          }
        }
      }
      parse.Construct => {
        let field = outer t stack[depth].expected
        let kind = if field.kind == types.Variable then (outer t implied).kind else field.kind
        return wrapped || kind != types.Slice, Move
      }
      parse.Call => {
        if stack[depth].callbacks then return wrapped, if t.items[int stack[depth].subject].kind == types.Unit then Discard else Move
        let head = tree.nodes[int parent.a]
        if head.kind != parse.Name || tree.refs[int head.token] != 0 then {
          let param = if stack[depth].local_call && stack[depth].subject != 0 then stack[depth].subject else stack[depth].param
          if stack[depth].device then {
            if stack[depth].send then return wrapped, if child == parent.b then Read else Move
            let d = tree.definitions[int stack[depth].call.member]
            let name = tree.input.source[d.name..d.end]
            if !belongs name "std.mailbox." && !belongs name "std.replica." && !belongs name "std.kvts." then return wrapped, Read
          }
          let moved = param != 0 && !borrows t t.items[int param].a
          return wrapped, if moved then Move else Read
        }
        let name = types.spelling tree head
        if lex.same name "Some" then wrapped = true else {
          if child == parent.b && (lex.same name "recordmount" || lex.same name "recordmap") then return wrapped, Move
          if lex.same name "push" && child != parent.b then return wrapped || (outer t stack[depth].param).kind != types.Slice, Move
          return wrapped, if lex.same name "send" && child != parent.b || lex.same name "sendraw" && tree.nodes[int child].next == 0 then Move else Read
        }
      }
      _ => return wrapped, Read
    }
    child = stack[depth].node
  }
  return wrapped || global_init, if global_init || t.items[int result_type].kind != types.Unit then Move else Discard
}

-- A definition can lend a handle but cannot give up its slot.
-- Defer the diagnostic until placement, before the result of
-- a surrounding choice joins its possible roots.
fn global_use t ref types.Table, tree ref types.Source, stack slice Frame, node u32, value u32, global_init bool, result_type u32 = {
  if !t.recording_body then return
  let _, usage = destination t tree stack node value global_init result_type
  if usage == Move then push t.uses Use { t.statement, u16 value, GlobalMove, false, tree.nodes[int node].token, 0, 0 }
}

fn place_output t ref types.Table, tree ref types.Source, stack slice Frame, frame ref Frame, value u32, global_init bool, result_type u32 = {
  if !t.recording_body || t.error.len != 0 then return
  let sink, usage = destination t tree stack frame.node value global_init result_type
  match tree.nodes[int frame.node].kind {
    parse.Prefix => if usage == Move then { let _ = reserve_value t value t.uses.len }
    parse.Block => if usage != Discard || !reference t value then {
      let _ = reserve_value t value t.uses.len
    }
    _ => if !sink then { let _ = reserve_value t value (int frame.use_start) }
  }
}

-- The field or element that an argument refers to, or 0. A message
-- names it as it is written.
fn part_of tree ref types.Source, argument u32 -> u32 = {
  var id = argument
  while tree.nodes[int id].kind == parse.Prefix && tree.input.tokens[int tree.nodes[int id].token].kind == lex.Ref {
    id = tree.nodes[int id].a
  }
  let kind = tree.nodes[int id].kind
  if kind == parse.Field || kind == parse.Index then id else 0
}

-- Inside a literal, its own callback parameter has no bound
-- vertex. Its declared pattern determines argument storage.
-- A load or store evaluates the offset and values before
-- the bytes. A raw send evaluates the channel, gift, then bytes.
-- A call with no borrowing arguments can still return static data.
-- Joining the returned arguments happens at the call, even
-- when a following projection throws away the borrow.
-- A block may shrink what it is passed by reference if that
-- grows or holds a mapping. This function shrinks it for its
-- caller, whatever the block does. Other arguments stay live
-- in either order. Its result borrows the
-- block binding, independently of these argument checks.
fn finish_call q ref Queue, t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, start bool, edges ref buffer Call, locals view Local -> u32 = {
  if frame.expected != 0 && (outer t frame.expected).kind != types.Unit then {
    let output = result t frame.call.signature
    let known = subst t frame.call output
    if t.items[int known].variable then { let _ = unify t frame.call output frame.expected }
  }
  let sig = subst t frame.call frame.call.signature
  var value = result t sig
  if t.items[int value].variable then {
    types.detail t 11 "unbound type variable" tree.nodes[int n.a].token 0 value
    return 0
  }
  frame.call.signature = sig
  for i in 0..frame.call.arity {
    if frame.call.bindings[i] == 0 then {
      types.detail t 11 "unbound type variable" 0 (types.intern t types.Variable (u32 i) 0) 0
      return 0
    }
  }
  if frame.atomic && frame.subject != 0 && fold.maximum (outer t frame.subject).kind == 0 then {
    types.detail t 8 "atomic operation takes an integer" frame.call.member 0 frame.subject
    return 0
  }
  value_first t frame.use_start frame.use_split
  if frame.explicit then { let _ = join_use t value t.uses.len }
  if frame.local_call then {
    var arg = frame.access.loan
    while arg != 0 {
      let input = t.loans[int arg - 1]
      if input.shrink_root != 0 && input.writable then {
        let site = loan t { source = input.shrink_root, checked_place = input.token, statement = t.statement }
        push t.uses (use_site site value LoanCheck)
        let apart = input.receiver == 0 || input.source != 0 && t.loans[int input.source - 1].far
        let before = t.uses.len
        if !apart then shrink t tree locals (int input.receiver) 0 0 frame.held input.held input.field else late_shrink t tree locals input.shrink_root ABSENT 0 0 frame.held input.held input.root_name
        if t.uses.len != before then t.uses[before].ordinal = part_of tree input.token
        if q.has_globals then global_shrink t tree locals input.shrink_root 0 0 frame.held input.held input.receiver false
      }
      arg = input.prior
    }
    frame.access.loan = frame.block_loan
    if borrows t value then frame.access.loan = loan t { source = frame.access.loan, block_result = tree.nodes[int n.a].token }
    reserve_items t (if frame.fields == 0 then sig else frame.fields) (int frame.use_start)
    name_callee t frame frame.call.vertex
    if frame.call.vertex != 0 then {
      let _ = join_use t value t.uses.len
      suspension q t tree locals frame.call.vertex frame.held frame.node
      connect q t edges 0 0 frame.call.vertex
    }
  } else if start || !frame.device && tree.refs[int tree.nodes[int n.a].token] != 0 then {
    if frame.call.first_use != 0 then {
      let cursor = join_use t value (int frame.call.first_use - 1)
      if !start then reserve_items t sig cursor
    }
    frame.call.first_use = 0
    let target = call q t edges frame.node frame.call
    if !start && target != 0 then {
      name_callee t frame q.functions[int target - 1].vertex
      suspension q t tree locals q.functions[int target - 1].vertex frame.held frame.node
    }
    if !start && target != 0 && q.has_globals then {
      global_shrink t tree locals 0 (u16 target) 0 frame.held 0 0 false
      if t.recording_body then t.loans[t.loans.len - 1].operation = frame.node
    }
    var stored = false
    if t.recording_body then {
      let borrowed, aggregate = result_loans t tree sig
      if frame.access.loan == 0 && borrowed then frame.access.loan = loan t { }
      stored = aggregate
    }
    var arg = frame.access.loan
    if arg != 0 then {
      t.loans[int arg - 1].complete = true
      t.loans[int arg - 1].writable = writable_result t tree value
      if stored || t.loans[int arg - 1].prior != 0 then {
        let site = loan t { source = arg, statement = t.statement, joining = true, stored = stored, caller_name = frame.call.member + 1 }
        push t.uses (use_site site value LoanCheck)
      }
    }
    while arg != 0 {
      t.loans[int arg - 1].callee = u16 target
      let input = t.loans[int arg - 1]
      if !start && target != 0 then {
        if input.shrink_root != 0 then {
          let site = loan t { source = input.shrink_root, checked_place = input.token, when_called = u16 target, argument = input.argument, statement = t.statement }
          push t.uses (use_site site value LoanCheck)
        }
        let before = t.uses.len
        if input.receiver != 0 && int input.receiver <= locals.len && (input.source == 0 || !t.loans[int input.source - 1].far) then {
          shrink t tree locals (int input.receiver) (u16 target) input.argument frame.held input.held input.field
        } else if input.shrink_root != 0 then {
          late_shrink t tree locals input.shrink_root ABSENT (u16 target) input.argument frame.held input.held input.root_name
        }
        if t.uses.len != before then {
          let site = ref t.uses[before]
          site.ordinal = part_of tree input.token
          t.loans[int site.statement - 1].operation = frame.node
        }
      }
      if !start && target != 0 && q.has_globals && input.shrink_root != 0 then {
        global_shrink t tree locals input.shrink_root (u16 target) input.argument frame.held input.held input.receiver false
        if t.recording_body then {
          t.loans[t.loans.len - 1].operation = frame.node
          let site = ref t.uses[t.uses.len - 1]
          site.ordinal = part_of tree input.token
          if site.ordinal == 0 && input.receiver != 0 then site.token = locals[int input.receiver - 1].token
        }
      }
      arg = input.prior
    }
  } else if t.recording_body && !frame.device && frame.call.arity == 1 then {
    let word = types.spelling tree tree.nodes[int n.a]
    if lex.same word "send" || lex.same word "recv" then {
      let _ = join_use t frame.call.bindings[0] t.uses.len
    } else if frame.serialize then {
      let kind = if lex.same word "store" then Stored else Encoded
      push t.uses (use_site t.statement frame.call.bindings[0] kind)
    }
  }
  if start then {
    if n.flags == 1 then value = types.intern t types.Task value 0 else {
      if t.items[int value].kind != types.Unit then {
        t.actual = value
        types.reject t 8 "spawn cell starts a function with no result"
      }
      if t.recording_body then {
        if frame.payload_part != 0 then copy_use t frame.payload_part 0 { part = true } tree.nodes[int n.a].b 0
        var param = t.items[int sig].a
        while param != 0 {
          let item = t.items[int param]
          push t.uses (use_site t.statement item.a Spawned)
          param = item.b
        }
      }
      value = types.intern t types.Optional (types.intern t types.Cell 0 0) 0
    }
  }
  value
}

-- A parameter outlives no block. One of a type variable is a value that the
-- block's caller got from its own. So what it reaches outlives the block, but
-- no place outside: its rank is between theirs. What is read out of its
-- fields is in the parameter all the same. The parameters' scope is within.
fn block_parameters t ref types.Table, tree ref types.Source, scope view Local, count int, narrowed int, node u32, parent ref Frame, within u32 -> int = {
  let n = tree.nodes[int node]
  let params = parent.fields
  var declared = (outer t t.items[int parent.param].a).a
  let implicit = n.a == 0 && params != 0 && t.items[int params].b == 0
  if !implicit && boot.count tree n.a != types.count t params then {
    types.detail t 9 "wrong number of block parameters" 0 (types.count t params) (boot.count tree n.a)
    return count
  }
  var name = n.a
  var list = params
  var end = count
  while list != 0 && t.error.len == 0 {
    let item = t.items[int list]
    let token = if implicit then n.token else tree.nodes[int name].token
    scope[end] = declare t tree scope[0..end] narrowed token item.a false
    scope[end].binding = BlockParam
    scope[end].node = if implicit then node else name
    let formal = t.items[int declared].a
    let own = borrows t formal || contains t tree formal Roots
    let holds = !borrows t item.a && contains t tree item.a Roots
    scope[end].scope = within
    if t.recording_body && (borrows t item.a || holds && !own) then scope[end].loan = loan t { root_name = token, local = u16 (end + 1), callback = true, given = !own, rank = 3 * within + (if own then u32 2 else 0) }
    scope[end].target = u16 t.items[int declared].a
    declared = t.items[int declared].b
    scope[end].origin = BoundValue
    end = end + 1
    if !implicit then name = tree.nodes[int name].next
    list = item.b
  }
  end
}

-- Plain returns target the innermost callback. A named return
-- always targets the function that wrote the block.
fn return_target t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, decl parse.Node, output u32, stack slice Frame -> u32 = {
  var i = stack.len
  while i != 0 && !stack[i - 1].callbacks { i = i - 1 }
  if n.b == 0 && i != 0 then {
    frame.mark = i
    return stack[i - 1].subject
  }
  if decl.kind != parse.Function then types.reject t 20 "return outside function" else if n.b != 0 then {
    if i == 0 then types.reject t 16 "return from outside a block" else if !lex.same (types.spelling tree tree.nodes[int n.b]) (types.spelling tree decl) then {
      t.subject = tree.nodes[int n.b].token
      types.reject t 16 "not the enclosing function"
    }
  }
  output
}

-- A reference can leave its function only if the referenced storage
-- survives it. Converting an array to a view also borrows its storage.
-- Keep pin diagnostics ahead of lifetime checks at the same return.
-- A call forwards its results as a unit. Lending one of its
-- owned parts borrows the temporary, even under option tags.
fn function_result t ref types.Table, tree ref types.Source, value u32, target u32, access Access = {
  copy_use t value target access 0 1
  if !t.recording_body || access.linked != 0 then return
  let held = if contains t tree value Roots then held_loan t tree value target access else access.loan
  if (held != 0 || access.root == STATIC) && (borrows t target || t.items[int target].kind == types.Tuple || contains t tree target Roots) then {
    let site = loan t { source = held, static_data = access.root == STATIC, statement = t.statement }
    push t.uses (use_site site value LoanCheck)
  }
  if t.items[int target].kind == types.Tuple && t.items[int value].kind == types.Tuple then {
    var dst = t.items[int target].a
    var src = t.items[int value].a
    while dst != 0 && src != 0 {
      if borrows t t.items[int dst].a && (access.expires || access.temporary && !borrows t t.items[int src].a) then {
        push t.uses Use { t.statement, u16 value, EscapingResult, false, access.token, 0, 0 }
        return
      }
      dst = t.items[int dst].b
      src = t.items[int src].b
    }
    return
  }
  if !access.expires then return
  let kind = payload_kind t target
  if kind == types.Ref || kind == types.View || reference t target then push t.uses Use { t.statement, u16 value, EscapingResult, false, access.token, 0, 0 }
}

fn call_access t ref types.Table, tree ref types.Source, value u32, inputs u32 -> Access = {
  if value == 0 then return Access { }
  if borrows t value then return Access { loan = inputs, temporary = !reference t value }
  if (outer t value).kind == types.Tuple then return Access { loan = inputs, temporary = true }
  Access { loan = (if inputs != 0 && contains t tree value Roots then inputs else 0), temporary = true, expires = true }
}

fn check_return t ref types.Table, tree ref types.Source, stack view Frame, frame ref Frame, value u32, access Access = {
  if frame.mark != 0 then {
    let target = ref stack[frame.mark - 1]
    let pattern = block_result t target.param
    var returned = access
    returned.place = false
    if !argument t target.call pattern value returned then types.mismatch t "wrong return type" pattern value
    target.subject = subst t target.call pattern
    leaves_block t tree value target.subject access (u32 frame.mark)
    stored_use t tree value target.subject access 0 0 0 5
  } else {
    lend t frame.param value access
    if !fits t frame.param value true then types.mismatch t "wrong return type" frame.param value
    function_result t tree value frame.param access
  }
}

-- Bounds are separate expressions. Restore the place of
-- the collection after checking both indices.
-- Only the innermost loop can acquire an exit.
-- A direct reference assignment infers its RHS before
-- deciding whether it retargets or writes through. Only
-- a supplied slice context makes a range read-only.
-- A view can make this element writable without giving
-- a later, read-only element a binding at its root.
fn global_zero t ref types.Table, tree ref types.Source, member u32, ty u32 = {
  if !has_zero t tree ty true && t.error.len == 0 then {
    t.member = member
    t.statement = 0
    t.actual = ty
    types.reject t 9 "global has no zero value"
    let _ = types.collect t
  }
}

-- Both ordinary values and named digest operands use this lookup.
-- Only a global or persistent name denotes storage.
fn named_value q ref Queue, t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, context u32, calls ref buffer u32, access ref Access -> u32 = {
  let slot = tree.refs[int n.token]
  if slot == 0 then {
    let word = types.spelling tree n
    if lex.same word "None" then {
      access.root = ABSENT
      let option = outer t context
      if option.kind != types.Optional then types.reject t 10 "None needs an optional context" else if wraps_copy t tree option.a then {
        access.expires = true
        access.temporary = true
      }
      return context
    }
    if resolve.builtin word then types.detail t 15 "a function is not a value" n.token 0 0 else types.detail t 7 "unresolved name" n.token 0 0
    return 0
  }
  let index = types.member tree.definitions (slot - 1)
  let data = tree.nodes[int tree.definitions[index].node]
  if data.kind == parse.Type && slot == data.token + 1 then {
    types.detail t 8 "a type is not a value" n.token 0 0
    return 0
  }
  if data.kind == parse.Function then {
    types.detail t 15 "a function is not a value" n.token 0 0
    return 0
  }
  if data.kind == parse.Global || data.kind == parse.Persist then {
    access.place = true
    access.persistent = data.kind == parse.Persist
    access.writable = true
    t.in_declaration = true
    let ty = field_type t tree data 0
    if t.values[index].mark == 0 then types.declared_at t ty index else t.in_declaration = false
    if data.kind == parse.Global && data.b == 0 then global_zero t tree (u32 index) ty
    if t.recording_body then {
      let shrinking = contains t tree ty VariableSize || contains t tree ty Mapping
      access.loan = loan t { definition = u32 index + 1, shrinking = shrinking, root_name = data.token }
    }
    return ty
  }
  if data.kind == parse.Constant && !byte_constant tree data then {
    if !lex.upper (types.spelling tree data)[0] then types.detail t 8 "a unit must follow a number" n.token 0 0
    return field_type t tree data 0
  }
  if byte_constant tree data then {
    if !lex.upper (types.spelling tree data)[0] then types.reject t 8 "expected a string constant"
    access.root = STATIC
    return string_type t tree data
  }
  construct t tree frame n context
  constructed q t tree frame calls
}

-- A bare expression has no enclosing block to place its result.
fn check_result t ref types.Table, tree ref types.Source, decl parse.Node, completed u32, expected u32, value u32, access Access = {
  var actual = access
  lend t expected value actual
  if decl.kind == parse.Constant && (outer t expected).kind == types.Slice && fits t expected value true then {
    types.reject t 10 "a string constant needs a string literal"
    return
  }
  if decl.kind == parse.Function then {
    if tree.nodes[int completed].kind != parse.Block && t.items[int expected].kind != types.Unit then {
      let _ = reserve_value t value t.uses.len
    }
    let _ = join_use t expected t.uses.len
    if t.items[int expected].kind != types.Unit then function_result t tree value expected access
  } else if decl.kind == parse.Global && (outer t expected).kind != types.Slice then {
    stored_use t tree value expected access decl.token 0 tree.definitions[int t.member].node 0
    if !reference t expected && contains t tree expected Roots then stored_in t expected (held_loan t tree value expected access) decl.token 0 0 0
    if reference t expected then {
      let _ = close_loan t expected (stored_loan t tree value access) 0 false 0
    }
  }
  if t.items[int value].kind == types.Never then return
  if t.items[int expected].kind == types.Unit then {
    if tree.nodes[int completed].kind != parse.Block then discard t tree value
  } else if !fits t expected value true then {
    if decl.kind == parse.Constant then types.mismatch t "incompatible constant initializer" expected value else types.mismatch t "wrong function result" expected value
  } else if decl.kind == parse.Constant then {
    let ty = outer t expected
    if ty.kind == types.Named && tree.nodes[int tree.nodes[int ty.a].a].kind == parse.Record && tree.nodes[int completed].kind != parse.Construct then types.reject t 10 "a constant of a rec is a construction of it"
    if ty.kind == types.Slice && tree.nodes[int completed].kind != parse.String && tree.nodes[int completed].kind != parse.Blob then types.reject t 10 "a string constant is a string literal"
  }
}

-- These expressions join their result before an enclosing
-- assignment or push chooses the evaluation order of its operands.
fn join_result t ref types.Table, kind parse.Kind, value u32 = {
  match kind {
    parse.If | parse.IfLet | parse.Match | parse.Block | parse.Prefix | parse.Index | parse.Await => {
      let _ = join_use t value t.uses.len
    }
    _ => { }
  }
}

-- Keep projected parts separate from already pinned values until
-- every arm has contributed its type. A return borrows according
-- to the declared result, even if it is generic. Inside any other
-- expression the joined tuple itself supplies the destinations.
fn tuple_pins t ref types.Table, tree ref types.Source, stack slice Frame, node u32, output u32, value u32, access ref Access = {
  var target = output
  if stack.len != 0 then {
    let f = stack[stack.len - 1]
    let parent = tree.nodes[int f.node]
    if f.callbacks then target = block_result t f.param else if parent.kind == parse.Return then {
      target = if f.mark == 0 then f.param else block_result t stack[f.mark - 1].param
    } else {
      match parent.kind {
        parse.Block => if tree.nodes[int node].next == 0 then return
        parse.If | parse.IfLet | parse.Match => if parent.a != node then return
        parse.Select => if tree.nodes[int f.arg].c == node then return
        _ => { }
      }
      target = value
    }
  }
  let result = t.items[int target]
  var list = if result.kind == types.Tuple then result.a else u32 0
  var parts = access.parts
  var index = u32 0
  while parts != 0 {
    if parts & 1 != 0 && (list == 0 || !borrows t t.items[int list].a) then {
      access.origin = Component
      access.pins = access.pins | u32 1 << index
    }
    parts = parts >> 1
    list = t.items[int list].b
    index = index + 1
  }
  access.parts = 0
}

-- The type checker passes each tuple part its own expected type.
-- Placement keeps the enclosing result list through tuples and
-- their branches (roots.c xwalk). Each nested tuple restarts it.
fn tuple_layout t ref types.Table, tree ref types.Source, stack slice Frame, own u32 -> u32 = {
  var depth = stack.len
  while depth != 0 {
    depth = depth - 1
    let parent = stack[depth]
    let kind = tree.nodes[int parent.node].kind
    if parent.callbacks || kind == parse.Return && parent.mark != 0 then {
      let call = if parent.callbacks then parent.param else stack[parent.mark - 1].param
      let declared = t.items[int (block_result t call)]
      return if declared.kind == types.Tuple then declared.a else u32 0
    }
    match kind {
      parse.Multi => return parent.fields
      parse.Block | parse.If | parse.IfLet | parse.Match | parse.Select => { }
      _ => break
    }
  }
  own
}

-- Keep one pin per result until the matching let. A nested
-- tuple can pin its containing result, never a sibling at the
-- same position. The whole tuple carries any of its pins.
-- A string literal beside a read-only result adds no alternative
-- root. Decide only once every member of the tuple is known.
-- A call can also supply static data during placement. Mark the
-- tuple joins, leaving each input loan available for other uses.
-- Tuple results share a borrow lifetime, but each pin belongs
-- to just one result. A copied scalar does not lend its place.
-- StackResult follows tuple parts too. A fixed header can
-- point to a result stored on the data stack.
-- A fixed, unrooted value needs its destination before
-- evaluation. A borrowed or sized value supplies storage.
-- All actual layouts precede the operands and their conversions.
fn tuple_item t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, values ref buffer u32, used int, value u32, access ref Access -> int, u32 = {
  let target = t.items[int frame.param].a
  lend t target value (copy access)
  let index = used - frame.mark
  var item = value
  if n.kind == parse.Multi then {
    let layout = t.items[int frame.expected].a
    frame.expected = t.items[int frame.expected].b
    if t.recording_body && layout != 0 && layout != value then {
      let supplies = contains t tree value StackResult
      let _ = layout_use t layout (if supplies then t.uses.len else int frame.use_split) Layout
    }
    frame.use_split = u32 t.uses.len
    if index == 0 then frame.access.root = ABSENT
    if access.expires && contains t tree value VariableSize then frame.access.local_array = true
    if reference t value || borrows t target && !borrows t value then {
      if access.expires then {
        frame.access.expires = true
        if frame.access.token == 0 then frame.access.token = access.token
      }
      if access.temporary then frame.access.temporary = true
    } else if access.borrowed_local || !access.temporary && access.expires && contains t tree value Roots then frame.access.expires = true
    if t.recording_body then frame.access.linked = join_link t value frame.access.linked access.linked
    let root = result_root t tree value (copy access)
    if access.loan == 0 && access.expires && (borrows t value || borrows t target) then access.loan = stored_loan t tree value (copy access) else if contains t tree value Roots then access.loan = held_loan t tree value target (copy access)
    if access.loan != 0 && (borrows t value || borrows t target || contains t tree value Roots) || t.recording_body && root == STATIC then {
      frame.access.loan = loan t { prior = frame.access.loan, source = access.loan, static_data = root == STATIC }
      if access.loan != 0 then frame.held = loan t { live = frame.held, source = access.loan }
    }
    if root == STATIC then frame.static_data = true else frame.access.root = join_root frame.access.root root
    if t.recording_body && pinned t tree value access.origin then {
      frame.access.origin = Component
      frame.access.pins = frame.access.pins | u32 1 << u32 index
    } else if t.recording_body && access.part && pinned t tree value Component then {
      frame.access.parts = frame.access.parts | u32 1 << u32 index
    }
  } else {
    if index == 32 then {
      types.reject t 4 "await of more than 32 tasks"
      return used, 0
    }
    let single = tree.nodes[int n.a].next == 0
    item = awaited t tree frame.arg single value
    if single then {
      frame.arg = 0
      access = call_access t tree item 0
      return used, item
    }
  }
  let end = save values used item
  frame.arg = tree.nodes[int frame.arg].next
  if frame.arg != 0 then {
    if n.kind == parse.Multi && index == 31 then types.fail t "more than 32 values"
    frame.param = t.items[int frame.param].b
    access = Access { }
    return end, 0
  }
  let items = values[frame.mark..end]
  let result = types.intern t types.Tuple (types.list_of t items) 0
  if n.kind == parse.Multi then reserve_items t result (int frame.use_start)
  if frame.static_data && frame.access.root == ABSENT then frame.access.root = STATIC
  if (frame.static_data || frame.access.loan != 0) && writable_result t tree result then {
    if frame.static_data && frame.access.root != STATIC then frame.access.root = join_root frame.access.root STATIC
    var id = frame.access.loan
    while id != 0 {
      t.loans[int id - 1].writable = true
      id = t.loans[int id - 1].prior
    }
  }
  var part = n.a
  for i in 0..items.len {
    let ty = items[i]
    if t.items[int ty].kind == types.Unit || t.items[int ty].kind == types.Never then {
      types.detail t 8 "tuple element has no value" part (u32 i + 1) (u32 items.len)
      let _ = types.collect t
    }
    part = tree.nodes[int part].next
  }
  access = frame.access
  frame.mark, result
}

-- Tagged parameters keep the caller's loan. A local
-- tagged value has storage of its own.
fn immutable t ref types.Table, access Access, element bool = {
  if access.readonly || access.token == 0 then types.reject t 14 "element is read-only" else types.detail t 14 (if element then "element is read-only" else "immutable binding") access.token 0 (if access.parameter then 1 else 0)
}

fn local_access t ref types.Table, local ref Local, at_slot int, inputs int, value u32, access ref Access -> Place = {
  if (outer t value).kind == types.Function then types.detail t 15 "a function is not a value" local.token 0 0
  local.unused = 0
  access.place = true
  access.token = local.token
  access.parameter = at_slot < inputs
  access.loan = local.loan
  access.scope = local.scope
  access.owner = local.ty
  access.origin = local.origin
  access.expires = if at_slot < inputs then !borrows t value else !reference t local.ty || local.expires
  access.storage = u16 (at_slot + 1)
  if local.binding != Var || access.origin == Component then access.storage = access.storage | PARTIAL
  if local.binding != BlockParam then access.root = local.target
  access.writable = local.binding == Var || reference t value
  if t.recording_body then {
    let target = placement.tracked t value (local.binding == BlockParam)
    if target != 0 then { let _ = layout_use t target t.uses.len Layout }
  }
  if local.binding == Var then Rooted else Immutable
}

-- Each hashed expression contributes at least one byte.
fn record_operand t ref types.Table, inferred view u32, arity int, node u32, value u32 = {
  if value == 0 then return
  let common = inferred[int node]
  if arity == 0 || common == 0 then inferred[int node] = value else if value != common then {
    if t.operands.len == hash.MAX_BYTES then types.fail t "too many specialized operands" else push t.operands Operand { node, value }
  }
}

-- A redundant ref keeps the original binding. A new ref
-- has only the root of its operand.
fn receiver tree ref types.Source, arg parse.Node, access Access -> u16 = {
  var name = arg
  while name.kind == parse.Prefix && tree.input.tokens[int name.token].kind == lex.Ref {
    name = tree.nodes[int name.a]
  }
  if name.kind != parse.Name || tree.refs[int name.token] <= 0x80000000 then return 0
  (if access.storage != 0 then access.storage else access.root) & PARTIAL - 1
}

-- A part reached through a local reference is lent by that
-- reference, which the callee's trim must not count as another.
fn reference_base t ref types.Table, tree ref types.Source, locals slice Local, arg parse.Node -> u16 = {
  var name = arg
  while name.kind == parse.Field || name.kind == parse.Index || name.kind == parse.Prefix && tree.input.tokens[int name.token].kind == lex.Ref {
    name = tree.nodes[int name.a]
  }
  let slot = if name.kind == parse.Name then local_slot tree locals name else -1
  if slot >= 0 && reference t locals[slot].ty then u16 (slot + 1) else 0
}

-- A trim through a part of a binding does not count that binding as
-- another borrow. ABSENT is a place that no local names.
fn binding_of tree ref types.Source, locals slice Local, place parse.Node -> u16 = {
  var base = place
  while base.kind == parse.Field || base.kind == parse.Index { base = tree.nodes[int base.a] }
  let slot = if base.kind == parse.Name then local_slot tree locals base else -1
  if slot < 0 then ABSENT else u16 (slot + 1)
}

-- Share the list of live references across calls in the same
-- scope. Zero means uncached. Popping a binding restores the
-- previous prefix without disturbing pending placement checks.
-- Like lang/roots.c shrunk_check, treat a later value holding a
-- reference as a possible borrower even after field replacement.
fn active_loans t ref types.Table, tree ref types.Source, locals view Local -> u32 = {
  var start = locals.len
  while start != 0 && locals[start - 1].active == 0 { start = start - 1 }
  var head = if start == 0 then u32 0 else locals[start - 1].active - 1
  for i in start..locals.len {
    let local = ref locals[i]
    if reference t local.ty then {
      if local.loan != 0 then head = loan t { token = local.token, source = local.loan, receiver = u16 (i + 1), live = head }
    } else if local.binding != BlockParam && contains t tree local.ty Roots then {
      head = loan t { token = local.token, holds_root = true, receiver = u16 (i + 1), live = head }
    }
    if local.kept != 0 then head = loan t { source = local.kept, live = head, by_address = true }
    local.active = head + 1
  }
  head
}

-- The innermost block being checked has a loan that counts the locals
-- outside it. The loans made in the block come after that one.
fn enter_block t ref types.Table, outer int = {
  if t.recording_body then t.block = loan t { source = t.block, receiver = u16 outer }
}

fn leave_block t ref types.Table = {
  if t.block != 0 then t.block = t.loans[int t.block - 1].source
}

-- A returned reference or a block can hide the global until
-- placement resolves its loan. A zero root requests the callee's
-- own effects instead of those through one parameter.
fn suspension q ref Queue, t ref types.Table, tree ref types.Source, locals view Local, vertex_id u32, held u32, own u32 = {
  if !q.has_globals || !t.recording_body then return
  let active = active_loans t tree locals
  if active != 0 || held != 0 then push t.uses Use { t.statement, u16 vertex_id, Suspension, false, active, held, u64 own | u64 t.block << 32 }
}

fn global_shrink t ref types.Table, tree ref types.Source, locals view Local, root u32, callee u16, argument byte, held u32, own u32, receiver u16, global_only bool = {
  if !t.recording_body then return
  let site = loan t { shrink = STATIC, shrink_root = root, global_only = global_only, callback = t.block != 0, receiver = receiver, statement = t.statement, when_called = callee, argument = argument, live = active_loans t tree locals, held = held, source = own }
  push t.uses Use { site, 0, LoanCheck, false, 0, 0, 0 }
}

-- Placement finds the root of a reference that a call returned.
-- A receiver exempts its own binding. ABSENT exempts none.
fn late_shrink t ref types.Table, tree ref types.Source, locals view Local, source u32, receiver u16, callee u16, argument byte, held u32, own u32, token u32 = {
  let live = active_loans t tree locals
  let site = loan t { shrink = PARTIAL, shrink_root = source, statement = t.statement, when_called = callee, argument = argument, receiver = receiver, live = live, held = held, source = own }
  push t.uses Use { site, 0, LoanCheck, false, token, 0, 0 }
}

-- The one parameter a loan is of. Zero is none or several.
fn parameter_root source Loan -> int = {
  for i in 0..32 { if source.sources == u32 1 << u32 i then return i + 1 }
  0
}

-- The binding of type ty that a reference which branches and blocks
-- gave is all of, by the first branch. Placement confirms the others.
-- No record holds its own type in place, so one of the same type in
-- the same binding is the same record. Each loan is of an earlier one.
fn whole_root t ref types.Table, locals view Local, source u32, ty types.Type -> int = {
  var id = source
  var item = t.loans[int id - 1]
  loop {
    if item.far || item.whole || item.undivided || item.field != 0 || item.callee != 0 || item.definition != 0 || item.static_data || item.block_result != 0 || item.callback then return 0
    id = if item.prior != 0 then item.prior else item.source
    if id == 0 then break
    item = t.loans[int id - 1]
  }
  let root = if item.sources != 0 then parameter_root item else int item.local
  if root == 0 || root > locals.len || !same_type (pointee t locals[root - 1].ty) ty then return 0
  root
}

fn same_type a types.Type, b types.Type -> bool = a.kind == b.kind && a.a == b.a

-- The receiver itself is exempt. Other live references and
-- earlier operands stay live through the call. Check only
-- after the callee's parameter effects are known.
-- A let reference to a field or element keeps the ordinal of the
-- top-level field it is in. Zero is the whole root. A callee's
-- fields are those of its parameter's type. A reference inside a
-- record, in a field not known here, is left to placement too.
-- A mutable reference can retarget anywhere within its root.
-- A reference returned by a call is left to placement. A trim that
-- gets no check here is left to the guard in infer.
-- A block's parameter is its own root. The call that runs the block
-- shrinks what the parameter refers to (finish_call).
fn shrink t ref types.Table, tree ref types.Source, locals view Local, slot int, callee u16, argument byte, held u32, own u32, field byte = {
  if !t.recording_body || slot == 0 || slot > locals.len then return
  var root = slot
  var part = field
  var wide = false
  var through = u32 0
  let binding = locals[slot - 1]
  let passed = binding.binding == BlockParam
  if !passed && !binding.parameter && (outer t binding.ty).kind == types.View && binding.loan != 0 then {
    var base = holds.root t binding.loan
    if base == 0 then base = parameter_root t.loans[int binding.loan - 1]
    if base > locals.len then return
    let owner = if base == 0 then types.Type { } else pointee t locals[base - 1].ty
    if part == 0 then part = t.loans[int binding.loan - 1].field
    let inside = part == 0 && !(sized owner.kind && owner.a == (outer t binding.ty).a)
    if base == 0 || inside then {
      late_shrink t tree locals binding.loan (u16 slot) callee argument held own binding.token
      return
    }
    if base < slot then root = base
    through = binding.loan
  } else if !passed && borrows t binding.ty then {
    root = int (binding.target & PARTIAL - 1)
    if root == 0 && binding.loan != 0 then {
      let source = t.loans[int binding.loan - 1]
      root = parameter_root source
      if root == 0 && source.sources == 0 && source.callback && !source.far then root = int source.local
    }
    if root == 0 && binding.loan != 0 && !binding.parameter then {
      late_shrink t tree locals binding.loan (u16 slot) callee argument held own binding.token
      let site = ref t.loans[t.loans.len - 1]
      site.whole_of = u16 (whole_root t locals[0..slot - 1] binding.loan (pointee t binding.ty))
      site.field = field
    }
    if root == 0 || root > slot then return
    let owner_type = pointee t locals[root - 1].ty
    let sequence = pointee t binding.ty
    if binding.loan != 0 && t.loans[int binding.loan - 1].far then return
    if !same_type owner_type sequence then {
      if binding.loan != 0 then {
        part = t.loans[int binding.loan - 1].field
        if part == 0 && !binding.parameter then {
          late_shrink t tree locals binding.loan (u16 slot) callee argument held own binding.token
          return
        }
      } else if !(borrows t locals[root - 1].ty && locals[root - 1].parameter) then return
    }
    if !binding.parameter then through = binding.loan
    wide = binding.binding == Var || callee != 0 && part == 0 && binding.loan != 0 && t.loans[int binding.loan - 1].undivided
  }
  let target = locals[root - 1]
  let param = target.binding != BlockParam && ((outer t target.ty).kind == types.Ref || borrows t target.ty && target.parameter)
  if param && (root > 32 || target.loan == 0 || t.loans[int target.loan - 1].sources != u32 1 << u32 (root - 1)) then return
  let live = active_loans t tree locals
  let site = loan t { shrink = u16 root, shrink_root = through, field = part, wide = wide, outer_count = target.outer_count, statement = t.statement, when_called = callee, argument = argument, through_parameter = param, receiver = u16 slot, live = live, held = held, source = own }
  push t.uses Use { site, u16 target.ty, LoanCheck, false, binding.token, 0, 0 }
}

-- Refuse a trim without a placement check when the body also
-- borrows a buffer. Include dead operands.
fn infer t ref types.Table, tree ref types.Source, result_types view u32, arity int, stack slice Frame, id u32, value u32, borrowed ref bool, locals slice Local = {
  if value != 0 then {
    if t.parents.len != 0 then routes.trace t tree stack locals id value
    record_operand t result_types arity id value
    let form = tree.nodes[int id]
    if form.kind == parse.Index && tree.nodes[int form.b].kind == parse.Range || form.kind == parse.If && borrows t value then borrowed = true
    if stack.len > 0 then {
      let parent = tree.nodes[int stack[stack.len - 1].node]
      if parent.kind == parse.Let && borrows t value then borrowed = true
      if parent.kind == parse.Call then {
        let head = tree.nodes[int parent.a]
        if (tree.refs[int head.token] != 0 || lex.same (types.spelling tree head) "print") && ((outer t value).kind == types.Bound || borrows t value) then borrowed = true
      }
    }
  }
}

-- Match app_argument. The catalog stores the same direction
-- in the SYS_RIGHT_SEND and SYS_RIGHT_RECV bit positions.
fn peer_direction t ref types.Table, signature u32 -> int = {
  let param = t.items[int signature].a
  if param == 0 || t.items[int param].b != 0 then return 0
  let arg = outer t t.items[int param].a
  match arg.kind {
    types.Send => 1
    types.Receive => 2
    types.Cap => if arg.a == types.capability "Mailbox" then 3 else 0
    _ => 0
  }
}

fn read_name q ref Queue, t ref types.Table, tree ref types.Source, frame ref Frame, context u32, calls ref buffer u32, access ref Access, locals view Local, facts slice Narrowing, inputs int, peer bool, dropped ref byte, reads ref arr 3 int, inferred opt view u32, stack slice Frame -> u32, Place = {
  let n = types.operand tree frame.node
  if tree.refs[int n.token] < 0x80000000 then {
    let value = named_value q t tree frame n context calls access
    read_data t tree n false
    if !access.place then return value, Temporary
    if access.persistent then store q t (u32 (fold.declaration tree n) + 1) Reads
    let _ = join_use t value t.uses.len
    return value, Rooted
  }
  let slot = local_slot tree locals n
  if slot < 0 then {
    types.detail t 7 "expected a local" n.token 0 0
    return 0, Temporary
  }
  let gone = locals[slot].effect.moved
  if !gone then moves.rebuilding t tree stack locals slot
  moves.use_handle t tree stack locals[slot] slot frame.node
  let taken = locals[slot].effect.moved && !gone
  let dropping = taken && locals[slot].effect.consumed & 0x80000000 != 0
  if taken && (dropping || (outer t locals[slot].ty).kind == types.Opened || contains t tree locals[slot].ty Mapping && invalidates tree stack frame.node) then shrink t tree locals (slot + 1) 0 0 frame.held 0 0
  if taken && !dropping && frame.held != 0 then holds.event t frame.node 0 (u16 (slot + 1)) frame.held false
  if peer && (slot == 0 || locals[slot].endpoint != 0) then {
    let index = locals[slot].endpoint
    reads[int index] = reads[int index] + 1
    if copy dropped & byte 1 << index != 0 && q.peer_error == 0 then q.peer_error = t.statement
    if index != 0 || (outer t locals[slot].ty).kind != types.Cap then {
      let _, usage = destination t tree stack frame.node locals[slot].ty false (types.intern t types.Unit 0 0)
      if usage == Move then dropped = copy dropped | consume q t tree stack locals frame.node
    }
  }
  if let _ = inferred then { record_slot t tree n (slot + 1) }
  let value = refined tree facts frame.node locals[slot].ty
  if calls.len != 0 then calls[int frame.node] = if value == locals[slot].ty then locals[slot].declaration else narrowing t locals[slot].ty
  value, local_access t locals[slot] slot inputs value access
}

fn writable_target t ref types.Table, tree ref types.Source, frame ref Frame, value u32, access Access = {
  lend t 0 value access
  t.written = true
  if !access.place then types.reject t 19 "expected an assignment target"
  if access.deprecated != 0 then types.detail t 37 "deprecated field" access.deprecated 0 0
  if access.made then types.detail t 14 "field only set at construction" access.made_field 0 access.made_type
  if !access.writable then immutable t access true
  frame.use_split = u32 t.uses.len
  frame.param = value
  frame.access.storage = access.storage
  frame.access.root = access.root
  frame.access.token = tree.nodes[int frame.node].a
  frame.access.loan = access.loan
  if access.link_field then {
    frame.access.link_field = true
    frame.access.loan = stored_loan t tree value access
  }
}

-- A block can yield a scalar place such as a[0] or a.len.
-- Its backing stack stays live while later operands run, even
-- though the binding itself is out of scope. Nested statements
-- release only the places they acquired.
-- Choices can erase the single slot. A call's result
-- can also depend on a subset of the actual arguments.
fn close_scope t ref types.Table, tree ref types.Source, mark int, locals slice Local, value u32, access Access, held int, statement bool -> int = {
  let slot = int (borrow_root t value access & PARTIAL - 1)
  var keep = -1
  var source = u32 0
  if !statement then {
    if slot > mark && slot <= locals.len then keep = slot - 1 - mark
    if slot == 0 && access.loan != 0 && (access.storage == PARTIAL || reference t value || sized (outer t value).kind || contains t tree value VariableSize) then source = access.loan
  }
  held + close_bindings t locals[mark..locals.len] "unused binding" keep source mark
}

-- Earlier arms release their stacks for the next arm. Keep the
-- union of all their places until the enclosing statement ends.
fn arm_places t ref types.Table, frame ref Frame, held int, last bool -> int = {
  if held == frame.before_arm then return held
  push t.uses Use { u32 (held - frame.before_arm), 0, (if last then JoinArms else NextArm), false, 0, 0, 0 }
  frame.before_arm + 1
}

-- A fresh variable-size value owns a stack until the statement ends.
-- Calls, copies and constructors write the destination before evaluating
-- their operands. Keep the evaluation order separately for the report.
fn temporary_stack t ref types.Table, value u32, first int = {
  let _ = open_binding t value first
  push t.uses (use_site 0 value HoldStack)
}

-- Whether an in clause names the field being built. What is mapped from
-- its handle goes into the record with it.
fn owns_field tree ref types.Source, stack slice Frame -> bool = {
  var depth = stack.len
  while depth != 0 && tree.nodes[int stack[depth - 1].node].kind != parse.Construct {
    depth = depth - 1
  }
  if depth == 0 then return false
  let frame = stack[depth - 1]
  let name = parse.spelling tree.input (int frame.subject)
  var field = frame.fields
  while field != 0 {
    let f = tree.nodes[int field]
    if f.b != 0 && lex.same name (parse.spelling tree.input (int f.b)) then return true
    field = f.next
  }
  false
}

-- A borrowed handle needs a binding for the duration of the operation.
-- A choice of existing record places can lend the selected address.
-- A sendraw gift is cloned by the runtime, so sending one does
-- not invalidate a live mapping of the original handle. Neither does
-- a function's result, which keeps what is mapped from it.
fn invalidates tree ref types.Source, stack slice Frame, node u32 -> bool = {
  var depth = stack.len
  var child = node
  while depth != 0 {
    depth = depth - 1
    let n = tree.nodes[int stack[depth].node]
    match n.kind {
      parse.Return => return false
      parse.Block | parse.Construct | parse.Multi => { }
      parse.If | parse.IfLet | parse.Match => if child == n.a then return true
      parse.Select => if tree.nodes[int stack[depth].arg].c != child then return true
      parse.Prefix => if tree.input.tokens[int n.token].kind != lex.Try then return true
      parse.Call => {
        if stack[depth].callbacks then return true
        let name = types.spelling tree tree.nodes[int n.a]
        if !lex.same name "Some" then return !lex.same name "sendraw"
      }
      _ => return true
    }
    child = stack[depth].node
  }
  false
}

-- Whether every way through a choice or a block ends in a place that was
-- there before it. A name keeps the number of its binding, so one bound
-- inside is not among those still open.
fn yields_place tree ref types.Source, locals view Local, node u32 -> bool = {
  var todo = arr 256 u32
  var count = 1
  todo[0] = node
  while count != 0 {
    count = count - 1
    let n = types.operand tree todo[count]
    var next = u32 0
    match n.kind {
      parse.Name => {
        let slot = tree.refs[int n.token]
        if slot == 0 || slot > 0x80000000 && int (slot - 0x80000000) > locals.len then return false
      }
      parse.Field | parse.Index => next = n.a
      parse.Prefix => {
        if tree.input.tokens[int n.token].kind != lex.Try then return false
        next = n.a
      }
      parse.Block => {
        next = n.b
        while next != 0 && tree.nodes[int next].next != 0 { next = tree.nodes[int next].next }
        if next == 0 then return false
      }
      parse.If | parse.IfLet => {
        next = n.b
        if n.c == 0 || count == todo.len then return false
        todo[count] = n.c
        count = count + 1
      }
      parse.Match | parse.Select => {
        var arm = if n.kind == parse.Match then n.b else n.a
        while arm != 0 {
          if count == todo.len then return false
          todo[count] = if n.kind == parse.Match then tree.nodes[int arm].b else tree.nodes[int arm].c
          count = count + 1
          arm = tree.nodes[int arm].next
        }
      }
      parse.Return | parse.Panic | parse.Break | parse.Continue => { }
      _ => return false
    }
    if next != 0 then {
      if count == todo.len then return false
      todo[count] = next
      count = count + 1
    }
  }
  true
}

-- What try gives is used where try stands.
fn inplace t ref types.Table, tree ref types.Source, frames slice Frame, locals view Local, node u32, value u32, access Access, result_type u32 = {
  if !t.recording_body || frames.len == 0 || access.place || !moves.owner t value then return
  let n = tree.nodes[int node]
  if n.kind == parse.Name || n.kind == parse.Field || n.kind == parse.Index || n.kind == parse.Prefix && tree.input.tokens[int n.token].kind == lex.Try then return
  var depth = frames.len
  var child = node
  var given = value
  var parent = tree.nodes[int frames[depth - 1].node]
  while parent.kind == parse.Prefix && tree.input.tokens[int parent.token].kind == lex.Try && (outer t given).kind == types.Optional {
    given = (outer t given).a
    depth = depth - 1
    child = frames[depth].node
    if depth == 0 then break
    parent = tree.nodes[int frames[depth - 1].node]
  }
  if parent.kind == parse.Block || parent.kind == parse.If || parent.kind == parse.IfLet || parent.kind == parse.Match || parent.kind == parse.Select then return
  if parent.kind == parse.Call && lex.same (types.spelling tree tree.nodes[int parent.a]) "drop" then return
  let sink, usage = destination t tree frames[0..depth] child given false result_type
  if sink || usage != Read || !contains t tree value Handles then return
  let choice = n.kind == parse.If || n.kind == parse.IfLet || n.kind == parse.Match || n.kind == parse.Select || n.kind == parse.Block
  if choice && (contains t tree value Mapping || contains t tree value VariableSize) && yields_place tree locals node then return
  push t.uses (use_site t.statement value Inplace)
}

-- Select must keep every send value through the choice. Calls
-- and explicit copies already own their storage. A message with
-- inline slices needs its own header even on an ordinary send.
fn hold_temporary t ref types.Table, tree ref types.Source, frames ref buffer Frame, depth int, node u32, value u32, global_init bool, result_type u32, held int -> int = {
  if !t.recording_body || !stack_binding t value || !contains t tree value VariableSize then return held
  let n = tree.nodes[int node]
  let extra = fresh_temporary t tree frames depth node value global_init result_type n
  var total = held + extra
  if t.check_only && depth != 0 then {
    let frame = frames[depth - 1]
    let parent = tree.nodes[int frame.node]
    if parent.kind == parse.Assign && node == parent.b && contains t tree value Handles then {
      var place = tree.nodes[int parent.a]
      while place.kind == parse.Field || place.kind == parse.Index {
        place = tree.nodes[int place.a]
      }
      if place.kind == parse.Name && fold.declaration tree place >= 0 then {
        temporary_stack t value (int frame.use_split)
        total = total + 1
      }
    }
    let send = parent.kind == parse.Call && parent.b != node && lex.same (types.spelling tree tree.nodes[int parent.a]) "send"
    let arm = parent.kind == parse.Select && tree.nodes[int frame.arg].b == node
    let place = n.kind == parse.Name || n.kind == parse.Field || n.kind == parse.Index
    if frame.offered && parent.kind == parse.Call then {
      offer t tree parent.b node value frame.copied
      total = total + 1
    } else if arm && place || (send || arm) && (outer t value).kind == types.Named && contains t tree value InlineSlice then {
      temporary_stack t value t.uses.len
      total = total + 1
    }
  }
  total
}

-- The caller may copy this argument once the call has its operands. Whether
-- the callee writes the parameter is known after its body (place_copies).
fn offer t ref types.Table, tree ref types.Source, first u32, node u32, value u32, copied bool = {
  var arg = first
  var index = u64 0
  while arg != node {
    arg = tree.nodes[int arg].next
    index = index + 1
  }
  var site = use_site t.statement value CopyStack
  site.token = UNNAMED
  site.ordinal = u32 t.uses.len
  site.stacks = index << 1 | (if copied then 1 else 0)
  push t.uses site
}

-- A block parameter of a function that nothing calls has no callee, zero.
const UNNAMED u32 = 0xffffffff

fn name_callee t ref types.Table, frame ref Frame, callee u32 = {
  for i in int frame.use_start..t.uses.len {
    if t.uses[i].kind == CopyStack && t.uses[i].token == UNNAMED then t.uses[i].token = callee
  }
}

-- Every body is checked. Leave token zero on the arguments that the caller
-- copies: what the call could change first, and what the callee writes. A
-- callee that copies its own parameters needs neither.
fn place_copies q ref Queue, t ref types.Table, tree ref types.Source, graph view Vertex = {
  for i in 0..t.uses.len {
    let site = t.uses[i]
    if site.kind != CopyStack then continue
    var copied = false
    if site.token != 0 && site.token != UNNAMED then {
      let v = graph[int site.token - 1]
      if v.site != 0 then {
        let first = tree.nodes[int v.site].a
        copied = site.stacks & 1 != 0 || lending.kept tree (if first == 0 then v.site else lending.formal tree first (int (site.stacks >> 1)))
      } else {
        let f = q.functions[int v.parent - 1]
        let first = tree.nodes[int tree.definitions[int f.member].node].a
        copied = !copies_parameters q f && (site.stacks & 1 != 0 || lending.kept tree (lending.formal tree first (int (site.stacks >> 1))))
      }
    }
    t.uses[i].token = if copied then 0 else 1
    t.uses[i].stacks = 0
  }
}

-- None or a variant without fields, a new value as a construction is.
fn bare_variant tree ref types.Source, node u32 -> bool = {
  let n = types.operand tree node
  if n.kind != parse.Name || tree.input.tokens[int n.token].kind != lex.Upper then return false
  let index = fold.declaration tree n
  index < 0 || tree.nodes[int tree.definitions[index].node].kind != parse.Constant
}

fn fresh_temporary t ref types.Table, tree ref types.Source, frames ref buffer Frame, depth int, node u32, value u32, global_init bool, result_type u32, n parse.Node -> int = {
  var first = t.uses.len
  if bare_variant tree node then {
    if !t.check_only then return 0
  } else if n.kind == parse.Field || n.kind == parse.Index then {
    var base = n
    while base.kind == parse.Field || base.kind == parse.Index && tree.nodes[int base.b].kind != parse.Range || base.kind == parse.Prefix && tree.input.tokens[int base.token].kind == lex.Try {
      base = tree.nodes[int base.a]
    }
    if base.kind == parse.Name || base.kind == parse.At then return 0
  } else {
    if !t.check_only then return 0
    if n.kind == parse.Call || n.kind == parse.Construct || n.kind == parse.Prefix && tree.input.tokens[int n.token].kind == lex.Copy then {
      if depth < frames.len && frames[depth].node == node then first = int frames[depth].use_start
    } else if n.kind != parse.Await then return 0
  }
  let sink, _ = destination t tree frames[0..depth] node value global_init result_type
  if sink then return 0
  temporary_stack t value first
  1
}

fn end_statement t ref types.Table, mark int, held int -> int = {
  if held > mark then push t.uses Use { u32 (held - mark), 0, EndStatement, false, 0, 0, 0 }
  mark
}

-- A block can deliver a view or a scalar place that still
-- needs a local data stack. Record the loan before closing
-- the scope. Callee results resolve before stack placement.
fn block_loan t ref types.Table, calls ref buffer u32, frame ref Frame, value u32, access Access = {
  if calls.len == 0 || t.items[int frame.param].kind == types.Unit then return
  let root = if access.loan == 0 then borrow_root t value access & PARTIAL - 1 else u16 0
  if access.loan != 0 || root > u16 frame.mark && root <= u16 resolve.LOCALS then {
    calls[int frame.node] = loan t { source = access.loan, local = root, first_closed = u16 (frame.mark + 1) }
  }
}

fn stack_sequence kind types.Kind -> bool = kind == types.Buffer || kind == types.Array

-- An unbraced arm has no following statement in its scope.
-- Only a binding directly inside a block keeps its stack.
fn sequence_binding t ref types.Table, tree ref types.Source, stack slice Frame, calls ref buffer u32, id u32, value u32, count int = {
  let kind = (outer t value).kind
  if calls.len == 0 || !stack_sequence kind && !((kind == types.Named || kind == types.Optional || kind == types.Fixed) && contains t tree value VariableSize) then return
  if stack.len != 0 && tree.nodes[int stack[stack.len - 1].node].kind == parse.Block then calls[int id] = u32 count
}

-- An inline field or index keeps the owner's storage. A let
-- reference returned by a call may name a global only after
-- placement has resolved the callee. Exempt only that binding.
-- A direct call with no incoming loan has no binding to exempt.
-- Placement must still resolve its result to a single global.
fn trim_place t ref types.Table, tree ref types.Source, dst parse.Node, access Access, locals view Local, held u32 -> bool = {
  var base = dst
  while base.kind == parse.Field || base.kind == parse.Index {
    if fold.declaration tree base >= 0 then break
    base = tree.nodes[int base.a]
  }
  let slot = if base.kind == parse.Name then local_slot tree locals base else -1
  if access.loan != 0 then {
    let root = t.loans[int access.loan - 1]
    if root.definition != 0 || dst.kind == parse.Field && root.complete then {
      if slot >= 0 && (locals[slot].binding != Let || !reference t locals[slot].ty || locals[slot].loan != access.loan) then return false
      let returned = base.kind == parse.Call && root.complete && root.prior == 0 && root.source == 0 && root.receiver == 0
      if slot < 0 && !returned && (root.definition == 0 || fold.declaration tree base != int root.definition - 1) then return false
      global_shrink t tree locals access.loan 0 0 held 0 (u16 (slot + 1)) true
      return true
    }
  }
  if dst.kind != parse.Field || slot < 0 || int (access.storage & PARTIAL - 1) != slot + 1 then return false
  let item = locals[slot]
  if reference t item.ty || contains t tree item.ty Roots then return false
  let part = if access.loan == 0 then byte 0 else t.loans[int access.loan - 1].field
  shrink t tree locals (slot + 1) 0 0 held 0 part
  true
}

fn buffer_argument t ref types.Table, tree ref types.Source, frame ref Frame, value u32, access Access, pushing bool, dst parse.Node, locals view Local, unchecked ref bool -> u32 = {
  if frame.param != 0 then {
    lend t frame.param value access
    if !fits t frame.param value true then types.mismatch t "incompatible buffer element" frame.param value
    let result = push_result t tree frame value
    if t.recording_body && contains t tree frame.param Roots then {
      let place = tree.nodes[int frame.node].b
      let source = held_loan t tree value frame.param access
      let owner = int (frame.access.storage & PARTIAL - 1)
      let own = frame.access.loan == 0 && owner != 0 && owner <= locals.len && !reference t locals[owner - 1].ty
      stored_in t frame.param source 0 place (3 * (if own then locals[owner - 1].scope + 1 else 1)) frame.before_scope
      if frame.access.loan != 0 && source != 0 then {
        let site = loan t { source = source, operation = place, retarget = frame.access.loan, statement = t.statement }
        push t.uses (use_site site value LoanCheck)
      }
    }
    if (outer t frame.param).kind != types.Slice then {
      keep_loan t tree locals (int (frame.access.storage & PARTIAL - 1)) frame.param access.loan
      if access.linked != 0 && t.recording_body then {
        let site = loan t { source = access.linked, stored = true, link_store = true, token = tree.nodes[int frame.node].b, retarget = stored_loan t tree value frame.access, statement = t.statement }
        push t.uses (use_site site value LoanCheck)
      }
      var stored = access
      stored.linked = 0
      stored_use t tree value frame.param stored 0 tree.nodes[int frame.node].b tree.nodes[int tree.nodes[int frame.node].b].next 0
    }
    return result
  }
  lend t 0 value access
  frame.param = buffer_element t value access pushing
  if !pushing then {
    if access.loan != 0 then {
      let site = loan t { source = access.loan, checked_place = tree.nodes[int frame.node].b, statement = t.statement }
      push t.uses (use_site site value LoanCheck)
    }
    if dst.kind == parse.Field && access.loan != 0 then {
      let kind = (outer t value).kind
      let field = t.loans[int access.loan - 1].field
      var base = tree.nodes[int dst.a]
      while base.kind == parse.Field || base.kind == parse.Index { base = tree.nodes[int base.a] }
      let slot = if base.kind == parse.Name then local_slot tree locals base else -1
      if slot >= 0 && (kind == types.Buffer || kind == types.Bound && (field != 0 || reference t locals[slot].ty)) then {
        let before = t.uses.len
        shrink t tree locals (slot + 1) 0 0 frame.held 0 field
        if t.uses.len > before then t.uses[before].ordinal = tree.nodes[int frame.node].b else unchecked = true
        global_shrink t tree locals access.loan 0 0 frame.held 0 (u16 (slot + 1)) (kind == types.Bound)
        if t.recording_body then t.uses[t.uses.len - 1].ordinal = tree.nodes[int frame.node].b
        return types.intern t types.Unit 0 0
      }
    }
    if (through t value).kind == types.Bound && trim_place t tree dst access locals frame.held then return types.intern t types.Unit 0 0
    let slot = receiver tree dst access
    let base = binding_of tree locals dst
    let direct_global = fold.declaration tree dst >= 0
    if access.loan != 0 then {
      global_shrink t tree locals access.loan 0 0 frame.held 0 slot false
      if t.recording_body && slot != 0 && dst.kind == parse.Name then t.uses[t.uses.len - 1].token = locals[int slot - 1].token
      if t.loans[int access.loan - 1].definition != 0 && (slot != 0 || direct_global) then return types.intern t types.Unit 0 0
    }
    let before = t.uses.len
    if slot == 0 && access.loan != 0 && t.recording_body then late_shrink t tree locals access.loan base 0 0 frame.held 0 access.token else shrink t tree locals (int slot) 0 0 frame.held 0 0
    if t.uses.len == before then unchecked = true else if dst.kind == parse.Index then t.uses[before].ordinal = tree.nodes[int frame.node].b
    return types.intern t types.Unit 0 0
  }
  frame.access.origin = owner t tree value access.origin
  frame.access.scope = access.scope
  frame.access.token = access.token
  frame.access.owner = access.owner
  frame.access.loan = access.loan
  frame.access.expires = access.expires
  frame.access.root = borrow_root t value access | PARTIAL
  frame.access.storage = access.storage
  frame.use_split = u32 t.uses.len
  0
}

fn option_binding t ref types.Table, tree ref types.Source, n parse.Node, value u32, access Access, locals view Local, count int, narrowed int, before_scope u32 = {
  let condition = outer t value
  if condition.kind != types.Optional then {
    types.mismatch t "if let needs an option" 0 value
    return
  }
  let _ = reserve_value t value t.uses.len
  pattern_binding t condition.a n.token
  locals[count] = branch_local t tree locals[0..count] narrowed n.token condition.a false
  locals[count].origin = bound_origin access
  if contains t tree condition.a Roots && !reference t condition.a then stored_in t condition.a access.loan n.token 0 0 before_scope
  if reference t condition.a then {
    let _ = close_loan t condition.a access.loan count false before_scope
    locals[count].loan = stored_loan t tree value access
    locals[count].target = access.root
    locals[count].expires = access.expires
  }
}

-- Whether a place is reached through an index or a reference. Any
-- other field stays where it is, in the storage of its binding.
fn lies_apart t ref types.Table, tree ref types.Source, locals slice Local, place parse.Node, access Access -> bool = {
  var base = place
  while base.kind == parse.Field && fold.declaration tree base < 0 { base = tree.nodes[int base.a] }
  if base.kind != parse.Name && base.kind != parse.Field then return true
  if fold.declaration tree base >= 0 then return false
  let slot = local_slot tree locals base
  slot < 0 || reference t locals[slot].ty || int (access.storage & PARTIAL - 1) != slot + 1
}

-- A receive loop tests an implicit option before binding the payload.
-- A bounded buffer in its binding's storage is not held, since each
-- element is checked against its length when the loop reaches it.
fn loop_binding t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, value u32, access Access, locals view Local, count int, narrowed int = {
  let mutable = n.flags != 0
  let origin = owner t tree value access.origin
  let ty = loop_element t value mutable origin
  if t.error.len != 0 then return
  if (outer t value).kind != types.Receive && contains t tree ty Handles then types.detail t 27 "loop copies a handle" n.a 0 0
  frame.mark = count
  frame.param = value
  if (outer t value).kind == types.Receive then {
    let _ = reserve_value t (types.intern t types.Optional ty 0) t.uses.len
  }
  let _ = reserve_value t ty t.uses.len
  pattern_binding t ty n.token
  locals[count] = branch_local t tree locals[0..count] narrowed n.token ty mutable
  let kind = (outer t value).kind
  let bounded_ref = kind == types.Ref && (through t value).kind == types.Bound
  if t.recording_body then {
    let head = frame.held
    let span = kind == types.View || kind == types.Slice
    let place = tree.nodes[int n.a]
    let inline = place.kind == parse.Field && (kind == types.Fixed || kind == types.Bound && lies_apart t tree locals place access)
    if inline || span || bounded_ref then frame.held = holds.keep t tree locals[0..count] head n.a value access false
    if frame.held != head then t.loans[int frame.held - 1].whole = true
  }
  if (outer t value).kind != types.Receive then {
    if t.recording_body && borrows t ty then {
      let source = stored_loan t tree value access
      locals[count].loan = loan t { source = source, far = borrows t (through t value).a }
    }
    locals[count].origin = if copied_part t tree ty then Component else origin
    locals[count].expires = access.expires
  }
}

fn read_field q ref Queue, t ref types.Table, tree ref types.Source, node u32, calls ref buffer u32, facts slice Narrowing, locals view Local, value u32, access ref Access, base Place -> u32, Place = {
  var place = base
  if (outer t value).kind == types.Ref then {
    if place != Temporary then place = Rooted
    access.writable = true
    access.made = false
  }
  let before = t.uses.len
  let ty, position = field t tree value (types.spelling tree tree.nodes[int node]) access
  for i in before..t.uses.len { if t.uses[i].kind == ReadLink then t.uses[i].token = node }
  if t.code == 0 && t.error.len != 0 then {
    let reason = t.error[0..t.error.len]
    if lex.same reason "expected a record" || lex.same reason "unknown field" then {
      t.code = 8
      t.subject = tree.nodes[int node].token
      t.actual = value
    }
  }
  if access.loan != 0 && t.loans[int access.loan - 1].far && borrows t ty then {
    let base_kind = tree.nodes[int tree.nodes[int node].a].kind
    if base_kind == parse.Construct || base_kind == parse.Match || base_kind == parse.If then t.loans[int access.loan - 1].temporary_base = true
  }
  if t.recording_body && position > 0 && position < 64 && !borrows t ty then {
    let name = types.operand tree tree.nodes[int node].a
    if name.kind == parse.Name && tree.refs[int name.token] > 0x80000000 then {
      let source = stored_loan t tree ty (copy access)
      if source != 0 && !t.loans[int source - 1].undivided && (access.loan == 0 || t.loans[int source - 1].sources != 0 || t.loans[int source - 1].local != 0 && t.loans[int source - 1].field == 0 || whole_root t locals source (pointee t value) != 0) then {
        access.loan = loan t { source = source, field = byte position }
      }
    } else if reference t value then {
      let source = stored_loan t tree value (copy access)
      if source != 0 && whole_root t locals source (pointee t value) != 0 then access.loan = loan t { source = source, field = byte position }
    }
  }
  let _ = join_use t ty t.uses.len
  selection q t tree calls node position
  if place == Immutable && facts.len != 0 && (outer t ty).kind == types.Optional then return refined tree facts node ty, place
  ty, place
}

fn check_initializer t ref types.Table, tree ref types.Source, decl parse.Node, body_result u32 = {
  if decl.kind == parse.Global then {
    t.statement = 0
    let _ = join_use t body_result t.uses.len
    t.statement = 1
  }
  if decl.kind == parse.Constant then {
    let ty = outer t body_result
    if ty.kind == types.Named && tree.nodes[int tree.nodes[int ty.a].a].kind == parse.Record then {
      var field = tree.nodes[int tree.nodes[int ty.a].a].a
      while field != 0 && t.error.len == 0 {
        let f = tree.nodes[int field]
        let id = field_type t tree f ty.b
        let part = outer t id
        if part.kind != types.Bool && !numeric part.kind && part.kind != types.Prog && part.kind != types.Program && !(part.kind == types.Bound && t.items[int part.a].kind == types.Byte) then types.detail t 8 "unsupported constant field" f.token body_result id
        field = f.next
      }
    } else if ty.kind != types.Bool && !numeric ty.kind && !(ty.kind == types.Slice && t.items[int ty.a].kind == types.Byte) then {
      types.detail t 8 "a constant needs a scalar, string or record type" 0 0 body_result
    }
  }
}

fn finish_device q ref Queue, t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, calls ref buffer u32, peer bool, stack slice Frame, locals slice Local -> byte = {
  if !frame.device || frame.call.arity != 1 || t.error.len != 0 then return 0
  let d = tree.definitions[int frame.call.member]
  if belongs tree.input.source[d.name..d.end] "std.instance." then {
    let ty = frame.call.bindings[0]
    if t.items[int ty].plain == 0 then types.normalize t tree (int ty)
    selection q t tree calls n.a t.items[int ty].plain
  } else if peer then return consume q t tree stack locals (split_port tree n)
  0
}

-- Body locals go out of scope before unifying the result.
-- The callback parameters remain until after unification.
-- A function or callback body delivers its last expression
-- directly to the result. A nested block has its own place.
-- Replacing a growable buffer shrinks its storage, just like trim.
-- next_argument restores the caller after the last block.
fn start_application q ref Queue, graph ref buffer Vertex, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fnc Function, frame ref Frame, edges ref buffer Call, calls ref buffer u32, pins ref buffer arr 32 byte, context u32, access ref Access, ordinals slice u32, locals view Local, facts slice Narrowing, top int -> u32, u32 = {
  let n = tree.nodes[int frame.node]
  let head = tree.nodes[int n.a]
  let token = tree.refs[int head.token]
  if head.kind == parse.Name && token == 0 then {
    let builtin = types.spelling tree head
    if lex.same builtin "yield" || lex.same builtin "recv" || lex.same builtin "send" then suspension q t tree locals 0 frame.held frame.node
    let child, result_type = begin_builtin q graph t tree s fnc frame n edges calls pins context access ordinals
    if t.error.len != 0 || child != 0 then return child, 0
    if result_type != 0 then return 0, result_type
    if lex.same builtin "print" then {
      frame.mark = top
      frame.arg = n.b
      return 0, 0
    }
  }
  if head.kind == parse.Name && token > 0x80000000 then {
    local_call t tree frame n locals facts
    if t.parents.len != 0 && frame.call.vertex != 0 then routes.callback t tree frame.node graph[int frame.call.vertex - 1].site
  } else begin_call q t tree frame n context ordinals calls
  return 0, 0
}

fn construction_step q ref Queue, t ref types.Table, tree ref types.Source, stack slice Frame, frame ref Frame, calls ref buffer u32, locals view Local, ranges ref buffer FieldUse, count ref int, value u32, access Access -> u32, u32, Access = {
  if value != 0 then {
    accept_field t tree frame value access locals
    if t.error.len != 0 then return 0, 0, access
    if t.recording_body then count = save ranges (copy count) FieldUse { frame.subject, frame.param, u32 t.uses.len - frame.use_split }
    if frame.arg == frame.deferred_field then frame.arg = 0 else {
      frame.arg = tree.nodes[int frame.arg].next
      if frame.arg != 0 && frame.arg == frame.deferred_field then frame.arg = tree.nodes[int frame.arg].next
      if frame.arg == 0 then frame.arg = frame.deferred_field
    }
  }
  if frame.arg != 0 then {
    frame.use_split = u32 t.uses.len
    let child = next_field t tree frame calls
    frame.expected = subst t frame.call frame.param
    return child, 0, access
  }
  moves.constructed t tree frame locals (invalidates tree stack frame.node)
  let result = constructed q t tree frame calls
  if t.recording_body && t.error.len == 0 then {
    let first = copy count - frame.mark
    field_uses t tree frame ranges[first..copy count]
    count = first
  }
  return 0, result, Access { capture = frame.access.capture, linked = frame.access.linked, loan = frame.access.loan, root = frame.access.root, expires = true, temporary = true, borrowed_local = frame.access.borrowed_local }
}

fn check_program_argument q ref Queue, t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, value u32, access Access, calls ref buffer u32 -> u32 = {
  if frame.param == 0 then {
    frame.access.token = access.token
    frame.param = program_argument t tree value frame.arg
    if t.error.len != 0 then return 0
    selection q t tree calls frame.node frame.param
    return frame.arg
  } else {
    lend t frame.param value access
    if !fits t frame.param value true then types.mismatch t "incompatible program argument" frame.param value
    copy_use t value 0 access 0 3
    if t.recording_body then push t.uses (use_site t.statement frame.param Message)
  }
  0
}

-- A builtin uses its operands in place, and a task is given copies.
fn lend_argument t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, start bool, locals slice Local, inputs int = {
  frame.copied = false
  frame.offered = false
  if start || frame.device || tree.refs[int tree.nodes[int n.a].token] == 0 || borrows t t.items[int frame.param].a then return
  frame.offered = !lending.fresh tree frame.arg
  frame.copied = !lending.lends t tree locals inputs frame.arg n.b frame.call.signature
  if frame.copied then lending.mark tree frame.arg
}

fn checked_arguments t ref types.Table, tree ref types.Source, frame ref Frame, locals slice Local, value u32, access Access, values ref buffer u32, used ref int -> int = {
  if frame.local_call && frame.call.vertex != 0 then used = save values (copy used) value
  accept_argument t tree frame value access locals
  if !frame.callbacks then return locals.len
  for local in locals[frame.mark..locals.len] { check_used t local "unused binding" }
  frame.mark
}

-- Only an outer statement boundary can discard all the unfinished
-- expression frames. Never resume a partially checked expression.
-- A mistake in a named type is told at that type, and the walk goes on
-- in statement number of member.
fn recover_statement t ref types.Table, tree ref types.Source, stack slice Frame, locals view Local, member u32, number u32 -> bool = {
  if stack.len == 0 || tree.nodes[int stack[0].node].kind != parse.Block then return false
  let n = tree.nodes[int stack[0].arg]
  if t.error.len != 0 then {
    let message = t.error[0..t.error.len]
    let statement = lex.same message "commit is a statement" || lex.same message "print is a statement"
    if !types.collect_type t then return false
    if statement && n.kind == parse.Let then {
      types.detail t 8 "binding has no value" tree.nodes[int n.a].token 0 0
      if !types.collect t then return false
    }
  }
  t.member = member
  t.statement = number
  let d = tree.definitions[int t.member]
  let _, first, end = unit.locate tree.input d tree.input.tokens.len (int t.statement)
  for token in first..end {
    if tree.refs[token] <= 0x80000000 then continue
    let slot = local_slot tree locals { token = u32 token }
    if slot < 0 || locals[slot].binding == Var && tree.input.tokens[parse.after tree.input token].kind == lex.Equal then continue
    locals[slot].unused = 0
  }
  if n.next == 0 then {
    let _ = close_bindings t locals[stack[0].mark..stack[0].outer_locals] "unused binding" (-1) 0 0
  }
  true
}

fn builtin_result q ref Queue, t ref types.Table, tree ref types.Source, stack slice Frame, locals view Local, frame ref Frame, word str, value u32, access Access, peer bool, pins ref buffer arr 32 byte, s ref snapshot.Snapshot, unchecked ref bool -> u32, u32, u32, byte = {
  let args = tree.nodes[int frame.node].b
  if lex.same word "push" || lex.same word "trim" then {
    let result = buffer_argument t tree frame value access (lex.same word "push") tree.nodes[int args] locals unchecked
    if result == 0 then return 0, tree.nodes[int args].next, frame.param, 0
    return result, 0, 0, 0
  }
  if persistent_call word then {
    if lex.same word "commit" || lex.same word "openobj" || lex.same word "newobj" && frame.param == 0 || lex.same word "moveobj" then {
      let root = place_root tree frame.arg
      if root >= 0 && tree.nodes[int tree.definitions[root].node].kind == parse.Persist then store q t (u32 root + 1) Writes
    }
    let result, expected = persistent_argument t tree word frame value access
    return result, frame.arg, expected, 0
  }
  frame.access = Access { }
  if lex.same word "binary" then return operand q pins s t tree word args, 0, 0, 0
  if lex.same word "bedrock" then {
    foundation_digest t tree args
    return types.intern t types.Unit 0 0, 0, 0, 0
  }
  lend t 0 value access
  let result, consumed = finish_handle q t tree stack locals frame word args value peer
  result, 0, 0, consumed
}

-- A handle leaves a part only where the part can be left empty: an option
-- of a var, or one that a reference reaches. A binding moves whole.
fn moves_part t ref types.Table, tree ref types.Source, stack slice Frame, locals view Local, node u32, value u32, access Access, global_init bool, result_type u32 = {
  if !t.recording_body || t.error.len != 0 || reference t value then return
  var place = node
  while tree.nodes[int place].kind == parse.Prefix && tree.input.tokens[int tree.nodes[int place].token].kind == lex.Try {
    place = tree.nodes[int place].a
  }
  let part = tree.nodes[int place]
  if part.kind != parse.Field && part.kind != parse.Index || !contains t tree value Handles then return
  let parent = if stack.len != 0 then tree.nodes[int stack[stack.len - 1].node] else parse.Node { }
  if parent.kind == parse.Prefix && tree.input.tokens[int parent.token].kind == lex.Try then return
  let _, usage = destination t tree stack node value global_init result_type
  if usage != Move then return
  var base = part
  while base.kind == parse.Field || base.kind == parse.Index || base.kind == parse.Prefix {
    base = tree.nodes[int base.a]
  }
  let slot = if base.kind == parse.Name then local_slot tree locals base else -1
  let taken = (outer t value).kind == types.Optional && !contains t tree value VariableSize && slot >= 0
  let given = taken && locals[slot].binding == BlockParam && locals[slot].loan != 0 && t.loans[int locals[slot].loan - 1].given
  if taken && !given && (locals[slot].binding == Var || reference t locals[slot].ty) then {
    var origin = access
    origin.token = place
    let kept = !contains t tree value Mapping || !invalidates tree stack node
    replaces t tree locals 0 value value origin (if stack.len == 0 then 0 else stack[stack.len - 1].held) true kept
    return
  }
  types.detail t 27 "move from a part" place (if taken then 1 else 0) 0
  let _ = types.collect t
}

fn track_result t ref types.Table, tree ref types.Source, stack ref buffer Frame, depth int, locals view Local, completed u32, value u32, access ref Access, body_result u32, global_init bool, held ref int -> bool = {
  if value == 0 then return true
  if t.objects && !place_operand tree stack[0..depth] completed && contains t tree value Objects then {
    types.reject t 19 "cannot copy an owned object"
    return false
  }
  join_result t tree.nodes[int completed].kind value
  moves_part t tree stack[0..depth] locals completed value (copy access) global_init body_result
  holds.result t tree stack[0..depth] locals completed value (copy access) body_result
  held = hold_temporary t tree stack depth completed value global_init body_result (copy held)
  if access.parts != 0 then tuple_pins t tree stack[0..depth] completed body_result value access
  if t.recording_body && access.pins == 0 then access.pins = stored_pins t tree value access.origin
  true
}

-- An unresolved name has already been reported by the binding pass.
-- Resume at the next outer statement just as for a type error.
-- One that waits on a refusal in the statement leaves that to be made.
fn unresolved_statement t ref types.Table, tree ref types.Source, stack slice Frame, id u32 -> bool = {
  if let issues = t.issues then {
    if issues.len == 0 || stack.len != 1 || id == 0 || id != stack[0].arg || tree.nodes[int stack[0].node].kind != parse.Block then return false
    for issue in issues {
      if issue.code == 0 && issue.expected == 0 && issue.member == t.member && issue.statement == t.statement then return true
    }
  }
  false
}

fn body q ref Queue, graph ref buffer Vertex, t ref types.Table, tree ref types.Source, fnc Function, b ref bind.Bindings, s ref snapshot.Snapshot, edges ref buffer Call, calls ref buffer u32, pins ref buffer arr 32 byte, inferred opt view u32 = {
  var held = 0
  var targets = buffer types.Kind
  var top = 0
  var access = Access { }
  t.scope = 1
  var locals = arr resolve.LOCALS Local
  let decl = tree.nodes[int tree.definitions[int fnc.member].node]
  var ordinals = arr 26 u32
  t.member = fnc.member
  t.statement = 0
  t.block = 0
  var unchecked = false
  var borrowed = false
  let inputs = parameters t tree fnc decl locals ordinals
  var count = inputs
  if t.error.len != 0 then return
  let peer = int fnc.member == s.root && inputs == 1 && peer_direction t fnc.signature != 0
  var tracking = moves.Trace { }
  var dropped = byte 0
  var reads = arr 3 int
  t.statement = 1
  var number = u32 1
  var all_literal = false
  var ranges = buffer FieldUse
  var range_count = 0
  var values = buffer u32
  var used = 0
  var patterns = buffer u64
  var heads = 0
  var facts = buffer Narrowing
  var narrowed = 0
  var place = Temporary
  let global_init = decl.kind == parse.Global || decl.kind == parse.Constant
  var id = if global_init then decl.b else decl.c
  let body_result = if global_init then field_type t tree decl 0 else result t fnc.signature
  if global_init then check_initializer t tree decl body_result
  var completed = id
  var stack = buffer Frame
  var depth = 0
  var value = u32 0
  var reading = false
  var context = body_result
  t.written = false
  loop {
    if t.written then {
      lending.keep tree locals[0..count] t.operand
      t.written = false
    }
    if t.error.len != 0 || unresolved_statement t tree stack[0..depth] id then {
      if global_init || !recover_statement t tree stack[0..depth] locals[0..count] fnc.member number then return
      id = tree.nodes[int stack[0].arg].next
      if id == 0 then return
      depth = 1
      stack[0].arg = id
      q.active = fnc.vertex
      t.block = 0
      count = stack[0].outer_locals
      narrowed = stack[0].narrowed
      tracking.paths = 0
      held = stack[0].heads
      top = 0
      used = 0
      heads = 0
      range_count = 0
      t.scope = 1
      number = number + 1
      t.statement = number
      reading = false
      context = if tree.nodes[int id].next == 0 then body_result else types.intern t types.Unit 0 0
      continue
    }
    if id != 0 then {
      access = Access { }
      all_literal = false
      place = Temporary
      completed = id
      let n = types.operand tree id
      var frame = Frame { node = id, outer_locals = count, before_scope = u32 t.loans.len, read = reading, narrowed = narrowed, use_start = u32 t.uses.len }
      if depth > 0 then frame.held = stack[depth - 1].held
      reading = false
      id = 0
      match n.kind {
        parse.Name => {
          let ty, location = read_name q t tree frame context calls access locals[0..count] facts[0..narrowed] inputs peer dropped reads inferred stack[0..depth]
          value = ty
          place = location
          if access.place && tree.refs[int n.token] < 0x80000000 then global_use t tree stack[0..depth] frame.node value global_init body_result
        }
        parse.Assign => {
          if tree.nodes[int n.a].kind != parse.Name then moves.target tracking t frame locals[0..count]
          frame.prior_hold = frame.held
          let next, expected = assignment_target t tree frame n locals[0..count] facts[0..narrowed] inferred calls fnc.arity
          if t.error.len != 0 then continue
          depth = save stack depth frame
          id = next
          context = expected
          continue
        }
        parse.Range => {
          depth = save stack depth frame
          id = n.a
          context = types.intern t types.Int 0 0
          continue
        }
        parse.Break | parse.Continue => {
          value = loop_escape t tree stack[0..depth] n tracking locals[0..count]
        }
        parse.Loop | parse.While => {
          moves.begin tracking t frame locals[0..count]
          frame.end_paths = tracking.paths
          depth = save stack depth frame
          id = n.a
          context = types.intern t (if n.kind == parse.Loop then types.Unit else types.Bool) 0 0
          continue
        }
        parse.For | parse.Field | parse.Index => {
          if n.kind == parse.For then {
            moves.begin tracking t frame locals[0..count]
            frame.end_paths = tracking.paths
          }
          reading = n.kind == parse.Field || n.kind == parse.For
          depth = save stack depth frame
          id = n.a
          context = 0
          continue
        }
        parse.String => {
          access.root = STATIC
          let elem = types.intern t types.Byte 0 0
          value = types.intern t types.Slice elem 0
        }
        parse.Boolean => value = types.intern t types.Bool 0 0
        parse.Integer | parse.Decimal => {
          if n.a != 0 then {
            value = unit_type t tree n
          } else {
            value = literal t tree n context false
            all_literal = true
          }
        }
        parse.Prefix => {
          if n.flags > 1 then suspension q t tree locals[0..count] 0 frame.held frame.node
          let next, read = begin_prefix q graph t tree s frame n ordinals[0..26] calls
          if t.error.len != 0 then continue
          depth = save stack depth frame
          if next != 0 then {
            id = next
            context = 0
            reading = read
            continue
          }
          value = 0
        }
        parse.Unary => {
          let atom, wanted = unary_input t tree n frame.node context
          if atom == 0 then {
            depth = save stack depth frame
            context = wanted
            id = n.a
            continue
          }
          value = atom
          all_literal = true
        }
        parse.Binary => {
          let operand_id, wanted = binary_input t tree frame n context
          id = operand_id
          context = wanted
          depth = save stack depth frame
          continue
        }
        parse.Panic => {
          context = types.intern t types.Slice (types.intern t types.Byte 0 0) 0
          frame.param = context
          depth = save stack depth frame
          id = n.a
          continue
        }
        parse.If | parse.IfLet | parse.Assert | parse.Match => {
          frame.param = context
          id = n.a
          depth = save stack depth frame
          context = 0
          continue
        }
        parse.Return => {
          let expected = return_target t tree frame n decl body_result stack[0..depth]
          if n.a == 0 then {
            if t.items[int expected].kind != types.Unit then types.reject t 8 "missing return value"
            value = types.intern t types.Never 0 0
          } else {
            frame.param = expected
            depth = save stack depth frame
            context = if t.items[int expected].variable || t.items[int expected].kind == types.Unit then u32 0 else expected
            id = n.a
            continue
          }
        }
        parse.Construct => {
          construct t tree frame n context
          frame.access.root = ABSENT
          depth = save stack depth frame
          value = 0
        }
        parse.Call => {
          if tree.nodes[int n.a].kind == parse.Name && tree.refs[int tree.nodes[int n.a].token] > 0x80000000 then frame.mark = used
          let child, result_type = start_application q graph t tree s fnc frame edges calls pins context access ordinals[0..26] locals[0..count] facts[0..narrowed] top
          if t.error.len != 0 then continue
          if result_type == 0 then depth = save stack depth frame
          if child != 0 then {
            id = child
            context = frame.param
            continue
          }
          value = result_type
        }
        parse.Block => {
          frame.heads = held
          frame.mark = count
          if depth != 0 && stack[depth - 1].callbacks then {
            stack[depth - 1].mark = count
            count = block_parameters t tree locals[0..locals.len] count narrowed frame.node stack[depth - 1] (u32 depth + 1)
            frame.mark = count
          } else if n.a != 0 then {
            types.reject t 15 "parameterized block outside call"
            return
          }
          value = types.intern t types.Unit 0 0
          if n.b != 0 then {
            frame.arg = n.b
            frame.param = context
            depth = save stack depth frame
            id = n.b
            if tree.nodes[int id].next != 0 then context = types.intern t types.Unit 0 0 else reading = frame.read
            continue
          }
        }
        parse.Select => {
          moves.begin tracking t frame locals[0..count]
          frame.dropped_before = dropped
          frame.heads = used
          frame.before_arm = held
          if n.a == 0 then {
            types.reject t 34 "select has no cases"
            return
          }
          frame.arg = n.a
          frame.mark = count
          frame.param = context
          depth = save stack depth frame
          value = 0
        }
        parse.Multi | parse.Await => {
          if n.kind == parse.Await then {
            suspension q t tree locals[0..count] 0 frame.held frame.node
            suspend q graph t s
          }
          if n.kind == parse.Multi && t.items[int context].kind == types.Unit then {
            types.detail t 13 "discarded values after a comma" n.a 0 0
            continue
          }
          frame.arg = n.a
          frame.mark = used
          if n.kind == parse.Multi then {
            frame.use_split = frame.use_start
            if t.items[int context].kind == types.Tuple then frame.param = t.items[int context].a
            frame.fields = tuple_layout t tree stack[0..depth] frame.param
            frame.expected = frame.fields
          }
          depth = save stack depth frame
          context = t.items[int frame.param].a
          id = n.a
          continue
        }
        parse.Let => {
          depth = save stack depth frame
          id = n.b
          context = 0
          continue
        }
        parse.At | parse.Assembly => {
          if !types.recovering t then types.fail t "unsupported expression in specialization"
          context = if n.kind == parse.At then types.intern t types.Int 0 0 else 0
          frame.arg = if n.kind == parse.At then n.a else n.b
          if frame.arg == 0 then value = types.intern t types.Unit 0 0 else {
            depth = save stack depth frame
            id = frame.arg
            continue
          }
        }
        _ => types.fail t "unsupported expression in specialization"
      }
    }
    if t.error.len != 0 then continue
    if !track_result t tree stack depth locals[0..count] completed value access body_result global_init held then return
    if let result_types = inferred then infer t tree result_types fnc.arity stack[0..depth] completed value borrowed locals[0..count]
    if depth == 0 then {
      if unchecked && borrowed then q.unchecked_trim = true
      check_result t tree decl completed body_result value access
      return
    }
    depth = depth - 1
    var frame = stack[depth]
    t.scope = u32 depth + 1
    t.operand = completed
    completed = frame.node
    let n = tree.nodes[int frame.node]
    let start = n.kind == parse.Prefix && (n.flags == 1 || n.flags == 2)
    if !preserves_place n.kind then place = Temporary
    if !preserves_literal n.kind then all_literal = false
    match if start then parse.Call else n.kind {
      parse.Index => {
        if frame.param == 0 then {
          id = index_base t tree frame n value access place
          frame.use_split = u32 t.uses.len
          if id != 0 then {
            depth = save stack depth frame
            context = if frame.access.range then 0 else types.intern t types.Int 0 0
          }
        } else {
          if !frame.access.range then {
            let integer = types.intern t types.Int 0 0
            lend t integer value access
            if !fits t integer value true then types.mismatch t "index must be an int" integer value
          }
          value_first t frame.use_start frame.use_split
          value = frame.param
          access = frame.access
          place = frame.place
        }
      }
      parse.Prefix => {
        if n.flags == 3 then {
          id = check_program_argument q t tree frame n value access calls
          if id != 0 then {
            depth = save stack depth frame
            context = frame.param
            continue
          }
          value = types.intern t types.Optional (types.intern t types.Cell 0 0) 0
          access = Access { }
          continue
        }
        let op = tree.input.tokens[int n.token].kind
        if op == lex.Try then place_output t tree stack[0..depth] frame value global_init body_result
        let result, place_access = prefix t tree op value access
        if op == lex.Copy && t.recording_body && result != 0 then {
          let _ = reserve_value t result (int frame.use_start)
          push t.uses Use { t.statement, u16 result, ExplicitCopy, false, n.a, 0, 0 }
        }
        value = result
        access = place_access
      }
      parse.Unary => {
        lend t 0 value access
        access = Access { }
        value = unary_value t tree n value all_literal
      }
      parse.Binary => {
        lend t frame.subject value access
        access = Access { }
        let op = tree.input.tokens[int n.token].kind
        let logical = op == lex.And || op == lex.Or
        if frame.param == 0 then {
          frame.param = value
          frame.literal = all_literal
          if logical then moves.begin tracking t frame locals[0..count]
          context = if logical then types.intern t types.Bool 0 0 else beside t op value
          frame.subject = context
          depth = save stack depth frame
          id = frame.arg
        } else {
          if logical then {
            moves.arm tracking frame locals[0..count]
            moves.finish tracking frame locals[0..count] true
          }
          value = binary_value t tree n frame op value all_literal
        }
      }
      parse.At => {
        let integer = types.intern t types.Int 0 0
        lend t integer value access
        if !fits t integer value true then types.mismatch t "index must be an int" integer value
        t.in_body = true
        value = types.intern t types.Ref (types.read t tree n.b 0) 0
        t.in_body = false
        if t.member == fnc.member then t.statement = number
        access = Access { writable = true, root = STATIC }
      }
      parse.Assembly => {
        lend t 0 value access
        access = Access { }
        frame.arg = tree.nodes[int frame.arg].next
        if frame.arg == 0 then value = types.intern t types.Unit 0 0 else {
          depth = save stack depth frame
          id = frame.arg
          context = 0
        }
      }
      parse.Panic => {
        lend t frame.param value access
        access = Access { }
        if !fits t frame.param value true then types.mismatch t "expected a panic message" frame.param value
        value = types.intern t types.Never 0 0
      }
      parse.If | parse.IfLet | parse.Assert => {
        let statement = n.c == 0 || t.items[int frame.param].kind == types.Unit
        if frame.mark == 0 then {
          lend t 0 value access
          frame.before_arm = held
          frame.mark = count + 1
          let first, stop, now = begin_condition t tree frame n value access place locals[0..locals.len] count facts narrowed statement
          id = first
          count = stop
          narrowed = now
          if t.error.len != 0 then continue
          place = Temporary
          access = Access { }
          if n.kind == parse.Assert then {
            value = types.intern t types.Unit 0 0
            continue
          }
          moves.begin tracking t frame locals[0..frame.mark - 1]
          frame.dropped_before = dropped
          context = frame.expected
          reading = frame.read
          depth = save stack depth frame
        } else {
          if !frame.read || !access.range then lend t frame.expected value access
          access = temporary_value access
          place = Temporary
          if statement then discard t tree value
          narrowed = frame.narrowed
          held = close_scope t tree (frame.mark - 1) locals[0..count] value access held statement
          count = frame.mark - 1
          dropped = close_branch tracking frame locals[0..count] dropped (n.c == 0)
          if !statement then {
            access = leave_scope t tree value access count frame.before_scope false
            if access.loan != 0 && t.loans[int access.loan - 1].scope_end then t.loans[int access.loan - 1].end_of = 4
          }
          held = arm_places t frame held (frame.arg == 0)
          if frame.arg != 0 then {
            id = frame.arg
            frame.arg = 0
            join_arm t tree frame value all_literal access
            if t.items[int value].kind != types.Never then frame.access.root = access.root
            context = arm_hint t frame.param value
            frame.expected = context
            reading = frame.read
            depth = save stack depth frame
          } else if statement then {
            value = types.intern t types.Unit 0 0
            all_literal = false
          } else {
            join_arm t tree frame value all_literal access
            let _ = reserve_value t frame.fields (int (frame.use_start + frame.first_arm))
            value = frame.fields
            access = choice_result t tree value frame.access frame.arm_contents
            all_literal = frame.literal
          }
        }
      }
      parse.Select => {
        if frame.subject == tree.nodes[int frame.arg].c then moves.arm tracking frame locals[0..count]
        select_input q t tree frame value values used reads dropped
        let child, end = next_case t tree q.clock frame locals[0..locals.len] count value access all_literal held
        count = end
        narrowed = frame.narrowed
        access = Access { }
        if child != 0 then {
          id = child
          frame.subject = child
          context = frame.expected
          if child == tree.nodes[int frame.arg].c then moves.body tracking frame locals[0..count]
          reading = frame.read && child == tree.nodes[int frame.arg].c
          depth = save stack depth frame
        } else {
          let _ = reserve_value t frame.fields (int (frame.use_start + frame.first_arm))
          moves.apply tracking t frame locals[0..count]
          dropped = dropped | frame.dropped_arm
          select_uses t tree n.a values[frame.heads..used] frame.fields
          used = frame.heads
          if !frame.blank then {
            suspension q t tree locals[0..count] 0 frame.held frame.node
            suspend q graph t s
          }
          value = if frame.fields == 0 then types.intern t types.Unit 0 0 else frame.fields
          access = choice_result t tree value frame.access frame.arm_contents
          all_literal = frame.literal
        }
      }
      parse.Match => {
        let statement = t.items[int frame.param].kind == types.Unit
        if frame.mark == 0 then {
          lend t 0 value access
          moves.begin tracking t frame locals[0..count]
          frame.dropped_before = dropped
          frame.before_arm = held
          frame.subject = match_subject t tree frame n.a value access
          if t.error.len != 0 then continue
          if !statement then frame.order = arm_order tree n.b
          frame.heads = heads
          frame.mark = count + 1
          frame.before_scope = u32 t.loans.len
          frame.arg = n.b
        } else {
          if !frame.read || !access.range then lend t frame.expected value access
          if statement then discard t tree value
          narrowed = frame.narrowed
          held = close_scope t tree (frame.mark - 1) locals[0..count] value access held statement
          count = frame.mark - 1
          moves.arm tracking frame locals[0..count]
          frame.dropped_arm = frame.dropped_arm | dropped
          dropped = frame.dropped_before
          if !statement then {
            access = leave_scope t tree value access count frame.before_scope false
            if access.loan != 0 && t.loans[int access.loan - 1].scope_end then t.loans[int access.loan - 1].end_of = 2
            join_arm t tree frame value all_literal access
          }
          held = arm_places t frame held false
          frame.arg = tree.nodes[int frame.arg].next
        }
        access = Access { }
        let used_heads, bindings_end = next_arm q t tree frame calls patterns heads locals[0..locals.len]
        if frame.arg == 0 then held = arm_places t frame held true
        heads = used_heads
        count = bindings_end
        if frame.arg != 0 then {
          id = tree.nodes[int frame.arg].b
          context = arm_hint t frame.param frame.fields
          frame.expected = context
          reading = frame.read
          depth = save stack depth frame
        } else {
          moves.finish tracking frame locals[0..count] false
          dropped = dropped | frame.dropped_arm
          heads = frame.heads
          value = if statement then types.intern t types.Unit 0 0 else frame.fields
          let _ = reserve_value t value (int (frame.use_start + frame.first_arm))
          access = choice_result t tree value frame.access frame.arm_contents
          all_literal = !statement && frame.literal
        }
      }
      parse.Return => {
        let _ = reserve_value t value t.uses.len
        let _ = join_use t value t.uses.len
        check_return t tree stack[0..depth] frame value access
        access = Access { }
        value = types.intern t types.Never 0 0
      }
      parse.Field => {
        let ty, location = read_field q t tree frame.node calls facts[0..narrowed] locals[0..count] value access place
        value = ty
        place = location
      }
      parse.Range => {
        let integer = types.intern t types.Int 0 0
        lend t integer value access
        if frame.param == 0 then {
          frame.param = value
          depth = save stack depth frame
          id = n.b
          context = integer
        } else {
          if !fits t integer frame.param true then types.mismatch t "range needs int endpoints" integer frame.param else if !fits t integer value true then types.mismatch t "range needs int endpoints" integer value
          access = Access { }
          value = types.intern t types.Range 0 0
        }
      }
      parse.Loop | parse.While => {
        if n.kind == parse.While && frame.param == 0 then {
          if !fits t (types.intern t types.Bool 0 0) value true then types.detail t 8 "expected a boolean condition" 0 0 value
          frame.param = value
          depth = save stack depth frame
          id = n.b
          context = types.intern t types.Unit 0 0
        } else {
          narrowed = frame.narrowed
          discard t tree value
          access = Access { }
          moves.loop_exit tracking t frame locals[0..count] true
          value = types.intern t (if n.kind == parse.Loop && !frame.broke then types.Never else types.Unit) 0 0
        }
      }
      parse.For => {
        if frame.param == 0 then {
          if (outer t value).kind == types.Receive then {
            suspension q t tree locals[0..count] 0 frame.held frame.node
            suspend q graph t s
          }
          loop_binding t tree frame n value access locals[0..locals.len] count narrowed
          if t.error.len != 0 then continue
          count = count + 1
          depth = save stack depth frame
          id = n.b
          context = types.intern t types.Unit 0 0
        } else {
          discard t tree value
          moves.loop_exit tracking t frame locals[0..count] true
          let source = outer t frame.param
          let _ = join_use t (if source.kind == types.Receive then source.a else frame.param) t.uses.len
          let _ = close_bindings t locals[frame.mark..count] "unused loop variable" (-1) 0 0
          count = frame.mark
          narrowed = frame.narrowed
          value = types.intern t types.Unit 0 0
        }
      }
      parse.Assign => {
        if frame.param == 0 then {
          if tree.nodes[int n.a].kind != parse.Name then moves.address tracking frame locals[0..count]
          writable_target t tree frame value access
          depth = save stack depth frame
          id = n.b
          context = value
        } else {
          if tree.nodes[int n.a].kind != parse.Name then moves.apply tracking t frame locals[0..count]
          order_assignment t tree frame n.a
          let _ = join_use t value t.uses.len
          if frame.mark != 0 then {
            moves.rebuilding t tree stack[0..depth] locals[0..count] (frame.mark - 1)
            moves.overwrite t tree stack[0..depth] locals[frame.mark - 1]
          }
          assign t tree locals[0..count] frame.mark frame.param value access frame.access frame.prior_hold n.b frame.before_scope
          dropped = rebind tree n.a locals[0..count] frame.mark peer dropped
          access = Access { }
          value = types.intern t types.Unit 0 0
        }
      }
      parse.Block => {
        frame.arg = tree.nodes[int frame.arg].next
        if frame.arg == 0 then {
          if let _ = inferred then block_loan t calls frame value access
          if !frame.read || !access.range then lend t frame.param value access
          if t.items[int frame.param].kind == types.Unit then discard t tree value else {
            place_output t tree stack[0..depth] frame value global_init body_result
          }
          held = close_scope t tree frame.mark locals[0..count] value access held (t.items[int frame.param].kind == types.Unit)
          if (depth != 0 || global_init) && t.items[int frame.param].kind != types.Unit then access = leave_scope t tree value access frame.mark frame.before_scope (depth != 0 && stack[depth - 1].callbacks)
          count = frame.mark
          narrowed = frame.narrowed
          if if depth == 0 then global_init else !stack[depth - 1].callbacks then access = yielded t tree value access
        } else {
          lend t 0 value access
          discard t tree value
          if t.error.len != 0 then continue
          held = end_statement t frame.heads held
          if depth == 0 && !global_init then {
            frame.outer_locals = count
            number = number + 1
            t.statement = number
          }
          depth = save stack depth frame
          id = frame.arg
          let last = tree.nodes[int id].next == 0
          context = if last then frame.param else types.intern t types.Unit 0 0
          reading = last && frame.read
        }
      }
      parse.Multi | parse.Await => {
        let next, output = tuple_item t tree frame n values used value access
        used = next
        value = output
        if frame.arg != 0 then {
          context = t.items[int frame.param].a
          depth = save stack depth frame
          id = frame.arg
        }
      }
      parse.Let => {
        lend t 0 value access
        let _ = reserve_value t value (int frame.use_start)
        count = bind_results t tree locals[0..locals.len] count narrowed stack[0..depth] n value access frame.before_scope (int frame.use_start)
        if let _ = inferred then sequence_binding t tree stack[0..depth] calls frame.node value count
        access = Access { }
        value = types.intern t types.Unit 0 0
      }
      parse.Construct => {
        let child, result_type, result_access = construction_step q t tree stack[0..depth] frame calls locals[0..count] ranges range_count value access
        if child != 0 then {
          id = child
          reading = (outer t frame.expected).kind == types.Slice
          context = if t.items[int frame.expected].variable then u32 0 else frame.expected
          depth = save stack depth frame
        } else {
          access = result_access
          value = result_type
        }
      }
      parse.Call => {
        if frame.call.signature == 0 && lex.same (types.spelling tree tree.nodes[int n.a]) "Some" then {
          lend t frame.param value access
          access = temporary_value access
          if wraps_copy t tree value then {
            if !access.temporary && access.expires && contains t tree value Roots then access.borrowed_local = true
            access.expires = true
            access.temporary = true
          }
          if t.items[int value].kind == types.Unit then types.reject t 8 "Some needs a value"
          value = types.intern t types.Optional value 0
          place_output t tree stack[0..depth] frame value global_init body_result
          let _ = join_use t value t.uses.len
          continue
        }
        if frame.call.signature == 0 && frame.expected != 0 then {
          lend t 0 value access
          if !convertible t tree frame.expected value then types.detail t 8 "expected a number or matching enum tag" frame.expected 0 value
          access = Access { }
          value = frame.expected
          continue
        }
        if frame.call.signature == 0 then {
          let word = types.spelling tree tree.nodes[int n.a]
          if !lex.same word "print" then {
            let result, next, expected, consumed = builtin_result q t tree stack[0..depth] locals[0..count] frame word value access peer pins s unchecked
            value = result
            dropped = dropped | consumed
            access = frame.access
            if next != 0 then {
              id = next
              context = expected
              depth = save stack depth frame
            }
            continue
          }
          top = print_argument q t tree b s edges frame locals[0..count] value access targets top
          if frame.arg != 0 then {
            id = frame.arg
            context = 0
            reading = true
            depth = save stack depth frame
          } else {
            access = Access { }
            value = types.intern t types.Unit 0 0
          }
          continue
        }
        if value != 0 then {
          count = checked_arguments t tree frame locals[0..count] value access values used
        }
        if frame.callbacks then leave_block t
        let wanted = next_argument q graph t tree edges frame n start
        if t.error.len != 0 then continue
        if frame.callbacks && frame.arg != 0 then enter_block t count
        if frame.arg != 0 then {
          reading = !frame.callbacks && (outer t wanted).kind == types.Slice
          context = if t.items[int wanted].variable then u32 0 else wanted
          id = frame.arg
          if frame.callbacks then frame.offered = false else lend_argument t tree frame n start locals[0..count] inputs
          depth = save stack depth frame
        } else {
          if frame.local_call then {
            for arg in values[frame.mark..used] { let _ = join_use t arg t.uses.len }
            used = frame.mark
          }
          value = finish_call q t tree frame n start edges locals[0..count]
          if frame.send then moves.sent frame.node locals[0..count]
          if !start then place_output t tree stack[0..depth] frame value global_init body_result
          dropped = dropped | finish_device q t tree frame n calls peer stack[0..depth] locals[0..count]
          access = call_access t tree value frame.access.loan
          if frame.local_call && access.expires then access.token = tree.nodes[int n.a].token
        }
      }
      _ => types.fail t "invalid expression frame"
    }
  }
}

-- The source closure includes all prelude printers. A concrete
-- body is checked even when a literal print needs no calls.
-- Source group connectivity is settled. Reuse the reverse
-- link for the first checked body of each function.
fn seed q ref Queue, t ref types.Table, tree ref types.Source, root int, s ref snapshot.Snapshot = {
  for i in 0..s.definitions.len {
    s.definitions[i].mark = 0
    s.definitions[i].reverse = 0
  }
  let decl = tree.nodes[int tree.definitions[root].node]
  if !types.entry tree decl then {
    types.fail t "a program needs a body, no result and at most one transferable argument"
    return
  }
  let signature = types.declared t tree decl
  types.normalize t tree 1
  if t.error.len != 0 then return
  t.values[root].placement = u16 signature
  if t.items[int signature].variable then {
    types.fail t "generic entry"
    return
  }
  q.program = u32 root + 1
  let _ = require q t { member = u32 root, signature = signature }
}

-- The program, one past its definition, and a started function have no
-- caller whose stacks outlive them. They copy their variable-size parameters,
-- and so does one that a global's initializer calls, which has no stacks in C.
-- For any other function the caller copies (lending).
fn copies_parameters q ref Queue, f Function -> bool = f.started || f.initializes || f.member + 1 == q.program

-- Drain each declaration's calls before starting the next body.
-- Discovery order selects the final instance after name erasure.
-- Hashing needs the full program before separating named children.
fn pending q ref Queue, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot -> u32 = {
  let count = q.functions.len
  while count == q.functions.len && q.cursor < tree.program.len && t.error.len == 0 {
    let member = tree.program[q.cursor]
    q.cursor = q.cursor + 1
    let d = tree.definitions[int member]
    if q.functions.len != 0 && member == q.functions[0].member then continue
    let n = tree.nodes[int d.node]
    if n.kind == parse.Persist then {
      let _ = field_type t tree n 0
      if t.store_limit == member + 1 then fold.store_error t tree member
      let _ = types.collect_type t
      continue
    }
    if n.kind == parse.Global then {
      if !types.recovering t && n.c != 0 then types.fail t "placed global requires raw code"
      if n.b != 0 then {
        if s.definitions[int member].mark == 0 then return member + 1
      } else global_zero t tree member (field_type t tree n 0)
      let _ = types.collect_type t
      continue
    }
    if n.kind != parse.Function || n.c == 0 then continue
    t.member = member
    t.statement = 0
    let sig = types.declared t tree n
    if t.error.len != 0 && types.collect_type t then continue
    t.values[int member].placement = u16 sig
    if !d.deferred && !t.items[int sig].variable then {
      let _ = require q t { member = member, signature = sig }
    }
  }
  0
}

fn initializer q ref Queue, graph ref buffer Vertex, t ref types.Table, tree ref types.Source, b ref bind.Bindings, s ref snapshot.Snapshot, sites ref buffer Call, calls ref buffer u32, pins ref buffer arr 32 byte, member u32, bodies ref buffer Body, inferred opt view u32 = {
  let d = tree.definitions[int member]
  if !types.recovering t && tree.nodes[int d.node].c != 0 then types.fail t "placed global requires raw code"
  let first = sites.len
  let begin = t.reads.len
  t.read_cursor = u32 begin
  t.first_type = u32 t.concrete.len
  t.recording_body = true
  let first_use = t.uses.len
  let first_loan = u32 t.loans.len
  body q graph t tree { member = member } b s sites calls pins inferred
  let _ = types.collect_type t
  let checks = finish_uses t first_use
  t.recording_body = false
  if t.error.len != 0 then return
  for data in t.reads[begin..t.reads.len] { t.values[int data].mark = 0 }
  push bodies Body { u32 first, u32 sites.len, u32 begin, u32 t.reads.len, t.first_type, u32 t.concrete.len, checks, first_loan, u32 t.loans.len }
  s.definitions[int member].mark = u32 bodies.len
  s.definitions[int member].reverse = u32 bodies.len
  while graph.len < q.count { push graph Vertex { } }
  for edge in sites[first..sites.len] {
    if edge.target == 0 then continue
    if d.roles & resolve.LIVE != 0 && edge.caller == 0 && tree.nodes[int edge.node].kind != parse.Prefix then {
      let callee = ref graph[int edge.destination - 1]
      if earlier s member (u32 callee.initializer) then callee.initializer = u16 (member + 1)
    }
    if d.roles & resolve.LIVE != 0 then {
      let target = ref q.functions[int edge.target - 1]
      target.live = true
      target.initializes = true
      if tree.nodes[int edge.node].kind == parse.Prefix then target.started = true
    }
    if calls.len != 0 && edge.node != 0 then calls[int edge.node] = edge.target
  }
}

-- Only an instance in this executable selects a pin or starts a coroutine. A
-- child can use the same generic helper with a different printer.
-- Start with concrete roots and calls from live global initializers,
-- then follow the checked calls, including implicit printer calls.
fn select_live q ref Queue, s ref snapshot.Snapshot, sites slice Call = {
  var work = buffer int
  for i in 0..q.functions.len {
    let f = q.functions[i]
    let d = s.definitions[int f.member]
    if f.live || !d.deferred && d.roles & resolve.LIVE != 0 then {
      q.functions[i].live = true
      push work i
    }
  }
  var next = 0
  while next < work.len {
    let f = q.functions[work[next]]
    next = next + 1
    s.definitions[int f.member].roles = s.definitions[int f.member].roles | resolve.CALLED
    for i in f.first..f.end {
      if sites[i].target == 0 then continue
      let target = int sites[i].target - 1
      if q.functions[target].live then continue
      q.functions[target].live = true
      push work target
    }
  }
}

fn select_pins s ref snapshot.Snapshot, b ref bind.Bindings = {
  for i in 0..s.definitions.len {
    s.definitions[i].roles = s.definitions[i].roles & (resolve.LIVE | resolve.PROGRAM | resolve.CALLED)
  }
  for d in s.definitions {
    if d.roles & resolve.CALLED == 0 && (d.deferred || d.roles & resolve.LIVE == 0) then continue
    for i in 0..d.count {
      let e = b.edges[int d.edge + i]
      if e.roles & resolve.BINARY == 0 then continue
      let target = int e.target
      s.definitions[target].roles = s.definitions[target].roles | resolve.BINARY
    }
  }
}

-- C rechecks generic bodies after erasing type names. A lookup
-- then selects the last structurally equivalent instance.
fn index_plain q ref Queue, t ref types.Table, i int = {
  var f = q.functions[i]
  for j in 0..f.arity { f.bindings[j] = t.items[int f.bindings[j]].plain }
  let slot = bucket f
  f.next = q.buckets[slot]
  q.functions[i] = f
  q.buckets[slot] = u32 (i + 1)
}

fn structural_target q ref Queue, t ref types.Table, f Function, target u32 -> u32 = {
  if target == 0 || f.arity == 0 && f.blocks[0] == 0 then return target
  let callee = q.functions[int target - 1]
  if callee.arity == 0 && callee.blocks[0] == 0 then return target
  let id = lookup q callee (bucket callee)
  if id == 0 then types.fail t "missing structural instance"
  id
}

-- A child can add an alias or change discovery order. Only index
-- instances in this executable before identifying coroutine entries.
-- The literal lookup chains are dead. Remember the enclosing
-- specialization only where erasure changed a call.
fn starts q ref Queue, t ref types.Table, tree ref types.Source, graph view Vertex, sites slice Call, order slice u16 = {
  for i in 0..q.buckets.len { q.buckets[i] = 0 }
  for id in order {
    graph[int id].color = 0
    graph[int id].next = 0
    let v = graph[int id]
    if v.site != 0 then continue
    let i = int v.parent - 1
    if q.functions[i].live then index_plain q t i
  }
  for i in 0..q.functions.len {
    let f = q.functions[i]
    if !f.live then continue
    for edge in sites[f.first..f.end] {
      if edge.target == 0 then continue
      let target = structural_target q t f edge.target
      if target == 0 then return
      if tree.nodes[int edge.node].kind == parse.Prefix then q.functions[int target - 1].started = true
      if target != edge.target then graph[int edge.caller - 1].next = u16 (i + 1)
    }
  }
}

-- lang/stacks.c visits callees after generic bodies are rechecked.
-- Where a call changed, visit the erased targets before the original
-- ones. Reuse the checked edge list without duplicating it.
-- Once all children are visited the erasure cursor is free.
fn placement_order q ref Queue, t ref types.Table, tree ref types.Source, graph view Vertex, sites slice Call, order slice u16, functions ref buffer u16 = {
  var stack = buffer Visit
  for root in order {
    if graph[int root].color != 0 then continue
    var depth = save stack 0 Visit { u32 root, graph[int root].last }
    while depth != 0 {
      let item = stack[depth - 1]
      let v = ref graph[int item.index]
      if v.color == 0 then v.color = if v.next == 0 then 2 else 1
      if item.end == 0 then {
        if v.color == 1 then {
          v.color = 2
          stack[depth - 1].end = v.last
          continue
        }
        if v.site == 0 then {
          let index = v.parent - 1
          let f = q.functions[int index]
          if f.live then push functions index
        }
        depth = depth - 1
        continue
      }
      let edge = sites[int item.end - 1]
      stack[depth - 1].end = edge.before
      let n = tree.nodes[int edge.node]
      if n.kind == parse.Prefix && n.flags == 2 then continue
      var dest = u32 edge.destination - 1
      if v.color == 1 && edge.target != 0 then {
        let target = structural_target q t q.functions[int v.next - 1] edge.target
        if target == 0 then return
        dest = q.functions[int target - 1].vertex - 1
      }
      if graph[int dest].color == 0 then depth = save stack depth Visit { dest, graph[int dest].last }
    }
  }
}

-- A scrubbed call erases native frames on return. Its caller
-- must enter normally and every callee must return on that stack.
-- Callees precede callers. A data stack anywhere in the call tree
-- would retain bytes after the caller erases its native frame.
fn scrub q ref Queue, t ref types.Table, tree ref types.Source, graph view Vertex, order slice u16, sites slice Call = {
  for index in order {
    let f = q.functions[int index]
    let v = ref graph[int f.vertex - 1]
    if f.stacks != 0 then v.effects = v.effects | 4
    for edge in sites[f.first..f.end] {
      if edge.target != 0 then v.effects = v.effects | graph[int edge.destination - 1].effects & 4
    }
    if tree.nodes[int tree.definitions[int f.member].node].flags != 2 then continue
    t.member = f.member
    t.statement = 0
    if f.started || f.blocks[0] != 0 || graph[int f.vertex - 1].effects != 0 then {
      types.reject t 20 "scrub fn requires ordinary calls and native stack storage"
      if !types.collect t then return
      continue
    }
    let sig = t.items[int t.items[int f.signature].plain]
    var param = sig.a
    let results = t.items[int sig.b]
    if param == 0 || results.b != 0 || t.items[int results.a].kind != types.Bool then {
      types.reject t 8 "scrub fn takes borrowed inputs and returns bool"
      if !types.collect t then return
      continue
    }
    while param != 0 {
      let item = t.items[int param]
      let k = t.items[int item.a].kind
      if k != types.Ref && k != types.View && k != types.Slice then {
        types.reject t 8 "scrub fn parameters must be refs, views or slices"
        if !types.collect t then return
        break
      }
      param = item.b
    }
  }
}

-- Aliases can repeat an entire set of overrides before erasure.
-- The declaration slot links only distinct runs for this body.
-- Reuse the scratch tail when an earlier run matches.
fn selections q ref Queue, calls ref buffer u32, decl int, index int, start int = {
  if start == q.used then return
  let count = q.used - start
  var prior = calls[decl]
  while prior != 0 {
    let f = q.functions[int prior - 1]
    if int (f.end_slot - f.first_slot) == count then {
      var i = 0
      while i < count && calls[int f.first_slot + i] == calls[start + i] { i = i + 1 }
      if i == count then {
        q.functions[index].first_slot = f.first_slot
        q.functions[index].end_slot = f.end_slot
        q.used = start
        return
      }
    }
    prior = f.previous
  }
  q.functions[index].first_slot = u32 start
  q.functions[index].end_slot = u32 q.used
  q.functions[index].previous = calls[decl]
  calls[decl] = u32 (index + 1)
}

fn storage_builtin name str -> bool = belongs name "std.replica." || belongs name "std.kvts." || belongs name "std.space." || belongs name "std.binary_cache."

-- Most space and replication operations report a status or
-- byte count first. Some calls also return a generation or length.
fn storage_signature t ref types.Table, tree ref types.Source, word str, signature u32 -> u32 = {
  if lex.same word "std.replica.unwatch" || lex.same word "std.kvts.cancel" then return types.intern t types.Function 0 0
  let integer = types.intern t types.Int 0 0
  let boolean = types.intern t types.Bool 0 0
  let octet = types.intern t types.Byte 0 0
  let bytes = types.intern t types.Slice octet 0
  let dst = types.intern t types.View octet 0
  let space = types.intern t types.Cap (types.capability "Space") 0
  var args = buffer 4 u32
  var results = buffer 2 u32
  push results integer
  if lex.same word "std.kvts.reset" || lex.same word "std.kvts.insert" || lex.same word "std.kvts.feed" || lex.same word "std.kvts.pull" || lex.same word "std.replica.limits" || lex.same word "std.replica.retire" then push args bytes else if lex.same word "std.kvts.begin" then push args boolean else if lex.same word "std.kvts.next" then {
    push args dst
    push results integer
  } else if lex.same word "std.kvts.snapshot" || lex.same word "std.kvts.selected" then {
    if lex.same word "std.kvts.selected" then push args (types.intern t types.Ref space 0)
    push args bytes
    push args boolean
  } else if lex.same word "std.replica.selected" then {
    push args (types.intern t types.Ref space 0)
    push args dst
  } else if lex.same word "std.replica.adapt" then {
    let channel = t.items[int t.items[int signature].a].a
    let input = t.items[int channel]
    if input.kind != types.Receive then return 0
    let boot = t.items[int input.a]
    if boot.kind != types.Named || boot.b != 0 then return 0
    let d = tree.definitions[types.member tree.definitions tree.nodes[int boot.a].token]
    if !lex.same tree.input.source[d.name..d.end] "std.replica.Boot" then return 0
    push args channel
    results[0] = channel
  } else if lex.same word "std.replica.restrict" || lex.same word "std.replica.identify" then {
    push args space
    let item = if lex.same word "std.replica.restrict" then space else types.intern t types.Fixed octet 16
    results[0] = types.intern t types.Optional item 0
  } else if lex.same word "std.replica.root" || lex.same word "std.replica.read" || lex.same word "std.replica.open" then {
    push args bytes
    push args dst
    if lex.same word "std.replica.root" then push results (types.intern t types.U64 0 0)
    if lex.same word "std.replica.open" then push args boolean
  } else if lex.same word "std.replica.write" then {
    push args bytes
    push args bytes
  } else if lex.same word "std.replica.usage" then {
    push args bytes
    push results integer
  } else if lex.same word "std.replica.publish" then {
    let port = types.intern t types.Send (types.intern t types.Array octet 0) 0
    push args (types.intern t types.Ref port 0)
    push args (types.intern t types.U64 0 0)
    push args bytes
  } else if lex.same word "std.space.read" || lex.same word "std.space.write" then {
    push args (types.intern t types.Ref space 0)
    push args integer
    push args (if lex.same word "std.space.read" then dst else bytes)
  } else if lex.same word "std.binary_cache.read" || lex.same word "std.binary_cache.assets" then {
    let memory = types.intern t types.Cap (types.capability "Memory") 0
    let optional = types.intern t types.Optional memory 0
    if lex.same word "std.binary_cache.read" then {
      push args (types.intern t types.Fixed octet 32)
      push results optional
    } else {
      push args (types.intern t types.Ref memory 0)
      push args integer
      push args (types.intern t types.Ref optional 0)
      push args integer
    }
  } else if !lex.same word "std.replica.flush" then {
    types.fail t "unknown builtin declaration"
    return 0
  }
  types.intern t types.Function (types.list_of t args[0..args.len]) (types.list_of t results[0..results.len])
}

fn instance_signature t ref types.Table, word str -> u32 = {
  let integer = types.intern t types.Int 0 0
  let octet = types.intern t types.Byte 0 0
  let wide = types.intern t types.U64 0 0
  var args = buffer 9 u32
  var results = buffer 3 u32
  if lex.same word "std.instance.identity" then push results (types.intern t types.Fixed octet 16) else if lex.same word "std.instance.changes" then {
    push results (types.intern t types.Receive (types.intern t types.Bool 0 0) 0)
  } else {
    push args (types.intern t types.Ref (types.intern t types.Cap (types.capability "Instance") 0) 0)
    push results integer
    if lex.same word "std.instance.stop" then {
      push args integer
      push args wide
    } else if lex.same word "std.instance.inspect" then {
      push args (types.intern t types.U32 0 0)
      push args wide
      push args wide
      push args (types.intern t types.View octet 0)
    } else {
      push args (types.intern t types.Slice octet 0)
      let space = types.intern t types.Optional (types.intern t types.Cap (types.capability "Space") 0) 0
      let letter = types.intern t types.Variable 0 0
      if lex.same word "std.instance.spaces" then {
        push results space
        push results space
      } else if lex.same word "std.instance.open_boot" then {
        let program = types.intern t types.Program letter 0
        push args (types.intern t types.Ref (types.intern t types.Optional program 0) 0)
      } else {
        if lex.same word "std.instance.start_program" then {
          push args (types.intern t types.Ref (types.intern t types.Program letter 0) 0)
        } else if lex.same word "std.instance.start" || lex.same word "std.instance.start0" then {
          let memory = types.intern t types.Cap (types.capability "Memory") 0
          push args (types.intern t types.Ref memory 0)
          push args integer
          push args (types.intern t types.Ref (types.intern t types.Optional memory 0) 0)
        } else return 0
        push args integer
        push args (types.intern t types.Ref space 0)
        push args (types.intern t types.Ref space 0)
        if !lex.same word "std.instance.start0" then push args (types.intern t types.Ref (types.intern t types.Optional letter 0) 0)
        push results wide
        push results (types.intern t types.Optional (types.intern t types.Cell 0 0) 0)
      }
    }
  }
  types.intern t types.Function (types.list_of t args[0..args.len]) (types.list_of t results[0..results.len])
}

-- Device declarations belong to the source closure even when their
-- only caller is a generic printer that needs no instance.
fn device_signature t ref types.Table, word str -> u32 = {
  var args = buffer 7 u32
  var results = buffer 2 u32
  let letter = types.intern t types.Variable 0 0
  let octet = types.intern t types.Byte 0 0
  let bytes = types.intern t types.Slice octet 0
  let integer = types.intern t types.Int 0 0
  if lex.same word "std.atomic.load" then {
    push args bytes
    push args integer
    push results letter
  } else if lex.same word "std.mailbox.split" then {
    push args (types.intern t types.Cap (types.capability "Mailbox") 0)
    push results (types.intern t types.Send letter 0)
    push results (types.intern t types.Receive letter 0)
  } else if lex.same word "std.display.info" then {
    push args (types.intern t types.Cap (types.capability "Display") 0)
    push results (types.intern t types.Optional letter 0)
  } else if lex.same word "std.input.events" || lex.same word "std.display.frames" then {
    push results (types.intern t types.Receive letter 0)
  } else if lex.same word "std.display.map" || lex.same word "std.display.present" then {
    push args (types.intern t types.Cap (types.capability "Display") 0)
    push args integer
    let result = if lex.same word "std.display.map" then types.intern t types.View octet 0 else integer
    push results (types.intern t types.Optional result 0)
  } else if lex.same word "std.input.write" then {
    push args (types.intern t types.Ref (types.intern t types.Cap (types.capability "Input") 0) 0)
    push args bytes
    push results integer
  } else if lex.same word "std.input.caret" then {
    push args (types.intern t types.Cap (types.capability "Input") 0)
    for _ in 0..2 { push args (types.intern t types.U32 0 0) }
    for _ in 0..4 { push args (types.intern t types.F32 0 0) }
    push results (types.intern t types.Bool 0 0)
  } else if lex.same word "std.clipboard.device.open" then {
    push args (types.intern t types.Ref (types.intern t types.Cap (types.capability "Clipboard") 0) 0)
    let payload = types.intern t types.Array octet 0
    push results (types.intern t types.Optional (types.intern t types.Send payload 0) 0)
    push results (types.intern t types.Optional (types.intern t types.Receive payload 0) 0)
  } else if lex.same word "std.crypto.aes" then {
    push args bytes
    push args bytes
    push results (types.intern t types.Fixed octet 16)
  } else if lex.same word "std.crypto.ghashmul" then {
    let wide = types.intern t types.U64 0 0
    for _ in 0..4 { push args wide }
    push results (types.intern t types.Fixed wide 2)
  } else {
    types.fail t "unknown builtin declaration"
    return 0
  }
  types.intern t types.Function (types.list_of t args[0..args.len]) (types.list_of t results[0..results.len])
}

type Initializer = rec member u32, cursor int, end int

-- Type each constant in its own scope before folding it. Follow
-- reads in program order, including reads before a bad unit or
-- binary operand. An earlier dependency failure wins over the
-- saved error. The runtime leaf walk has no program list.
-- The read mark tracks active (1), completed (2) and queued (3) declarations.
-- Reuse a checked global's reads at its first reference.
-- Its calls already have their own selected instances.
-- A type demands its counts when first named. Follow the bound
-- declaration, never the expanded fields of a specialization.
fn constants q ref Queue, graph ref buffer Vertex, t ref types.Table, tree ref types.Source, b ref bind.Bindings, s ref snapshot.Snapshot, sites ref buffer Call, calls ref buffer u32, pins ref buffer arr 32 byte, bodies slice Body = {
  for index in t.reads { t.values[int index].mark = 0 }
  if t.error.len == 0 then {
    let count = if tree.program.len == 0 then tree.definitions.len else tree.program.len
    for i in 0..count {
      let index = if tree.program.len == 0 then i else int tree.program[i]
      let d = tree.nodes[int tree.definitions[index].node]
      if d.kind == parse.Constant && !byte_constant tree d && t.values[index].state != fold.NEW then push t.reads (u32 index)
    }
  }
  var stack = buffer Initializer
  var depth = save stack 0 Initializer { end = t.reads.len }
  var message = t.error
  var code = t.code
  var member = t.member
  var statement = t.statement
  var subject = t.subject
  var expected = t.expected
  var actual = t.actual
  while depth != 0 {
    let item = stack[depth - 1]
    if item.cursor == item.end then {
      if depth != 1 then {
        let decl = tree.nodes[int tree.definitions[int item.member].node]
        if decl.kind == parse.Constant && (t.values[int item.member].mark != 2 || tree.nodes[int decl.b].kind == parse.Name && tree.input.tokens[int tree.nodes[int decl.b].token].kind == lex.Lower) then {
          t.member = item.member
          t.statement = 1
          fold.constant t tree decl
          if t.error.len != 0 then {
            let expr = tree.nodes[int decl.b]
            if expr.kind == parse.Name then t.subject = expr.token
            if lex.same t.error[0..t.error.len] "integer constant overflow" then {
              trim t.error
              t.actual = field_type t tree decl 0
              types.reject t 10 "integer constant overflow"
            }
          }
          if t.error.len != 0 && !types.collect t then return
        }
        t.values[int item.member].mark = 2
      }
      depth = depth - 1
      continue
    }
    stack[depth - 1].cursor = item.cursor + 1
    let index = t.reads[item.cursor]
    let data = tree.nodes[int tree.definitions[int index].node]
    let state = t.values[int index].mark
    if state != 0 then {
      if state == 1 && data.kind == parse.Constant then {
        trim t.error
        t.member = index
        t.statement = 1
        if let path = t.cycles then {
          var first = depth - 1
          while first > 1 && stack[first].member != index { first = first - 1 }
          let start = u32 path.len
          for entry in stack[first..depth] {
            push path entry.member
            t.values[int entry.member].mark = 2
          }
          types.detail t 17 "constant contains itself" start 0 (u32 path.len)
        } else types.reject t 17 "constant contains itself"
        if !types.collect t then return
        continue
      }
      continue
    }
    if depth > 64 then {
      trim t.error
      t.member = stack[depth - 1].member
      t.statement = 1
      types.reject t 4 "definitions nest deeper than 64"
      return
    }
    if data.kind == parse.Persist || data.kind == parse.Global && data.b == 0 || data.kind == parse.Constant && byte_constant tree data then {
      t.values[int index].mark = 2
      continue
    }
    t.values[int index].mark = 1
    trim t.error
    t.code = 0
    let cached = s.definitions[int index].mark
    if data.kind == parse.Global && cached != 0 then {
      let body_info = bodies[int cached - 1]
      depth = save stack depth Initializer { index, int body_info.read, int body_info.stop }
      continue
    }
    let start = t.reads.len
    if data.kind == parse.Type then {
      types.demand t tree index
    } else body q graph t tree { member = index } b s sites calls pins None
    let check_fold = data.kind == parse.Constant && t.code == 8 && t.expected != 0 && t.actual != 0 && numeric (outer t t.expected).kind
    if types.collect_type t then {
      if check_fold then {
        let target = field_type t tree data 0
        let expr = tree.nodes[int data.b]
        if expr.kind == parse.Binary then {
          for part in 0..2 {
            let id = if part == 0 then expr.a else expr.b
            if tree.nodes[int id].kind == parse.Binary then {
              let _ = fold.numeric t tree id 0 (outer t target).kind true
              if t.error.len != 0 then break
            }
          }
        }
        let overflow = lex.same t.error[0..t.error.len] "integer constant overflow"
        trim t.error
        t.code = 0
        if overflow then {
          types.detail t 10 "integer constant overflow" 0 0 target
          let _ = types.collect t
        }
      }
      t.values[int index].mark = 2
      continue
    }
    if t.error.len != 0 then {
      message = t.error
      code = t.code
      member = t.member
      statement = t.statement
      subject = t.subject
      expected = t.expected
      actual = t.actual
      depth = 0
    }
    depth = save stack depth Initializer { index, start, t.reads.len }
  }
  t.error = message
  t.code = code
  t.member = member
  t.statement = statement
  t.subject = subject
  t.expected = expected
  t.actual = actual
}

-- A named child may have reached a shared global before its parent.
-- Break ties in the executable's own declaration order.
-- A named child can reach a shared root before the parent.
-- Finish checking recursion across both, then let the executable
-- walk name the overflowing store in the parent's own order.
-- Non-generic functions have one type per expression in the
-- source tree. Specializations may disagree on the same node.
-- Ownership follows ordinary type checking.
-- Placement needs just functions. A check report also names
-- literal blocks, in the same graph, including their own calls,
-- and gets just those this program reaches, in the order it does.
-- The synthetic edge for a block has no caller or predecessor.
-- Preserve its suspension flag for the check report.
-- The check of a tree's declarations also reads the signature of a function
-- that was refused for having no body, and ranks each function by the
-- definition in whose turn its body is checked: its own, or that of an
-- earlier caller.
fn check q ref Queue, t ref types.Table, tree ref types.Source, b ref bind.Bindings, s ref snapshot.Snapshot, sites ref buffer Call, calls ref buffer u32, pins ref buffer arr 32 byte, executable slice u32, fields ref buffer u32, schemas ref buffer hash.Identity, functions ref buffer u16, messages ref buffer 256 u32, inferred opt view u32 = {
  var bodies = buffer Body
  var graph = buffer Vertex
  if t.error.len != 0 then {
    constants q graph t tree b s sites calls pins bodies[0..0]
    return
  }
  let start = t.items.len
  if let _ = inferred then {
    let entry = tree.nodes[int tree.definitions[s.root].node]
    if entry.kind == parse.Function then routes.begin t tree entry
  }
  var before_signatures = 0
  if let issues = t.issues then before_signatures = issues.len
  q.clock = clock_type t tree b s
  for member in tree.program {
    let d = tree.definitions[int member]
    let decl = tree.nodes[int d.node]
    if decl.kind == parse.Global || decl.kind == parse.Persist then q.has_globals = true
    if decl.kind != parse.Function || decl.c != 0 then continue
    let name = tree.input.source[d.name..d.end]
    if q.declarations && d.ns != 1 && !belongs name "std." then {
      t.member = member
      t.statement = 0
      let _ = types.declared t tree decl
      if t.error.len != 0 && !types.collect_type t then return
      if let issues = t.issues then before_signatures = issues.len
      continue
    }
    let sig = types.declared t tree decl
    if t.error.len != 0 then return
    let explicit = resolve.typed_device name
    let expected = if !explicit && belongs name "std.mailbox." then {
      mailbox_signature t tree name[12..name.len] sig
    } else if !explicit && belongs name "std.atomic." || lex.same name "std.blit" then {
      system_signature t q.clock name
    } else if belongs name "std.instance." then {
      instance_signature t name
    } else if storage_builtin name then {
      storage_signature t tree name sig
    } else device_signature t name
    if sig != expected then {
      t.member = member
      t.statement = 0
      types.mismatch t "wrong builtin signature" expected sig
      if !types.collect t then return
    }
  }
  if let issues = t.issues then { if issues.len != before_signatures then return }
  var rank = u16 0
  let total = if executable.len == 0 then tree.program.len else executable.len
  for k in 0..total {
    let member = if executable.len == 0 then tree.program[k] else executable[k]
    if tree.nodes[int tree.definitions[int member].node].kind == parse.Global then {
      s.definitions[int member].position = rank
      rank = rank + 1
    }
  }
  q.used = calls.len
  var order = buffer u16
  var head = 0
  var next = 0
  var cursor = 0
  var demanded = buffer u32
  var stack = buffer Body
  var depth = 0
  while t.error.len == 0 {
    let remaining, demand = discover stack depth graph[0..graph.len] s tree.nodes sites[0..sites.len] t demanded order false
    depth = remaining
    var global_id = demand
    if global_id == 0 && head == order.len then {
      while next < q.functions.len {
        let vertex_id = int q.functions[next].vertex - 1
        next = next + 1
        while graph.len < q.count { push graph Vertex { } }
        if graph[vertex_id].color != 0 then continue
        graph[vertex_id].color = 1
        graph[vertex_id].parent = u16 next
        push order (u16 vertex_id)
        break
      }
      if head == order.len then {
        global_id = pending q t tree s
        if global_id == 0 then {
          if next < q.functions.len then continue
          if t.error.len != 0 || cursor == s.definitions.len then break
          let d = s.definitions[cursor]
          if d.roles & resolve.PROGRAM != 0 && d.mark == 0 then {
            if !types.recovering t || checked_program_target t tree d then {
              let _ = program q t tree s cursor false
            }
          }
          cursor = cursor + 1
          continue
        }
      }
    }
    if global_id != 0 then {
      initializer q graph t tree b s sites calls pins (global_id - 1) bodies inferred
      if t.error.len == 0 then depth = save stack depth bodies[bodies.len - 1]
      continue
    }
    let v = graph[int order[head]]
    head = head + 1
    if v.site != 0 then continue
    let i = int v.parent - 1
    let f = q.functions[i]
    if tree.definitions[int f.member].unresolved then {
      types.fail t "unresolved source name"
      return
    }
    q.active = f.vertex
    q.functions[i].first = sites.len
    if q.declarations then {
      let generic = f.arity != 0 || tree.definitions[int f.member].deferred
      let current = if q.cursor == 0 then f.member else tree.program[q.cursor - 1]
      q.functions[i].rank = if !generic && f.member < current then f.member else current
    }
    let start_slot = q.used
    let first_vertex = s.definitions[int f.member].reverse
    let prior = if first_vertex == 0 then u32 0 else graph[int first_vertex - 1].last
    let begin = if prior == 0 then u32 t.reads.len else bodies[int prior - 1].read
    t.read_cursor = begin
    t.recording_body = true
    let first_use = t.uses.len
    t.first_type = u32 t.concrete.len
    let first_loan = u32 t.loans.len
    q.functions[i].first_operand = u32 t.operands.len
    t.function = u32 i + 1
    body q graph t tree f b s sites calls pins inferred
    let _ = types.collect_type t
    t.function = 0
    q.functions[i].end_operand = u32 t.operands.len
    let checks = finish_uses t first_use
    t.recording_body = false
    if prior != 0 && t.read_cursor != bodies[int prior - 1].stop && t.error.len == 0 then types.fail t "inconsistent global reads"
    for data in t.reads[int begin..int t.read_cursor] { t.values[int data].mark = 0 }
    push bodies Body { u32 q.functions[i].first, u32 sites.len, begin, t.read_cursor, t.first_type, u32 t.concrete.len, checks, first_loan, u32 t.loans.len }
    if prior == 0 then s.definitions[int f.member].reverse = f.vertex
    q.functions[i].body = u32 bodies.len
    graph[int f.vertex - 1].last = u32 bodies.len
    q.active = 0
    q.functions[i].end = sites.len
    selections q calls (int tree.definitions[int f.member].node) i start_slot
    while graph.len < q.count { push graph Vertex { } }
    depth = save stack depth bodies[bodies.len - 1]
  }
  constants q graph t tree b s sites calls pins bodies[0..bodies.len]
  if t.error.len == 0 && executable.len != 0 then {
    executable_order graph[0..graph.len] s tree.nodes executable sites[0..sites.len] bodies[0..bodies.len] t demanded order stack
  }
  for i in 0..graph.len { if graph[i].color == 0 then push order (u16 i) }
  var reached = buffer u16
  if t.error.len == 0 && t.check_only then {
    var read = buffer u32
    executable_order graph[0..graph.len] s tree.nodes tree.program sites[0..sites.len] bodies[0..bodies.len] t read reached stack
  }
  trim t.variables
  types.normalize t tree start
  let refused = types.collect_type t
  types.validate t tree
  if t.error.len == 0 && !refused then cycles graph[0..graph.len] t tree sites[0..sites.len] q order[0..order.len]
  if let issues = t.issues then {
    var partial = false
    for issue in issues { if types.stage issue < 3 then partial = true }
    if partial then {
      validate.signatures t tree q fields
      return
    }
  }
  if let errors = t.output then { if errors.len != 0 then return }
  if t.excess_store || q.declarations || t.error.len != 0 then return
  for i in 0..t.uses.len {
    let item = t.uses[i]
    if item.kind != Suspension then continue
    if item.ty != 0 && graph[int item.ty - 1].effects & SUSPENDS == 0 then {
      t.uses[i].token = 0
      t.uses[i].ordinal = 0
    }
    t.uses[i].ty = 0
  }
  let values = t.layouts
  if t.error.len != 0 then return
  select_live q s sites[0..sites.len]
  placement.definitions q t tree fields executable demanded[0..demanded.len] schemas values messages
  if t.error.len == 0 && schemas.len != 0 then {
    let ns = s.spaces[s.definitions[s.root].ns]
    placement.keys t tree tree.input.source[ns.start..ns.end] schemas[0..schemas.len]
  }
  if t.error.len != 0 then return
  if q.functions.len == 0 then {
    placement.finish q t graph[0..graph.len]
    return
  }
  starts q t tree graph[0..graph.len] sites[0..sites.len] order[0..order.len]
  if t.error.len == 0 then placement_order q t tree graph[0..graph.len] sites[0..sites.len] order[0..order.len] functions
  for i in 0..functions.len { q.functions[int functions[i]].rank = u32 i + 1 }
  place_copies q t tree graph[0..graph.len]
  var effects = buffer u64
  if t.error.len == 0 then placement.parameters q t tree fields values messages functions[0..functions.len] bodies[0..bodies.len] effects
  if t.error.len != 0 then return
  if t.uses.len != 0 then {
    for k in 0..total {
      let member = if executable.len == 0 then tree.program[k] else executable[k]
      let d = s.definitions[int member]
      if d.reverse != 0 && d.roles & resolve.LIVE != 0 && tree.nodes[int d.node].kind == parse.Global then {
        let init = bodies[int d.reverse - 1]
        placement.results q t tree init (-1) effects
        var stacks = 0
        if init.first_use != 0 then placement.uses t tree fields values messages member init.first_use stacks
        if t.error.len != 0 then return
      }
    }
  }
  if let issues = t.issues then { if issues.len != 0 then return }
  if let errors = t.output then { if errors.len != 0 then return }
  placement.finish q t graph[0..graph.len]
  if t.error.len != 0 then {
    unit.application_error t tree
    return
  }
  scrub q t tree graph[0..graph.len] functions[0..functions.len] sites[0..sites.len]
  if pins.len != 0 then select_pins s b
  if t.error.len != 0 then return
  if q.check_only then {
    if t.check_only then {
      trim functions
      for i in reached { push functions i }
    }
    for i in 0..sites.len {
      let e = sites[i]
      if e.caller == 0 && e.target == 0 && e.destination != 0 then sites[i].before = u32 (graph[int e.destination - 1].effects & SUSPENDS)
    }
    return
  }
  let root = q.functions[0]
  let params = t.items[int t.items[int root.signature].plain].a
  if params != 0 && !boot.transferable t.items[int t.items[int params].a].kind then {
    t.member = root.member
    t.statement = 0
    types.reject t 8 "a program needs a body, no result and at most one transferable argument"
    return
  }
  if q.peer_error != 0 then {
    t.member = root.member
    t.statement = q.peer_error
    types.reject t 27 "entry handle already consumed or dropped in a loop"
    return
  }
  if q.unchecked_trim then {
    types.fail t "unsupported trim with buffer borrow"
    return
  }
  shape.finish t
}

fn rebind tree ref types.Source, id u32, locals view Local, slot int, peer bool, dropped byte -> byte = {
  if slot == 0 then return dropped
  let local = ref locals[slot - 1]
  if tree.nodes[int id].kind == parse.Name then {
    local.effect = moves.Effect { replaced = true, read = local.effect.read }
    local.pending_move = 0
  }
  if !peer || local.endpoint == 0 then return dropped
  let bit = byte 1 << local.endpoint
  dropped - (dropped & bit)
}

fn close_branch tracking ref moves.Trace, frame ref Frame, locals view Local, dropped byte, skipped bool -> byte = {
  moves.arm tracking frame locals
  if frame.arg != 0 then {
    frame.dropped_arm = dropped
    return frame.dropped_before
  }
  moves.finish tracking frame locals skipped
  dropped | frame.dropped_arm
}

fn unary_value t ref types.Table, tree ref types.Source, n parse.Node, value u32, all_literal ref bool -> u32 = {
  let kind = (outer t value).kind
  if tree.input.tokens[int n.token].kind == lex.Bang then {
    let boolean = types.intern t types.Bool 0 0
    if kind != types.Bool && kind != types.Never then types.mismatch t "expected a boolean operand" boolean value
    all_literal = false
    return boolean
  } else if span t value != 0 && !copy all_literal then types.detail t 8 "expected a numeric operand" 0 0 value else if !numeric kind then types.detail t 8 "expected numeric operands" n.token 0 value
  value
}

fn binary_value t ref types.Table, tree ref types.Source, n parse.Node, frame ref Frame, op lex.Kind, value u32, all_literal ref bool -> u32 = {
  let literal = copy all_literal
  all_literal = literal && frame.literal && op != lex.And && op != lex.Or && !comparison op
  if frame.arg == n.a then binary t tree op n.token value frame.param literal frame.literal frame.expected else binary t tree op n.token frame.param value frame.literal literal frame.expected
}

fn begin_prefix q ref Queue, graph ref buffer Vertex, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, frame ref Frame, n parse.Node, ordinals slice u32, calls ref buffer u32 -> u32, bool = {
  let op = tree.input.tokens[int n.token].kind
  if op == lex.Spawn then {
    if n.flags != 1 then suspend q graph t s
    let target = start_call t tree n
    if t.error.len != 0 then return 0, false
    if n.flags == 3 then {
      store q t frame.node Programs
      frame.arg = target.b
      return program_head tree target, false
    }
    begin_call q t tree frame target 0 ordinals calls
    return 0, false
  }
  if op != lex.Try && op != lex.Copy && op != lex.Ref then types.fail t "unsupported expression in specialization"
  n.a, op == lex.Copy
}

-- A builtin can visit its operand next, complete immediately, or
-- fall through to ordinary call and argument checking.
fn begin_builtin q ref Queue, graph ref buffer Vertex, t ref types.Table, tree ref types.Source, s ref snapshot.Snapshot, fnc Function, frame ref Frame, n parse.Node, edges ref buffer Call, calls ref buffer u32, pins ref buffer arr 32 byte, context u32, access ref Access, ordinals slice u32 -> u32, u32 = {
  let word = types.spelling tree tree.nodes[int n.a]
  if bind.record_call word then store q t 0 Writes
  if lex.same word "yield" || lex.same word "send" || lex.same word "recv" then suspend q graph t s
  if lex.same word "binary" || lex.same word "bedrock" then {
    let decl = tree.nodes[int tree.definitions[int fnc.member].node]
    check_operand t tree word fnc decl frame.node n
    return n.b, 0
  }
  if lex.same word "prog" || lex.same word "sourceof" then {
    let value = operand q pins s t tree word n.b
    if t.error.len == 0 && lex.same word "prog" then program_site q t tree s graph edges calls frame.node
    return 0, value
  }
  if operand_call t tree frame word n context then return n.b, 0
  if lex.same word "print" then {
    if t.items[int context].kind != types.Unit then types.reject t 8 "print is a statement"
    if boot.count tree n.b > 32 then types.detail t 9 "more than 32 print arguments" 0 32 (boot.count tree n.b)
  } else if lex.same word "arr" || lex.same word "buffer" then {
    let value = empty t tree frame.node
    access.expires = true
    access.temporary = true
    type_word q t tree ordinals calls n.b 0 value
    return 0, value
  }
  0, 0
}

fn loop_escape t ref types.Table, tree ref types.Source, stack view Frame, n parse.Node, tracking ref moves.Trace, locals slice Local -> u32 = {
  let i = loop_depth tree stack
  if i <= 0 then {
    types.reject t 20 (if n.kind == parse.Break then "break outside a loop" else "continue outside a loop")
    return 0
  }
  moves.loop_exit tracking t stack[i - 1] locals false
  if n.kind == parse.Break then stack[i - 1].broke = true
  types.intern t types.Never 0 0
}

fn unary_input t ref types.Table, tree ref types.Source, n parse.Node, id u32, context u32 -> u32, u32 = {
  if tree.input.tokens[int n.token].kind == lex.Bang then return 0, types.intern t types.Bool 0 0
  let inner, negative = resolve.signed_atom tree.nodes tree.input id
  if inner.kind != parse.Integer && inner.kind != parse.Decimal || inner.a != 0 then return 0, hint t context
  literal t tree inner context negative, 0
}

fn begin_condition t ref types.Table, tree ref types.Source, frame ref Frame, n parse.Node, value u32, access Access, place Place, locals view Local, start int, facts ref buffer Narrowing, before int, statement bool -> u32, int, int = {
  var count = start
  var narrowed = before
  if n.kind == parse.IfLet then {
    option_binding t tree n value access locals count narrowed frame.before_scope
    if t.error.len != 0 then return 0, count, narrowed
    count = count + 1
  } else narrowed = narrow t tree n value place access count facts narrowed
  if n.kind == parse.Assert then return 0, count, narrowed
  let reverse = !statement && resolve.literal tree.nodes tree.input n.b && !resolve.literal tree.nodes tree.input n.c
  frame.arg = if reverse then n.b else n.c
  if reverse then {
    if n.kind == parse.IfLet then {
      let _ = close_bindings t locals[count - 1..count] "unused binding" (-1) 0 0
    }
    count = start
    narrowed = frame.narrowed
  }
  frame.expected = if statement then types.intern t types.Unit 0 0 else frame.param
  frame.read = frame.read && n.c != 0
  (if reverse then n.c else n.b), count, narrowed
}

fn preserves_place kind parse.Kind -> bool = kind == parse.Field || kind == parse.If || kind == parse.Assert || kind == parse.Index
fn preserves_literal kind parse.Kind -> bool = kind == parse.Unary || kind == parse.Binary || kind == parse.If || kind == parse.IfLet || kind == parse.Match || kind == parse.Select || kind == parse.Block

fn finish_handle q ref Queue, t ref types.Table, tree ref types.Source, stack slice Frame, locals view Local, frame ref Frame, word str, arg u32, value u32, peer bool -> u32, byte = {
  let result = handle_value t tree locals word arg value
  if lex.same word "lend" then moves.offer t tree stack locals arg frame.held
  if peer && lex.same word "drop" then return result, consume q t tree stack locals arg
  result, 0
}

fn print_argument q ref Queue, t ref types.Table, tree ref types.Source, b ref bind.Bindings, s ref snapshot.Snapshot, edges ref buffer Call, frame ref Frame, locals slice Local, value u32, access Access, targets ref buffer types.Kind, first int -> int = {
  var top = first
  if value != 0 then {
    let arg = tree.nodes[int frame.arg]
    if arg.kind != parse.String && !string_constant tree arg then frame.param = 1
    top = save targets top (printable t tree frame arg locals value access)
    frame.arg = arg.next
  }
  if frame.arg != 0 then return top
  if frame.param != 0 || top == frame.mark then {
    for i in frame.mark..top { implicit q t tree b s edges (resolve.printer targets[i]) }
    implicit q t tree b s edges "printflush"
  }
  frame.mark
}
