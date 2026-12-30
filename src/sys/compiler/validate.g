-- A declaration is allocated before its children, and the next one after
-- them. A frozen program is not parsed in the order of its definitions.
fn end tree ref types.Source, member int -> int = {
  var i = int tree.definitions[member].node + 1
  while i < tree.nodes.len && !declares tree.nodes[i].kind { i = i + 1 }
  i
}

fn declares kind parse.Kind -> bool = kind == parse.Function || kind == parse.Global || kind == parse.Type || kind == parse.Constant || kind == parse.Persist

-- What a cell or a program that starts with root holds: ordinary
-- dependencies, including the printers selected by resolution. A cell of
-- this program also runs the initializer of each of its globals. A prog
-- operand starts another program and has its own storage. A cell that a
-- definition only spawns has a table of its own, and is followed when all
-- is asked for. A block counts where it is written, also when the function
-- that takes it never calls it.
fn child tree ref types.Source, b ref bind.Bindings, root int, cell bool, all bool, seen view bool, pending ref buffer int = {
  push pending root
  seen[root] = true
  if cell then {
    for member in tree.program {
      let d = tree.definitions[int member]
      if seen[int member] || d.roles & resolve.LIVE == 0 || tree.nodes[int d.node].kind != parse.Global then continue
      push pending (int member)
      seen[int member] = true
    }
  }
  var i = 0
  while i < pending.len {
    let member = pending[i]
    let d = tree.definitions[member]
    for j in 0..d.count {
      let edge = b.edges[int d.edge + j]
      let target = int edge.target
      if seen[target] || edge.roles & resolve.LIVE == 0 || !all && only_spawned tree member target then continue
      push pending target
      seen[target] = true
    }
    i = i + 1
  }
}

-- Whether a definition names another only to start a cell or a program.
fn only_spawned tree ref types.Source, member int, target int -> bool = {
  var spawns = 0
  for n in tree.nodes[int tree.definitions[member].node..end tree member] {
    if n.kind == parse.Prefix && n.flags == 2 && spawned tree n == target || started tree n == target then spawns = spawns + 1
  }
  if spawns == 0 then return false
  for n in tree.nodes[int tree.definitions[member].node..end tree member] {
    if (n.kind == parse.Name || n.kind == parse.Field) && fold.declaration tree n == target then spawns = spawns - 1
  }
  spawns == 0
}

-- The definition that a call of prog names, or -1. The parser gives a
-- spawn prog such a call too.
fn started tree ref types.Source, n parse.Node -> int = {
  if n.kind != parse.Call then return -1
  let head = tree.nodes[int n.a]
  if head.kind != parse.Name || tree.refs[int head.token] != 0 || !lex.same (types.spelling tree head) "prog" then return -1
  fold.declaration tree (types.operand tree n.b)
}

-- Whether a call works on the private records of the default store.
fn record_call tree ref types.Source, node parse.Node -> bool = {
  if node.kind != parse.Call then return false
  let callee = tree.nodes[int node.a]
  if callee.kind != parse.Name || tree.refs[int callee.token] != 0 then return false
  let op = types.spelling tree callee
  op.len >= 6 && lex.same op[0..6] "record" && bind.declarable op
}

-- How many of a call's first arguments name storage that it writes.
fn written word str -> int = if lex.same word "commit" then 0x40000000 else if lex.same word "moveobj" then 2 else if lex.same word "openobj" || lex.same word "newobj" then 1 else 0

-- The definition that a spawn starts, or -1.
fn spawned tree ref types.Source, n parse.Node -> int = {
  let call = resolve.invocation tree.nodes n
  var head = if n.flags == 3 then tree.nodes[int call.a].b else call.a
  let given_program = types.operand tree head
  if n.flags == 3 && given_program.kind == parse.Call && lex.same (types.spelling tree tree.nodes[int given_program.a]) "prog" && tree.refs[int tree.nodes[int given_program.a].token] == 0 then head = given_program.b
  fold.declaration tree (types.operand tree head)
}

type Site = rec node int, owner int, target int

-- Frozen definitions are parsed in namespace order, which may
-- differ from their order in the input token stream.
-- Whether the cell has the name it needs. A binding can still be wrong.
fn spawn_site out ref buffer byte, tree ref types.Source, b ref bind.Bindings, n parse.Node, d snapshot.Definition -> bool = {
  let call = resolve.invocation tree.nodes n
  let root = spawned tree n
  if root < 0 then return true
  let fnc = tree.definitions[root]
  if tree.nodes[int fnc.node].kind != parse.Function then return true
  var seen = buffer bool
  for _ in tree.definitions { push seen false }
  var pending = buffer int
  child tree b root (n.flags == 2) true seen[0..seen.len] pending
  var stored = false
  for index in pending {
    let decl = tree.nodes[int tree.definitions[index].node]
    if decl.kind == parse.Persist then stored = true
    if decl.kind != parse.Function && decl.kind != parse.Global then continue
    for node in tree.nodes[int tree.definitions[index].node..end tree index] {
      if node.kind == parse.Prefix && node.flags == 3 || record_call tree node then stored = true
    }
  }
  for i in 0..seen.len { seen[i] = false }
  pending = buffer int
  child tree b root (n.flags == 2) false seen[0..seen.len] pending
  var spaces = buffer u32
  for i in 0..tree.program.len + pending.len {
    let index = if i < tree.program.len then int tree.program[i] else pending[i - tree.program.len]
    let decl = tree.nodes[int tree.definitions[index].node]
    if !seen[index] || decl.kind != parse.Persist || decl.b == 0 then continue
    let key = parse.spelling tree.input (int decl.b)
    var found = false
    for token in spaces {
      if lex.same key (parse.spelling tree.input (int token)) then found = true
    }
    if !found then push spaces decl.b
  }
  let original = tree.nodes[int n.a]
  let named = original.kind == parse.Call && original.b != call.b
  let given = if named then types.spelling tree tree.nodes[int original.b] else ""
  let full = tree.input.source[fnc.name..fnc.end]
  var end = full.len
  while end > 0 && full[end - 1] != 46 { end = end - 1 }
  if end != 0 then end = end - 1
  var start = end
  while start > 0 && full[start - 1] != 46 { start = start - 1 }
  let word = if named then given[1..given.len - 1] else full[start..end]
  let kind = if n.flags == 3 then "spawn prog " else "spawn cell "
  let stmt = unit.statement tree.input d (int n.token)
  if named && !stored || stored && !named && (word.len == 0 || word.len > 63) then {
    unit.site out "E030" tree.input d stmt
    parse.put out "Persistent "
    parse.put out kind
    parse.put out full
    if named then {
      push out 32
      parse.put out given
      parse.put out " names a cell that keeps no persistent root\n"
    } else if word.len == 0 then {
      parse.put out " names its cell, and the root namespace has no word for it: write "
      parse.put out kind
      parse.put out full
      parse.put out " \"name\"\n"
    } else {
      parse.put out " names its cell by "
      parse.put out word
      parse.put out ", longer than a spawn's name of 63 bytes\n"
    }
    return false
  }
  var mask = u32 0
  var binding = n.b
  while binding != 0 {
    let item = tree.nodes[int binding]
    let name = types.spelling tree item
    var bit = u32 0
    for i in 0..spaces.len {
      if lex.same name (parse.spelling tree.input (int spaces[i])) then bit = u32 1 << u32 i
    }
    if bit == 0 || mask & bit != 0 then {
      unit.site out "E030" tree.input d stmt
      parse.put out "Persistent "
      parse.put out word
      parse.put out " has an unused or repeated binding "
      parse.put out name
      push out 10
      return true
    }
    mask = mask | bit
    binding = item.next
  }
  for i in 0..spaces.len {
    let space = parse.spelling tree.input (int spaces[i])
    let supplied = mask & u32 1 << u32 i != 0
    var writes = false
    for site in tree.nodes {
      if site.kind != parse.Call || site.b == 0 then continue
      let op = tree.nodes[int site.a]
      if op.kind != parse.Name || tree.refs[int op.token] != 0 || !seen[types.member tree.definitions op.token] then continue
      var left = written (types.spelling tree op)
      var arg = site.b
      while arg != 0 && left != 0 {
        let param = types.operand tree arg
        var base = param
        while base.kind == parse.Field || base.kind == parse.Index {
          base = types.operand tree base.a
        }
        let dest = fold.declaration tree base
        if dest >= 0 then {
          let obj = tree.nodes[int tree.definitions[dest].node]
          if obj.kind == parse.Persist && obj.b != 0 && lex.same space (parse.spelling tree.input (int obj.b)) then writes = true
        }
        arg = param.next
        left = left - 1
      }
    }
    if supplied && !writes then continue
    unit.site out "E030" tree.input d stmt
    parse.put out "Persistent "
    parse.put out word
    parse.put out (if supplied then " writes " else " needs ")
    parse.put out space
    push out 10
    return true
  }
  true
}

-- A program that a spawn names is another executable. Its storage is
-- settled before the last checks of the one that spawns it. Take the
-- programs as they are defined, and stop after the first that a spawn is
-- wrong about.
fn spawned_programs out ref buffer byte, tree ref types.Source, b ref bind.Bindings, q ref instance.Queue = {
  var live = buffer bool
  for _ in tree.definitions { push live false }
  for f in q.functions { if f.live then live[int f.member] = true }
  var sites = buffer Site
  for owner in 0..live.len {
    if !live[owner] then continue
    let first = int tree.definitions[owner].node
    for i in first..end tree owner {
      if tree.nodes[i].kind == parse.Prefix && tree.nodes[i].flags == 3 then push sites Site { i, owner, spawned tree tree.nodes[i] }
    }
  }
  for target in 0..live.len {
    for i in 0..sites.len {
      let site = sites[sites.len - 1 - i]
      if site.target == target then {
        let _ = spawn_site out tree b tree.nodes[site.node] tree.definitions[site.owner]
      }
    }
    if out.len != 0 then return
  }
}

-- Qualified type words are looked up just like ordinary names.
-- If the word denotes a value, the next operand is already an argument.
fn type_operand out ref buffer byte, tree ref types.Source, d snapshot.Definition, n parse.Node = {
  let head = tree.nodes[int n.a]
  if head.kind != parse.Name || tree.refs[int head.token] != 0 || n.b == 0 then return
  let name = types.spelling tree head
  let arg = types.operand tree n.b
  if !resolve.typed name arg.next || arg.kind != parse.Name then return
  let owner = fold.declaration tree arg
  if owner < 0 || tree.nodes[int tree.definitions[owner].node].kind == parse.Type then return
  let stmt = unit.statement tree.input d (int head.token)
  unit.site out "E005" tree.input d stmt
  parse.put out "UnknownType \""
  parse.put out (types.spelling tree arg)
  parse.put out "\" is a definition here, not a type\n"
  if arg.next == 0 then return
  let value = tree.nodes[int arg.next]
  if value.kind == parse.Name && tree.refs[int value.token] == 0 && resolve.builtin (types.spelling tree value) then {
    unit.site out "E015" tree.input d stmt
    parse.put out "Escape "
    parse.put out (types.spelling tree value)
    parse.put out " is a function, not a value\n"
  }
  let limit = if lex.same name "load" then u32 2 else u32 1
  if boot.count tree arg.next > limit then {
    unit.site out "E009" tree.input d stmt
    parse.put out "Arity "
    parse.put out name
    parse.put out " has too many arguments\n"
  }
}

-- An arm must name the variant of the subject. If it resolves
-- elsewhere its payload names do not enter the arm's scope.
fn match_names out ref buffer byte, tree ref types.Source, d snapshot.Definition, n parse.Node = {
  let value = tree.nodes[int n.a]
  if value.kind != parse.Name || tree.refs[int value.token] <= 0x80000000 then return
  let id = tree.refs[tree.input.tokens.len + int value.token]
  if int id >= tree.nodes.len then return
  let param = tree.nodes[int id]
  if param.kind != parse.Parameter then return
  let nominal = tree.nodes[int param.a]
  if nominal.kind != parse.NamedType then return
  let owner = fold.declaration tree nominal
  if owner < 0 then return
  let def = tree.definitions[owner]
  let body = tree.nodes[int tree.nodes[int def.node].a]
  if body.kind != parse.Enumeration then return
  let stmt = unit.statement tree.input d (int n.token)
  var cursor = n.b
  while cursor != 0 {
    let arm = tree.nodes[int cursor]
    cursor = arm.next
    if arm.c == 0 then continue
    let head = tree.nodes[int arm.c]
    if head.kind != parse.Name || head.a != 0 || fold.declaration tree head == owner then continue
    let word = types.spelling tree head
    var variant = body.a
    while variant != 0 && !lex.same word (types.spelling tree tree.nodes[int variant]) {
      variant = tree.nodes[int variant].next
    }
    if variant == 0 then continue
    unit.site out "E008" tree.input d stmt
    parse.put out "Type "
    parse.put out word
    parse.put out " does not name "
    parse.put out tree.input.source[def.name..def.end - (types.spelling tree nominal).len]
    parse.put out word
    parse.put out " here\n"
    var binding = arm.a
    while binding != 0 {
      let label = tree.nodes[int binding]
      for i in int label.token + 1..tree.input.tokens.len {
        if tree.input.tokens[i].kind == lex.End || cursor != 0 && i >= int tree.nodes[int cursor].token then break
        if tree.refs[i] > 0x80000000 && tree.refs[tree.input.tokens.len + i] == binding then {
          unit.site out "E007" tree.input d stmt
          parse.put out "Unresolved "
          parse.put out (types.spelling tree label)
          parse.put out " (pending)\n"
        }
      }
      binding = label.next
    }
    unit.site out "E012" tree.input d stmt
    parse.put out "NonExhaustive "
    parse.put out (types.spelling tree nominal)
    parse.put out " missing "
    parse.put out word
    push out 10
  }
}

fn names out ref buffer byte, tree ref types.Source, standalone bool = {
  for n in tree.nodes {
    if n.kind != parse.Call && n.kind != parse.Match && n.kind != parse.Integer && n.kind != parse.Decimal then continue
    let d = tree.definitions[types.member tree.definitions n.token]
    if d.roles & resolve.LIVE == 0 then continue
    if standalone && n.kind != parse.Match then continue
    if n.kind == parse.Match then match_names out tree d n else if n.kind == parse.Call then {
      if d.deferred && d.roles & resolve.CALLED == 0 then continue
      type_operand out tree d n
      let head = types.operand tree n.a
      let target = fold.declaration tree head
      if head.kind != parse.Name || target < 0 || tree.nodes[int tree.definitions[target].node].kind != parse.Constant then continue
      unit.site out "E008" tree.input d (unit.statement tree.input d (int head.token))
      parse.put out "Type "
      parse.put out (types.spelling tree head)
      parse.put out " is not a function\n"
    } else if n.a != 0 then {
      let target = fold.declaration tree tree.nodes[int n.a]
      if target < 0 then continue
      let unit_decl = tree.definitions[target]
      if tree.nodes[int unit_decl.node].kind == parse.Constant then continue
      unit.site out "E010" tree.input d (unit.statement tree.input d (int n.token))
      parse.put out "Literal "
      parse.put out tree.input.source[unit_decl.name..unit_decl.end]
      parse.put out " is no unit: a unit is a constant of a number\n"
    }
  }
}

-- When earlier failures prevent placement, still finish independent
-- type declarations and expand the concrete types of valid signatures.
fn signatures t ref types.Table, tree ref types.Source, q ref instance.Queue, fields ref buffer u32 = {
  for member in tree.program {
    let decl = tree.nodes[int tree.definitions[int member].node]
    if decl.kind != parse.Type then continue
    let body = tree.nodes[int decl.a]
    if body.kind != parse.Constructor && body.kind != parse.Fixed then continue
    t.member = member
    t.statement = 0
    let _ = types.read t tree decl.a 0
    if t.code == 25 then {
      var first = member
      var node = body
      for _ in 0..64 {
        if node.kind == parse.Fixed then node = tree.nodes[int node.b] else if node.kind == parse.Constructor then node = tree.nodes[int node.a] else if node.kind == parse.NamedType then {
          let index = fold.declaration tree node
          if index < 0 || index == int member then break
          if index < int first then first = u32 index
          node = tree.nodes[int tree.nodes[int tree.definitions[index].node].a]
        } else break
      }
      if first == member then {
        t.member = member
        t.actual = types.intern t types.Alias tree.definitions[int member].node 0
        let _ = types.collect t
      } else {
        t.error = buffer 128 byte
        t.code = 0
        t.actual = 0
      }
    } else if t.error.len != 0 then {
      t.error = buffer 128 byte
      t.code = 0
    }
  }
  for f in q.functions {
    t.member = f.member
    t.statement = 0
    types.expand t tree fields f.signature
    if t.code == 4 then { let _ = types.collect t }
    if t.error.len != 0 then return
  }
}

fn waits t ref types.Table, f instance.Function = {
  for i in int f.first_use - 1..t.uses.len {
    let item = t.uses[i]
    if item.kind == instance.Suspension then {
      var id = item.token
      while id != 0 {
        let loan = t.loans[int id - 1]
        if loan.shrinking && loan.definition != 0 && loan.token != 0 then {
          t.statement = item.statement
          t.member = f.member
          types.detail t 22 "suspended borrow" loan.definition loan.token 0
          let _ = types.collect t
        }
        id = loan.live
      }
      id = item.ordinal
      while id != 0 {
        let loan = t.loans[int id - 1]
        if loan.shrinking && loan.definition != 0 then {
          t.statement = item.statement
          t.member = f.member
          let position = if loan.token == u32 item.stacks then u32 loan.argument + 1 else u32 0
          types.detail t 22 "suspended borrow" loan.definition 0 position
          let _ = types.collect t
        }
        id = loan.live
      }
    }
    if item.last then break
  }
}

-- The function a call is in. The vertex of a block names no function,
-- so take the first of those that the block is written in.
fn caller q ref instance.Queue, edge instance.Call, member u32 -> u32 = {
  for i in 0..q.functions.len { if q.functions[i].vertex == u32 edge.caller then return u32 i + 1 }
  for i in 0..q.functions.len {
    if q.functions[i].live && q.functions[i].member == member then return u32 i + 1
  }
  0
}

fn suspensions tree ref types.Source, t ref types.Table, q ref instance.Queue, edges slice instance.Call = {
  var concurrent = false
  for edge in edges {
    let n = tree.nodes[int edge.node]
    if n.kind == parse.Prefix && n.flags == 1 && edge.target != 0 then {
      let target = q.functions[int edge.target - 1]
      if target.shrinking && target.definition != 0 then {
        let index = types.member tree.definitions n.token
        t.member = u32 index
        t.function = caller q edge t.member
        t.statement = u32 (unit.statement tree.input tree.definitions[index] (int n.token))
        types.detail t 21 "coroutine result" target.definition 0 0
        let _ = types.collect t
      }
      concurrent = true
    }
  }
  if concurrent then {
    for i in 0..q.functions.len {
      let f = q.functions[i]
      t.function = u32 i + 1
      if f.live && f.first_use != 0 then waits t f
    }
    t.function = 0
  }
}
