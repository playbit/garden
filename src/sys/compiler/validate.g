-- A declaration is allocated before its children. Limit the walks
-- for a single program to the syntax of its live definitions.
fn end tree ref types.Source, member int -> int = if member + 1 == tree.definitions.len then tree.nodes.len else int tree.definitions[member + 1].node

-- A cell spawn has the requirements of the selected child. Traverse
-- ordinary dependencies, including the printers selected by resolution.
-- A prog operand starts another program and has its own storage.
fn child tree ref types.Source, b ref bind.Bindings, root int, seen view bool, pending ref buffer int = {
  push pending root
  seen[root] = true
  var i = 0
  while i < pending.len {
    let d = tree.definitions[pending[i]]
    for j in 0..d.count {
      let edge = b.edges[int d.edge + j]
      let target = int edge.target
      if seen[target] || edge.roles & resolve.LIVE == 0 then continue
      push pending target
      seen[target] = true
    }
    i = i + 1
  }
}

-- Frozen definitions are parsed in namespace order, which may
-- differ from their order in the input token stream.
fn spawn_site out ref buffer byte, tree ref types.Source, b ref bind.Bindings, n parse.Node, d snapshot.Definition = {
  let call = resolve.invocation tree.nodes n
  let head = if n.flags == 3 then tree.nodes[int call.a].b else call.a
  let root = fold.declaration tree (types.operand tree head)
  if root < 0 then return
  let fnc = tree.definitions[root]
  if tree.nodes[int fnc.node].kind != parse.Function then return
  var seen = buffer bool
  for _ in tree.definitions { push seen false }
  var pending = buffer int
  child tree b root seen[0..seen.len] pending
  var stored = false
  var spaces = buffer u32
  for index in pending {
    let decl = tree.nodes[int tree.definitions[index].node]
    if decl.kind == parse.Function then {
      let first = int tree.definitions[index].node + 1
      for node in tree.nodes[first..tree.nodes.len] {
        if node.kind == parse.Function || node.kind == parse.Global || node.kind == parse.Type || node.kind == parse.Constant || node.kind == parse.Persist then break
        if node.kind == parse.Prefix && node.flags == 3 then stored = true
        if node.kind != parse.Call then continue
        let callee = tree.nodes[int node.a]
        if callee.kind != parse.Name then continue
        let op = types.spelling tree callee
        if op.len >= 6 && lex.same op[0..6] "record" && bind.declarable op && tree.refs[int callee.token] == 0 then stored = true
      }
    }
    if decl.kind != parse.Persist then continue
    stored = true
    if decl.b == 0 then continue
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
    return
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
      return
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
      if op.kind != parse.Name || tree.refs[int op.token] != 0 || !lex.same (types.spelling tree op) "commit" then continue
      if !seen[types.member tree.definitions op.token] then continue
      var arg = site.b
      while arg != 0 {
        let param = types.operand tree arg
        let dest = fold.declaration tree param
        if dest >= 0 then {
          let obj = tree.nodes[int tree.definitions[dest].node]
          if obj.kind == parse.Persist && obj.b != 0 && lex.same space (parse.spelling tree.input (int obj.b)) then writes = true
        }
        arg = param.next
      }
    }
    if supplied && !writes then continue
    unit.site out "E030" tree.input d stmt
    parse.put out "Persistent "
    parse.put out word
    parse.put out (if supplied then " writes " else " needs ")
    parse.put out space
    push out 10
    return
  }
}

fn program out ref buffer byte, tree ref types.Source, b ref bind.Bindings, t ref types.Table, q ref instance.Queue = {
  var live = buffer bool
  for _ in tree.definitions { push live false }
  for f in q.functions { if f.live then live[int f.member] = true }
  var events = arr 2 u32
  for owner in 0..live.len {
    if !live[owner] then continue
    let d = tree.definitions[owner]
    for n in tree.nodes[int d.node..end tree owner] {
      if n.kind == parse.Prefix && n.flags >= 2 then spawn_site out tree b n d
      if n.kind == parse.Name then {
        let index = fold.declaration tree n
        if index < 0 then continue
        let decl = tree.nodes[int tree.definitions[index].node]
        if decl.kind != parse.Constant || tree.nodes[int decl.b].kind != parse.Construct then continue
        unit.site out "E036" tree.input d (unit.statement tree.input d (int n.token))
        parse.put out "Prog "
        parse.put out (types.spelling tree n)
        parse.put out ": a constant of a record, which no program reads yet\n"
      }
      if n.kind != parse.Call || n.b == 0 then continue
      let head = tree.nodes[int n.a]
      let member = fold.declaration tree (types.operand tree n.a)
      if member < 0 then continue
      let target = tree.definitions[member]
      let name = tree.input.source[target.name..target.end]
      let kind = if lex.same name "std.input.events" then 1 else if lex.same name "std.display.frames" then 0 else -1
      if kind < 0 then continue
      let rest = tree.refs[tree.input.tokens.len + int head.token]
      let ty = types.read_until t tree n.b 0 rest types.Written
      if t.error.len != 0 || ty == 0 then continue
      let handle = instance.contains t tree ty instance.Handles
      if !handle && events[kind] == 0 then events[kind] = ty
      if !handle && events[kind] == ty then continue
      unit.site out (if handle then "E025" else "E008") tree.input d (unit.statement tree.input d (int head.token))
      parse.put out (if handle then "Schema " else "Type ")
      parse.put out name
      push out 32
      unit.type_name out t tree ty
      if handle then parse.put out " holds a handle, which Bedrock's bytes cannot carry" else {
        parse.put out (if kind == 0 then ": the frame events are " else ": the input events are ")
        unit.type_name out t tree events[kind]
        parse.put out " in this program"
      }
      push out 10
    }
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

-- A variable-size optional needs a destination. Constructions and
-- assignments supply one. Results and ordinary arguments do not.
fn conversion out ref buffer byte, tree ref types.Source, t ref types.Table, d snapshot.Definition, token u32, expected u32, actual u32 = {
  if actual == 0 || expected == 0 then return
  let ty = instance.outer t expected
  if ty.kind != types.Optional && ty.kind != types.Packed then return
  if t.items[int actual].plain != t.items[int ty.a].plain || int ty.plain >= t.layouts.len || t.layouts[int ty.plain].shape == placement.FIXED then return
  unit.site out "E026" tree.input d (unit.statement tree.input d (int token))
  parse.put out "Stacks "
  unit.type_name out t tree actual
  parse.put out " converted to "
  unit.type_name out t tree expected
  parse.put out (if ty.kind == types.Optional then " here needs an explicit Some\n" else " here needs a binding first\n")
}

fn crossing tree ref types.Source, t ref types.Table, fields ref buffer u32, member u32, token u32, value u32 = {
  if value == 0 then return
  let id = t.items[int value].plain
  let ty = t.items[int id]
  if id == 0 || ty.kind == types.Variable then return
  t.member = member
  t.statement = u32 (unit.statement tree.input tree.definitions[int member] (int token))
  placement.mailbox_message t tree fields t.layouts id
  if t.error.len != 0 then { let _ = types.collect t }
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

fn waits t ref types.Table, f instance.Function, owner u32 = {
  let start = if let issues = t.issues then issues.len else 0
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
  if let issues = t.issues then { for j in start..issues.len { issues[j].order = owner } }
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
        t.statement = u32 (unit.statement tree.input tree.definitions[index] (int n.token))
        types.detail t 21 "coroutine result" target.definition 0 0
        let _ = types.collect t
      }
      concurrent = true
    }
  }
  if concurrent then {
    for f in q.functions {
      if !f.live || f.first_use == 0 then continue
      var owner = f.member
      if f.blocks[0] != 0 then {
        for call in edges {
          if u32 call.destination == f.vertex && call.node != 0 then {
            owner = u32 (types.member tree.definitions tree.nodes[int call.node].token)
            break
          }
        }
      }
      waits t f owner
    }
  }
}

-- Suspending bodies are inlined into coroutine entries. Check their
-- transfers before the ordinary functions in declaration order.
fn late_checks out ref buffer byte, tree ref types.Source, t ref types.Table, q ref instance.Queue, fields ref buffer u32, edges slice instance.Call, values slice u32, build bool = {
  var functions = buffer u32
  for _ in tree.definitions { push functions 0 }
  for i in 0..q.functions.len {
    let f = q.functions[i]
    if !f.live then continue
    if !build then continue
    functions[int f.member] = u32 (i + 1)
    let d = tree.definitions[int f.member]
    let decl = tree.nodes[int d.node]
    var id = decl.c
    if tree.nodes[int id].kind == parse.Block then {
      id = tree.nodes[int id].b
      while tree.nodes[int id].next != 0 { id = tree.nodes[int id].next }
    }
    let result = instance.result t f.signature
    let last = tree.nodes[int id]
    if last.kind == parse.If || last.kind == parse.IfLet then {
      conversion out tree t d last.token result values[int last.b]
      conversion out tree t d last.token result values[int last.c]
    } else if id != 0 then conversion out tree t d last.token result values[int id]
    for edge in edges[f.first..f.end] {
      if edge.target == 0 || edge.node == 0 then continue
      let call = tree.nodes[int edge.node]
      if call.kind != parse.Call then continue
      let callee = q.functions[int edge.target - 1]
      var list = t.items[int callee.signature].a
      var arg = call.b
      while arg != 0 && list != 0 {
        let item = t.items[int list]
        conversion out tree t d call.token item.a values[int arg]
        list = item.b
        arg = tree.nodes[int arg].next
      }
    }
  }
  if !build then return
  for pass in 0..2 {
    for member in 0..functions.len {
      let index = functions[member]
      if index == 0 || q.functions[int index - 1].suspends != (pass == 0) then continue
      let d = tree.definitions[member]
      for i in int d.node..end tree member {
        let n = tree.nodes[i]
        if n.kind != parse.Prefix && n.kind != parse.Call then continue
        if n.kind == parse.Prefix then {
          if n.flags < 2 then continue
          var arg = (resolve.invocation tree.nodes n).b
          while arg != 0 {
            crossing tree t fields (u32 member) n.token values[int arg]
            arg = tree.nodes[int arg].next
          }
          continue
        }
        let head = tree.nodes[int n.a]
        if head.kind != parse.Name || tree.refs[int head.token] != 0 then continue
        let word = types.spelling tree head
        if lex.same word "sendraw" then {
          var gift = n.b
          while tree.nodes[int gift].next != 0 { gift = tree.nodes[int gift].next }
          let value = values[int gift]
          if (instance.outer t value).kind == types.Send then crossing tree t fields (u32 member) n.token value
        } else if lex.same word "decode" then {
          let value = (instance.outer t values[i]).a
          let id = t.items[int value].plain
          if id == 0 then continue
          placement.layout t tree fields t.layouts id
          if t.error.len != 0 then return
          let layout = t.layouts[int id]
          let ty = t.items[int id]
          if layout.flags & placement.HANDLE != 0 then {
            t.member = u32 member
            t.statement = u32 (unit.statement tree.input d (int n.token))
            t.actual = value
            types.reject t 25 "decode holds a handle"
            let _ = types.collect t
          } else if layout.shape >= placement.SIZED && ty.kind != types.Array then {
            t.member = u32 member
            t.statement = u32 (unit.statement tree.input d (int n.token))
            t.actual = value
            types.reject t 29 "decode of a variable-size type"
            let _ = types.collect t
          }
        }
      }
    }
  }
}
