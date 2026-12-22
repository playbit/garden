-- For each visible owner save its state before the choice and join
-- consumption across arms. A select evaluates all its heads before any
-- body, even though the checker visits one complete arm at a time.
type Trace = rec paths int, owners buffer Path

type Effect = rec
  moved bool,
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

fn begin q ref Trace, t ref types.Table, frame ref instance.Frame, locals slice instance.Local = {
  frame.paths = q.paths
  for i in 0..locals.len {
    if !owner t locals[i].ty then continue
    q.paths = instance.save q.owners q.paths Path { i, locals[i].effect, Effect { replaced = true } }
  }
}

fn join a Effect, b Effect -> Effect = Effect { a.moved || b.moved, a.read || b.read, a.replaced && b.replaced, a.lent || b.lent }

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
    path.before = locals[path.slot].effect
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
fn use_handle t ref types.Table, tree ref types.Source, stack slice instance.Frame, local ref instance.Local, slot int, id u32 = {
  if !owner t local.ty || stack.len == 0 then return
  let parent = tree.nodes[int stack[stack.len - 1].node]
  if parent.kind == parse.Assign && parent.a == id then return
  if local.effect.moved then {
    types.reject t 27 "handle already moved or dropped"
    return
  }
  if !local.effect.replaced then local.effect.read = true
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
    if local.effect.lent then types.reject t 27 "handle is lent"
  }
  if !drop_call && usage != instance.Move then return
  if !instance.contains t tree local.ty instance.Handles then return
  let enclosing = instance.loop_depth tree stack
  if enclosing < 0 && slot < stack[-enclosing - 1].outer_locals then types.reject t 27 "handle moved in a block"
  if enclosing > 0 && slot < stack[enclosing - 1].outer_locals then types.reject t 27 "handle moved in a loop"
  if local.pending_move != 0 then {
    types.reject t 27 "handle already supplied to constructor"
    return
  }
  var depth = stack.len
  while depth > 0 {
    depth = depth - 1
    let n = tree.nodes[int stack[depth].node]
    if n.kind == parse.Construct then {
      local.pending_move = stack[depth].node
      return
    }
    if n.kind == parse.Prefix && tree.input.tokens[int n.token].kind == lex.Try then continue
    if n.kind != parse.Call || tree.refs[int tree.nodes[int n.a].token] != 0 || !lex.same (types.spelling tree tree.nodes[int n.a]) "Some" then break
  }
  local.effect.moved = true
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
    if left.read && right.moved then types.reject t 27 "use of moved handle after evaluation"
    if left.read && right.lent && !path.before.lent then types.reject t 27 "handle is lent"
    let lent = if left.read || left.replaced then left.lent else right.lent
    locals[path.slot].effect = Effect { left.moved || !left.replaced && right.moved, right.read || !right.replaced && left.read, right.replaced || left.replaced, lent }
  }
  q.paths = frame.paths
}

-- Later fields can borrow an earlier handle. Transfer the captured
-- owner only after evaluating the last field.
fn constructed id u32, locals view instance.Local = {
  for i in 0..locals.len {
    if locals[i].pending_move == id then {
      locals[i].pending_move = 0
      locals[i].effect.moved = true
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
      if t.recording_body then push t.uses instance.Use { t.statement, u16 frame.call.bindings[0], instance.MailboxMessage, false }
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
    if locals[path.slot].effect.lent != path.before.lent then types.reject t 27 "handle changes loan state in a loop"
  }
  if done then q.paths = frame.paths
}
