-- For each visible owner save its state before the choice and join
-- consumption across arms. A select evaluates all its heads before any
-- body, even though the checker visits one complete arm at a time.
type Trace = rec paths int, owners buffer Path

type Effect = rec
  moved bool,
  consumed u32,
  read bool,
  replaced bool,
  lent bool

type Path = rec slot int, before Effect, after Effect

fn owner t ref types.Table, ty u32 -> bool = {
  var item = instance.outer t ty
  loop {
    match item.kind {
      types.Optional | types.Fixed | types.Array | types.Bound | types.Buffer | types.Packed => item = instance.outer t item.a
      types.Named | types.Tuple | types.Send | types.Receive | types.Cell | types.Task | types.Cap | types.Program | types.Opened => return true
      _ => return false
    }
  }
}

-- A view moves too, with the owner that it was mapped from.
fn begin q ref Trace, t ref types.Table, frame ref instance.Frame, locals slice instance.Local = {
  frame.paths = q.paths
  for i in 0..locals.len {
    if !owner t locals[i].ty && !instance.borrows t locals[i].ty then continue
    q.paths = instance.save q.owners q.paths Path { i, locals[i].effect, Effect { replaced = true } }
  }
}

fn join a Effect, b Effect -> Effect = Effect { a.moved || b.moved, (if a.moved then a.consumed else b.consumed), a.read || b.read, a.replaced && b.replaced, a.lent || b.lent }

fn arm q ref Trace, frame ref instance.Frame, locals view instance.Local = {
  for i in frame.paths..q.paths {
    let path = ref q.owners[i]
    let local = ref locals[path.slot]
    path.after = join path.after local.effect
    local.effect = path.before
  }
}

-- Save the effects of the heads so far and check each body on
-- its own. Apply the joined body effects after the final head.
fn body q ref Trace, frame ref instance.Frame, locals view instance.Local = {
  for i in frame.paths..q.paths {
    let path = ref q.owners[i]
    path.before = if frame.optional_send then join path.before locals[path.slot].effect else locals[path.slot].effect
    locals[path.slot].effect = Effect { lent = path.before.lent }
  }
}

fn finish q ref Trace, frame ref instance.Frame, locals view instance.Local, skipped bool = {
  for i in frame.paths..q.paths {
    let path = q.owners[i]
    locals[path.slot].effect = if skipped then join path.after path.before else path.after
  }
  q.paths = frame.paths
}

-- Field traversal can instantiate a generic. Leave unused records
-- to placement so its first diagnostic stays at the declaration.
fn overwrite t ref types.Table, tree ref types.Source, stack slice instance.Frame, local instance.Local = {
  for frame in stack {
    let n = tree.nodes[int frame.node]
    if n.kind == parse.Prefix && n.flags == 3 && frame.param != 0 && frame.access.token == local.token then {
      types.detail t 27 "assignment drops handle" local.token 0 0
      let _ = types.collect t
    }
  }
}

-- A nested subscript evaluates the outer index before the inner
-- range. Its bounds may still need a handle after the index runs.
fn uses_bound tree ref types.Source, node u32, name str -> bool = {
  var work = buffer u32
  push work node
  var top = 1
  while top > 0 {
    top = top - 1
    let n = tree.nodes[int work[top]]
    if n.kind == parse.Name && lex.same name (types.spelling tree n) then return true
    if n.kind == parse.Field || n.kind == parse.Prefix then top = instance.save work top n.a
    if n.kind == parse.Binary || n.kind == parse.Range || n.kind == parse.Index then {
      top = instance.save work top n.a
      top = instance.save work top n.b
    }
  }
  false
}

-- Whether a value of this type is built where it stays. A slice is
-- copied there.
fn built_there t ref types.Table, tree ref types.Source, ty u32 -> bool = instance.contains t tree ty instance.VariableSize || instance.contains t tree ty instance.InlineSlice

-- An assignment to such a place closes the old handles first. The new
-- value cannot use the binding that holds the place then, except in a
-- field of a record of the same type that is copied there.
fn rebuilding t ref types.Table, tree ref types.Source, stack slice instance.Frame, locals slice instance.Local, slot int = {
  for i in 0..stack.len {
    let frame = stack[i]
    let n = tree.nodes[int frame.node]
    if n.kind != parse.Assign || frame.param == 0 || int (instance.binding_of tree locals tree.nodes[int n.a]) != slot + 1 then continue
    let target = instance.outer t frame.param
    let ty = if target.kind == types.Ref then target.a else frame.param
    if !built_there t tree ty || !instance.contains t tree ty instance.Handles then continue
    if i + 1 < stack.len && stack[i + 1].node == n.b && tree.nodes[int n.b].kind == parse.Construct then {
      let made = stack[i + 1]
      let held = instance.outer t ty
      if held.kind == types.Named && t.items[int made.call.signature].a == held.a then {
        var field = made.fields
        while field != 0 && tree.nodes[int field].token != made.subject {
          field = tree.nodes[int field].next
        }
        if field != 0 && !built_there t tree (instance.field_type t tree tree.nodes[int field] held.b) then continue
      }
    }
    types.detail t 27 "old handle in initializer" locals[slot].token 0 0
    let _ = types.collect t
    return
  }
}

fn check_held t ref types.Table, tree ref types.Source, stack slice instance.Frame, local ref instance.Local, moving bool = {
  if !instance.contains t tree local.ty instance.Handles then return
  for i in 0..stack.len {
    let frame = stack[i]
    let n = tree.nodes[int frame.node]
    if n.kind == parse.Prefix && n.flags == 3 && frame.param != 0 && frame.access.token == local.token && moving then {
      types.detail t 27 "form needs handle" local.token 0 0
      return
    }
    if n.kind == parse.Index && moving && (frame.access.token == local.token || tree.nodes[int n.a].kind == parse.Index && uses_bound tree tree.nodes[int n.a].b (instance.local_name tree local.token)) then {
      types.detail t 27 "handle already moved or dropped" local.token 0 t.statement
      return
    }
  }
}

-- A failed expression may have consumed a handle before its argument
-- type was checked. Leave subsequent ownership checks to a clean pass.
fn use_handle t ref types.Table, tree ref types.Source, stack slice instance.Frame, local ref instance.Local, slot int, id u32 = {
  let view_only = !owner t local.ty
  if view_only && !instance.borrows t local.ty || stack.len == 0 then return
  if let issues = t.issues then {
    if issues.len > 0 && issues[issues.len - 1].member == t.member && issues[issues.len - 1].code == 8 then return
  }
  let parent = tree.nodes[int stack[stack.len - 1].node]
  if parent.kind == parse.Assign && parent.a == id then return
  if local.effect.moved then {
    t.subject = local.token
    t.actual = local.effect.consumed
    types.reject t 27 "handle already moved or dropped"
    let _ = types.collect t
    return
  }
  if !local.effect.replaced then local.effect.read = true
  if view_only then return
  let _, usage = instance.destination t tree stack id local.ty false (types.intern t types.Unit 0 0)
  let drop_call = parent.kind == parse.Call && tree.refs[int tree.nodes[int parent.a].token] == 0 && lex.same (types.spelling tree tree.nodes[int parent.a]) "drop"
  let item = instance.outer t local.ty
  if item.kind == types.Cap && (item.a == types.capability "Memory" || item.a == types.capability "Display") then {
    if parent.kind == parse.Await && tree.nodes[int parent.a].next == 0 then {
      if !local.effect.lent || local.offered != 0 then types.reject t 27 "await needs a lent binding"
      local.effect.lent = false
      return
    }
    if drop_call && local.offered == 0 then local.effect.lent = false
    if local.effect.lent then types.detail t 27 "handle is lent" local.token 0 0
  }
  check_held t tree stack local (drop_call || usage == instance.Move)
  if !drop_call && usage != instance.Move then return
  if !instance.contains t tree local.ty instance.Handles then return
  let enclosing = instance.loop_depth tree stack
  if enclosing < 0 && slot < stack[-enclosing - 1].outer_locals then types.detail t 27 "handle moved in a block" local.token 0 (if drop_call then 1 else 0)
  if enclosing > 0 && slot < stack[enclosing - 1].outer_locals then types.detail t 27 "handle moved in a loop" local.token 0 (if drop_call then 1 else 0)
  let _ = types.collect t
  if local.pending_move != 0 then {
    t.subject = local.token
    t.actual = local.effect.consumed
    types.reject t 27 "handle already moved or dropped"
    let _ = types.collect t
    return
  }
  var depth = stack.len
  while depth > 0 {
    depth = depth - 1
    let n = tree.nodes[int stack[depth].node]
    if n.kind == parse.Construct then {
      if !instance.owns_field tree stack then break
      local.pending_move = stack[depth].node
      local.effect.consumed = t.statement
      return
    }
    if n.kind == parse.Prefix && tree.input.tokens[int n.token].kind == lex.Try then continue
    if n.kind != parse.Call || tree.refs[int tree.nodes[int n.a].token] != 0 || !lex.same (types.spelling tree tree.nodes[int n.a]) "Some" then break
  }
  local.effect.moved = true
  local.effect.consumed = t.statement | (if drop_call then u32 0x80000000 else 0)
}

-- Type checking needs the target first. At runtime the right hand
-- side runs before a field or index expression computes its address.
-- Record whether that expression needs the incoming handle and
-- whether every path replaces it, then apply it after the RHS.
fn target q ref Trace, t ref types.Table, frame ref instance.Frame, locals view instance.Local = {
  begin q t frame locals
  for i in frame.paths..q.paths {
    let path = q.owners[i]
    locals[path.slot].effect = Effect { lent = path.before.lent }
  }
}

fn address q ref Trace, frame ref instance.Frame, locals view instance.Local = {
  for i in frame.paths..q.paths {
    let path = ref q.owners[i]
    path.after = locals[path.slot].effect
    locals[path.slot].effect = path.before
  }
}

fn apply q ref Trace, t ref types.Table, frame ref instance.Frame, locals view instance.Local = {
  for i in frame.paths..q.paths {
    let path = q.owners[i]
    let left = path.after
    let right = locals[path.slot].effect
    if left.read && right.moved then {
      t.subject = locals[path.slot].token
      t.actual = right.consumed
      types.reject t 27 "handle already moved or dropped"
      let _ = types.collect t
    }
    if left.read && right.lent && !path.before.lent then types.detail t 27 "handle is lent" locals[path.slot].token 0 0
    let lent = if left.read || left.replaced then left.lent else right.lent
    locals[path.slot].effect = Effect { left.moved || !left.replaced && right.moved, (if left.moved then left.consumed else right.consumed), right.read || !right.replaced && left.read, right.replaced || left.replaced, lent }
  }
  q.paths = frame.paths
}

-- A later field can borrow the handle that its in clause names. Transfer
-- each captured owner only after evaluating the last field. A result keeps
-- what is mapped, so there the views stay as they are.
fn constructed t ref types.Table, tree ref types.Source, frame ref instance.Frame, locals view instance.Local, leaves bool = {
  for i in 0..locals.len {
    if locals[i].pending_move == frame.node then {
      locals[i].pending_move = 0
      locals[i].effect.moved = true
      if leaves then holds.transfer t tree frame locals (i + 1)
    }
  }
}

-- Reserve an offer while the remaining fields are evaluated. Only
-- its enclosing send can make the reservation available to await.
-- A loan always goes through Bedrock. Check the entire payload,
-- including siblings of the loan, even for a local channel.
fn offer t ref types.Table, tree ref types.Source, stack slice instance.Frame, locals view instance.Local, arg u32, held u32 = {
  if t.error.len != 0 then return
  let slot = instance.local_slot tree locals tree.nodes[int arg]
  if slot < 0 then return
  for i in 0..stack.len {
    let frame = stack[stack.len - i - 1]
    let n = tree.nodes[int frame.node]
    if n.kind == parse.Construct then continue
    if n.kind != parse.Call then break
    if frame.send && !frame.device then {
      if t.recording_body then push t.uses (instance.use_site t.statement frame.call.bindings[0] instance.Message)
      instance.shrink t tree locals (slot + 1) 0 0 held 0 0
      locals[slot].effect.lent = true
      locals[slot].offered = frame.node
      if t.parents.len != 0 then { let _ = routes.join t n.b 0 }
      return
    }
    if !lex.same (types.spelling tree tree.nodes[int n.a]) "Some" then break
  }
  types.reject t 27 "lend belongs in the value of send"
}

fn sent node u32, locals view instance.Local = {
  for i in 0..locals.len { if locals[i].offered == node then locals[i].offered = 0 }
}

fn loop_exit q ref Trace, t ref types.Table, frame ref instance.Frame, locals slice instance.Local, done bool = {
  for i in frame.paths..frame.end_paths {
    let path = q.owners[i]
    if locals[path.slot].effect.lent != path.before.lent then types.detail t 27 "handle changes loan state in a loop" locals[path.slot].token 0 0
  }
  if done then q.paths = frame.paths
}
