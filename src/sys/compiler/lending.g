-- A call reads a variable-size value where its caller has it. The caller
-- makes a copy for the call only if the call could change the value there
-- first, or its callee writes it. lang/roots.c arg_copied makes the same
-- decision, so that both compilers place the same data stacks (docs/lang.md
-- 3, "Data stacks").

-- Set on the argument's node: its caller copies it. A generic body can
-- hold the mark for one of its instances only. The others then copy too.
-- A prefix keeps its own flags and is a new value, except for a try.
const COPIED byte = 128

-- Set on the synthetic let of an inlined call: the parameter
-- names the argument's own storage.
const LENT byte = 64

-- Set on a value parameter's node, or a block's for an implicit one:
-- the body writes the parameter through a view (keep). Its caller passes
-- a new value or a copy, since its own value must not change.
const KEPT byte = 32

-- No argument of the call can write to the local at slot. No block runs,
-- and each writable reference visibly names something else, which holds no
-- reference into that local, in a tuple either. A global and a reference
-- parameter do not.
fn apart t ref types.Table, tree ref types.Source, locals slice instance.Local, inputs int, first u32, params u32, slot int -> bool = {
  var arg = first
  var list = params
  while arg != 0 && list != 0 {
    let param = t.items[int list]
    let kind = instance.payload_kind t param.a
    if kind == types.Function then return false
    let writes = kind == types.Ref || kind == types.View || t.items[int param.a].variable || instance.contains t tree param.a instance.TupleRoots
    if writes then {
      let name = root tree arg
      if name == 0 then return false
      let other = instance.local_slot tree locals tree.nodes[int name]
      if other == slot then return false
      if other >= 0 then {
        let ty = locals[other].ty
        let passed = other < inputs && (instance.reference t ty || instance.borrows t ty)
        if !passed && (instance.reference t ty || instance.contains t tree ty instance.TupleRoots) then return false
      }
    }
    arg = tree.nodes[int arg].next
    list = param.b
  }
  true
}

-- The innermost name of a place, or zero.
fn root tree ref types.Source, node u32 -> u32 = {
  var id = node
  loop {
    let n = tree.nodes[int id]
    if n.kind == parse.Name then return id
    if n.kind != parse.Field && n.kind != parse.Index && n.kind != parse.Prefix then return 0
    id = n.a
  }
}

-- A new value has no other name. A local needs its fellow arguments
-- apart, since a view writes to a let too. A var also needs a result of
-- fixed size, since a larger one could be the var on its way back into
-- itself. A field of a reference, and a global, can change.
fn lends t ref types.Table, tree ref types.Source, locals slice instance.Local, inputs int, node u32, first u32, signature u32 -> bool = {
  var id = node
  var part = false
  loop {
    let n = tree.nodes[int id]
    let token = tree.input.tokens[int n.token].kind
    match n.kind {
      parse.Call | parse.Construct | parse.Await => return !part
      parse.Field => part = true
      parse.Prefix => if token != lex.Try then return token == lex.Copy && !part
      parse.Name => {
        if token == lex.Upper then return true
        let slot = instance.local_slot tree locals n
        if slot < 0 then return false
        let local = locals[slot]
        if instance.reference t local.ty || part && instance.contains t tree local.ty instance.Roots then return false
        if local.binding == instance.Var && grows t tree signature then return false
        return apart t tree locals inputs first t.items[int signature].a slot
      }
      _ => return false
    }
    id = n.a
  }
}

-- The function can return a variable-size value.
fn grows t ref types.Table, tree ref types.Source, signature u32 -> bool = {
  var output = t.items[int signature].b
  while output != 0 {
    let item = t.items[int output]
    if t.items[int item.a].variable || instance.contains t tree item.a instance.VariableSize then return true
    output = item.b
  }
  false
}

-- The place at node is written through a view. Mark each value parameter
-- whose storage it may lie in. A choice may be any of its places. One
-- sibling waits for each nested form, and 64 nest.
fn keep tree ref types.Source, locals slice instance.Local, node u32 = {
  var waiting = arr 64 u32
  var top = 0
  var id = node
  loop {
    let n = tree.nodes[int id]
    var next = u32 0
    match n.kind {
      parse.Name => {
        let slot = instance.local_slot tree locals n
        if slot >= 0 && locals[slot].node != 0 then {
          let formal = int locals[slot].node
          tree.nodes[formal].flags = tree.nodes[formal].flags | KEPT
        }
      }
      parse.Field | parse.Index => next = n.a
      parse.Prefix => if tree.input.tokens[int n.token].kind == lex.Try then next = n.a
      parse.If | parse.IfLet => {
        next = n.b
        if n.c != 0 then {
          waiting[top] = n.c
          top = top + 1
        }
      }
      parse.Match => next = n.b
      parse.Select => next = n.a
      parse.Arm | parse.Case => {
        next = if n.kind == parse.Arm then n.b else n.c
        if n.next != 0 then {
          waiting[top] = n.next
          top = top + 1
        }
      }
      parse.Block => {
        next = n.b
        while next != 0 && tree.nodes[int next].next != 0 { next = tree.nodes[int next].next }
      }
      _ => { }
    }
    if next == 0 then {
      if top == 0 then return
      top = top - 1
      next = waiting[top]
    }
    id = next
  }
}

fn kept tree ref types.Source, formal u32 -> bool = tree.nodes[int formal].flags & KEPT != 0

fn formal tree ref types.Source, first u32, index int -> u32 = {
  var id = first
  for _ in 0..index { id = tree.nodes[int id].next }
  id
}

-- A new value, which only this argument names.
fn fresh tree ref types.Source, node u32 -> bool = {
  var n = tree.nodes[int node]
  while n.kind == parse.Prefix {
    let token = tree.input.tokens[int n.token].kind
    if token != lex.Try then return token == lex.Copy
    n = tree.nodes[int n.a]
  }
  n.kind == parse.Call || n.kind == parse.Construct || n.kind == parse.Await
}

-- An argument that is not copied is either a local's own storage
-- or a new value, which is built on a stack of the caller's.
fn place tree ref types.Source, node u32 -> bool = {
  var n = tree.nodes[int node]
  while n.kind == parse.Field || n.kind == parse.Prefix && tree.input.tokens[int n.token].kind == lex.Try {
    n = tree.nodes[int n.a]
  }
  n.kind == parse.Name && tree.refs[int n.token] > 0x80000000
}

fn marked tree ref types.Source, node u32 -> u32 = {
  var id = node
  loop {
    let n = tree.nodes[int id]
    if n.kind != parse.Prefix then return id
    if tree.input.tokens[int n.token].kind != lex.Try then return 0
    id = n.a
  }
}

fn mark tree ref types.Source, node u32 = {
  let id = int (marked tree node)
  if id != 0 then tree.nodes[id].flags = tree.nodes[id].flags | COPIED
}

fn copied tree ref types.Source, node u32 -> bool = tree.nodes[int (marked tree node)].flags & COPIED != 0
