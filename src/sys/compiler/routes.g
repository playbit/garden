-- A channel pair shares a placement across its two endpoints, clones
-- and function calls. Node zero denotes an endpoint visible to Bedrock.
-- Keep binding tokens separate from expression nodes, since local slots
-- are reused across scopes.
-- A field links its base to its value by name. A channel pair has
-- no field node (part zero) and carries its payload type instead.
type Field = rec base u32, token u32, part u32

fn begin g ref types.Table, tree ref types.Source, entry parse.Node = {
  for n in tree.nodes {
    if n.kind != parse.Call then continue
    let head = tree.nodes[int n.a]
    if head.kind != parse.Name || tree.refs[int head.token] != 0 || !lex.same (types.spelling tree head) "channel" then continue
    for i in 0..tree.nodes.len + tree.input.tokens.len { push g.parents (u32 i) }
    var param = entry.a
    while param != 0 {
      let p = tree.nodes[int param]
      g.parents[tree.nodes.len + int p.token] = 0
      param = p.next
    }
    return
  }
}

fn root g ref types.Table, id u32 -> u32 = {
  var i = id
  while g.parents[int i] != i {
    let next = g.parents[int i]
    g.parents[int i] = g.parents[int next]
    i = next
  }
  i
}

fn join g ref types.Table, a u32, b u32 -> bool = {
  let x = root g a
  let y = root g b
  if x == y then return false
  if x < y then g.parents[int y] = x else g.parents[int x] = y
  true
}

fn name tree ref types.Source, locals slice instance.Local, n parse.Node -> u32 = {
  let slot = instance.local_slot tree locals n
  if slot >= 0 then return u32 tree.nodes.len + locals[slot].token
  let def = fold.declaration tree n
  if def < 0 then 0 else tree.definitions[def].node
}

-- An attachment or an argument passed through a system interface.
fn argument g ref types.Table, tree ref types.Source, call u32, id u32, ty types.Type = {
  let n = resolve.invocation tree.nodes tree.nodes[int call]
  let head = tree.nodes[int n.a]
  let member = fold.declaration tree head
  if member >= 0 then {
    let d = tree.nodes[int tree.definitions[member].node]
    if d.c != 0 then {
      var p = d.a
      var arg = n.b
      while p != 0 && arg != id {
        arg = tree.nodes[int arg].next
        p = tree.nodes[int p].next
      }
      if p != 0 then {
        let _ = join g id (u32 tree.nodes.len + tree.nodes[int p].token)
        return
      }
    }
  } else {
    let word = types.spelling tree head
    if lex.same word "drop" || lex.same word "trim" then return
    if lex.same word "push" then {
      let _ = join g n.b id
      let _ = join g n.b call
      return
    }
    if lex.same word "recv" then {
      if ty.kind == types.Receive && instance.contains g tree ty.a instance.Handles then {
        let _ = join g call id
      }
      return
    }
    if lex.same word "send" then {
      if id != n.b then { let _ = join g n.b id }
      return
    }
    if lex.same word "clone" || lex.same word "Some" then {
      let _ = join g call id
      return
    }
  }
  let _ = join g id 0
}

-- A global's full name parses as a field, so take it as its operand.
fn trace g ref types.Table, tree ref types.Source, stack slice instance.Frame, locals slice instance.Local, id u32, value u32 = {
  if value == 0 then return
  let ty = instance.outer g value
  if !instance.contains g tree (if ty.kind == types.Ref then ty.a else value) instance.Handles then return
  let n = types.operand tree id
  if n.kind == parse.Name then {
    if ty.kind == types.Optional && lex.same (types.spelling tree n) "None" then return
    let _ = join g id (name tree locals n)
  } else if n.kind == parse.Field then {
    push g.projections Field { n.a, n.token, id }
  } else if n.kind == parse.Call || ty.kind == types.Task && n.kind == parse.Prefix then {
    let member = fold.declaration tree tree.nodes[int (resolve.invocation tree.nodes n).a]
    if member >= 0 then {
      let d = tree.definitions[member].node
      let _ = join g id (if tree.nodes[int d].c == 0 then u32 0 else d)
    }
  }
  let def = tree.definitions[int g.member].node
  if stack.len == 0 then {
    let _ = join g id def
    return
  }
  let frame = stack[stack.len - 1]
  let p = tree.nodes[int frame.node]
  match p.kind {
    parse.Let => {
      var binding = p.a
      while binding != 0 {
        let b = tree.nodes[int binding]
        let _ = join g id (u32 tree.nodes.len + b.token)
        binding = b.next
      }
    }
    parse.Assign => if id == p.b then {
      let lhs = types.operand tree p.a
      let _ = join g id (if lhs.kind == parse.Name then name tree locals lhs else p.a)
    }
    parse.Call => if !frame.local_call || frame.call.vertex == 0 then argument g tree frame.node id ty
    parse.Construct => push g.projections Field { frame.node, frame.subject, id }
    parse.Return => {
      var i = if p.b == 0 then stack.len else 0
      while i != 0 && !stack[i - 1].callbacks { i = i - 1 }
      let _ = join g id (if i == 0 then def else stack[i - 1].arg)
    }
    parse.Block => if n.next == 0 then { let _ = join g id frame.node }
    parse.IfLet | parse.For => if p.a == id then {
      let _ = join g id (u32 tree.nodes.len + p.token)
    } else {
      let _ = join g id frame.node
    }
    parse.Prefix => if p.flags == 1 then argument g tree frame.node id ty else if p.flags == 2 || p.flags == 3 then {
      if p.flags == 2 then argument g tree frame.node id ty
      let _ = join g id 0
    } else {
      let _ = join g id frame.node
    }
    parse.Match => if id == p.a then {
      var arm = p.b
      while arm != 0 {
        var binding = tree.nodes[int arm].a
        while binding != 0 {
          let b = tree.nodes[int binding]
          let _ = join g id (u32 tree.nodes.len + b.token)
          binding = b.next
        }
        arm = tree.nodes[int arm].next
      }
    } else {
      let _ = join g id frame.node
    }
    parse.Select => if id == tree.nodes[int frame.arg].c then { let _ = join g id frame.node }
    parse.Multi | parse.Index | parse.If | parse.Await => { let _ = join g id frame.node }
    _ => { }
  }
}

-- A projection sees the matching constructor field, including after
-- assignment. Exposing a record exposes every field. Each successful
-- union reduces the number of distinct places, including nested ones.
-- A pair records its payload type in place of a field token.
-- Unbuffered messages can keep endpoints private, but an opaque
-- grant in the same record requires Bedrock for every attachment.
fn finish g ref types.Table, tree ref types.Source, fields slice u32 = {
  var message = buffer bool
  for _ in 0..g.parents.len { push message false }
  for f in g.projections {
    if f.part != 0 then continue
    let item = instance.outer g f.token
    if item.kind == types.Named then {
      for j in 0..int item.count {
        let field = instance.outer g fields[int item.first + j]
        let part = if field.kind == types.Optional then instance.outer g field.a else field
        if part.kind == types.Cap || part.kind == types.Cell || part.kind == types.Program then {
          let _ = join g f.base 0
          break
        }
      }
    }
  }
  var changed = true
  while changed {
    changed = false
    for f in g.projections { if f.part == 0 then message[int (root g f.base)] = true }
    for i in 0..g.projections.len {
      let f = g.projections[i]
      if f.part == 0 then continue
      let base = root g f.base
      if base == 0 || message[int base] then {
        if join g f.part base then changed = true
        continue
      }
      for j in 0..i {
        let prior = g.projections[j]
        if prior.part == 0 || root g prior.base != base then continue
        if !lex.same (parse.spelling tree.input (int f.token)) (parse.spelling tree.input (int prior.token)) then continue
        if join g f.part prior.part then changed = true
        break
      }
    }
  }
  for i in 1..tree.nodes.len { let _ = root g (u32 i) }
}

-- A call through a block parameter stays in the same cell. Follow
-- each actual to the literal's named (or implicit) parameter and
-- the block result to the call, before expanding the body.
fn callback g ref types.Table, tree ref types.Source, call u32, site u32 = {
  let literal = tree.nodes[int site]
  let _ = join g call site
  var arg = tree.nodes[int call].b
  var param = literal.a
  while arg != 0 {
    let token = if param == 0 then literal.token else tree.nodes[int param].token
    let _ = join g arg (u32 tree.nodes.len + token)
    if param == 0 then break
    arg = tree.nodes[int arg].next
    param = tree.nodes[int param].next
  }
}
