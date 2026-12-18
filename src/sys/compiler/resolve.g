-- A binding is a one-based declaration token for globals or a
-- one-based scope slot with the high bit set for locals.
-- Variant references reach the enclosing enum, but keep their own token.
type Op = enum#byte Visit#0 | List#1 | Arguments#2 | Local#3 | Locals#4 | Restore#5 | Callback#6 | Params#7 | TypeArgs#8 | TypeArg#9 | Kind#10

type Task = rec op Op, id u32

type Scope = rec
  memory cap Memory,
  refs view u32 in memory,
  locals arr 4096 u32,
  count int,
  top int,
  current u32,
  reached int,
  work buffer Task

fn create tokens int -> Scope = {
  let memory = try memcreate ((tokens * 4 + 4095) / 4096 * 4096)
  let refs = try map u32 memory
  Scope { memory = memory, refs = refs }
}

fn push_task r ref Scope, op Op, id u32 = {
  if id == 0 && op != Restore then return
  if r.top == r.work.len then push r.work Task { op, id } else r.work[r.top] = Task { op, id }
  r.top = r.top + 1
}

fn reach r ref Scope, s ref snapshot.Snapshot, owner u32 = {
  if owner == 0 then return
  let i = int owner - 1
  if s.definitions[i].mark != r.current then {
    s.definitions[i].mark = r.current
    r.reached = r.reached + 1
  }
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
  reach r s sym.owner
}

-- These spellings have no declaration in a frozen closure. The
-- checker decides whether they are legal in this particular position.
fn intrinsic word str -> bool = {
  if parse.primitive word || parse.constructor word then return true
  if word.len == 1 && lex.upper word[0] then return true
  if lex.same word "Some" || lex.same word "None" then return true
  if bind.declarable word || lex.same word "drop" || lex.same word "load" then return true
  if lex.same word "lend" || lex.same word "clone" || lex.same word "channel" || lex.same word "print" || lex.same word "push" || lex.same word "trim" then return true
  if lex.same word "newobj" || lex.same word "openobj" || lex.same word "moveobj" || lex.same word "objref" || lex.same word "commit" || lex.same word "erasebytes" || lex.same word "decode" then return true
  lex.same word "bedrock" || lex.same word "binary" || lex.same word "sourceof"
}

-- A new definition can take a previously bare builtin's name. The
-- stored form would then have an @ and an edge. A lower-case constant
-- is a unit, visible only after a number.
fn visible r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, word str -> bool = {
  let ns = s.spaces[s.definitions[int r.current - 1].ns]
  var name = arr 584 byte
  var end = ns.end - ns.start
  for i in 0..end { name[i] = input.source[ns.start + i] }
  loop {
    for i in 0..word.len { name[end + i] = word[i] }
    let sym = bind.lookup b s input name[0..end + word.len]
    if sym.owner != 0 then {
      let decl = p.nodes[int s.definitions[int sym.owner - 1].node]
      if decl.kind == parse.Function && decl.c == 0 && end == 0 then return false
      if decl.kind != parse.Constant || lex.upper word[0] || lex.same word "sourceof" then return true
    }
    if end == 0 then return false
    end = end - 1
    while end > 0 && name[end - 1] != 46 { end = end - 1 }
  }
  false
}

-- Stored references are absolute. The parser represents the initial
-- lower-case part of @a.b.value.field as a chain of field selections.
-- Stop at the declaration so the remaining selectors stay fields.
fn reference r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, n parse.Node, call bool -> str = {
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
        reach r s sym.owner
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
  if target != 0 then return ""
  if !intrinsic word then return "unresolved source name"
  if visible r b s p input word then return "expected an absolute source reference"
  if lex.same word "print" then {
    implicit r b s input "printbytes"
    implicit r b s input "printint"
    implicit r b s input "printuint"
    implicit r b s input "printfloat"
    implicit r b s input "printbool"
    implicit r b s input "printflush"
  }
  if call && lex.same word "monotime" then implicit r b s input "MonoTime"
  ""
}

-- A type written as a call argument has no delimiter. Consume just
-- its type words so "load int cap int" still reads the last two
-- operands as values, even if both parameters have type-word names.
fn type_run r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, first u32, counted bool -> u32 = {
  var id = first
  var count = counted
  while id != 0 {
    let n = p.nodes[int id]
    if count && n.kind == parse.Integer then {
      push_task r Visit id
      count = false
      id = n.next
      continue
    }
    if n.kind == parse.Call then {
      push_task r TypeArg id
      return n.next
    }
    if n.kind != parse.Name then return id
    let word = parse.spelling input (int n.token)
    let start = if n.a == 0 then int n.token else int p.nodes[int n.a].token
    if start > 0 && input.tokens[start - 1].kind == lex.Full then {
      push_task r Visit id
      if !count then return n.next
      let t = input.tokens[int n.token]
      let sym = bind.lookup b s input input.source[int input.tokens[start].offset..int t.offset + int t.length]
      if sym.owner == 0 || p.nodes[int s.definitions[int sym.owner - 1].node].kind != parse.Constant then return n.next
      count = false
      id = n.next
      continue
    }
    if n.a != 0 || !parse.constructor word then {
      if !parse.primitive word then push_task r Visit id
      return n.next
    }
    id = n.next
    count = lex.same word "arr" || lex.same word "buffer"
    if lex.same word "cap" && id != 0 then {
      let k = p.nodes[int id]
      if k.kind != parse.Name then return id
      push_task r Kind id
      if !lex.same (parse.spelling input (int k.token)) "prog" then return k.next
      id = k.next
    }
  }
  0
}

fn arguments r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input, head parse.Node, first u32 -> u32 = {
  if first == 0 then return 0
  let tok = int head.token
  if head.kind == parse.Name && r.refs[tok] == 0 then {
    let name = parse.spelling input tok
    let count = lex.same name "arr" || lex.same name "buffer"
    if count || lex.same name "channel" || lex.same name "decode" || lex.same name "load" || lex.same name "map" && p.nodes[int first].next != 0 then return type_run r b s p input first count
  }
  if head.kind == parse.Field then {
    var base = head
    while base.kind == parse.Field { base = p.nodes[int base.a] }
    if base.kind == parse.Name && base.token > 0 && input.tokens[int base.token - 1].kind == lex.Full then {
      let t = input.tokens[tok]
      let name = input.source[int input.tokens[int base.token].offset..int t.offset + int t.length]
      if lex.same name "std.mailbox.split" || lex.same name "std.display.info" || lex.same name "std.display.frames" || lex.same name "std.input.events" || lex.same name "std.atomic.load" then {
        let sym = bind.lookup b s input name
        if sym.owner != 0 then {
          let decl = p.nodes[int s.definitions[int sym.owner - 1].node]
          if decl.kind == parse.Function && decl.c == 0 then return type_run r b s p input first false
        }
      }
    }
  }
  first
}

-- Use a work stack so prefix chains and long statement lists have
-- no effect on the host or guest call stack. A restore task closes
-- exactly the bindings introduced inside one lexical scope.
fn walk r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input -> str = {
  while r.top != 0 {
    r.top = r.top - 1
    let task = r.work[r.top]
    let id = task.id
    if task.op == Restore then {
      r.count = int id
      continue
    }
    let n = p.nodes[int id]
    match task.op {
      List | Arguments | Params | Locals => {
        push_task r task.op n.next
        if task.op == Locals then push_task r Local id else {
          if task.op == Params then push_task r Local id
          push_task r (if task.op == Arguments && n.kind == parse.Block then Callback else Visit) id
        }
        continue
      }
      Kind => {
        if n.a != 0 || n.token > 0 && input.tokens[int n.token - 1].kind == lex.Full then return "qualified capability kind"
        continue
      }
      TypeArgs => {
        push_task r TypeArgs n.next
        push_task r TypeArg id
        continue
      }
      TypeArg => {
        if n.kind == parse.Call then {
          let head = p.nodes[int n.a]
          if head.kind == parse.Name && head.a == 0 && parse.constructor (parse.spelling input (int head.token)) then {
            let word = parse.spelling input (int head.token)
            if lex.same word "cap" && n.b != 0 && p.nodes[int n.b].kind == parse.Name then {
              push_task r Kind n.b
              push_task r TypeArgs p.nodes[int n.b].next
            } else {
              let rest = type_run r b s p input n.b (lex.same word "arr" || lex.same word "buffer")
              push_task r List rest
            }
          } else {
            push_task r Visit n.a
            push_task r TypeArgs n.b
          }
        } else if n.kind != parse.Name || n.a != 0 || !parse.primitive (parse.spelling input (int n.token)) then push_task r Visit id
        continue
      }
      Local => {
        if r.count == r.locals.len then return "too many visible bindings"
        r.locals[r.count] = id
        r.count = r.count + 1
        continue
      }
      _ => { }
    }
    let mark = u32 r.count
    match n.kind {
      parse.Function => {
        push_task r Visit n.c
        push_task r List n.b
        push_task r Params n.a
      }
      parse.Type => {
        push_task r Visit n.a
        push_task r Locals n.b
      }
      parse.Global | parse.Constant => {
        push_task r Visit n.b
        push_task r Visit n.a
      }
      parse.Name | parse.NamedType | parse.Construct => {
        if n.kind != parse.Construct || n.flags == 0 then {
          let issue = reference r b s p input n false
          if issue.len != 0 then return issue
        }
        if n.kind == parse.NamedType then push_task r List n.b
        if n.kind == parse.Construct then push_task r List n.a
      }
      parse.Call => {
        if n.flags == 1 then push_task r Arguments n.b else {
          let head = p.nodes[int n.a]
          if head.kind == parse.Name then {
            let issue = reference r b s p input head true
            if issue.len != 0 then return issue
          } else push_task r Visit n.a
          let first = arguments r b s p input head n.b
          push_task r Arguments first
        }
      }
      parse.Block => {
        push_task r Restore mark
        push_task r List n.b
        if n.a == 0 && task.op == Callback then push_task r Local id else push_task r Locals n.a
      }
      parse.Let => {
        push_task r Locals n.a
        push_task r Visit n.b
      }
      parse.If | parse.IfLet => {
        push_task r Visit n.c
        push_task r Restore mark
        push_task r Visit n.b
        if n.kind == parse.IfLet then push_task r Local id
        push_task r Visit n.a
      }
      parse.Match => {
        push_task r List n.b
        push_task r Visit n.a
      }
      parse.Arm => {
        push_task r Restore mark
        push_task r Visit n.b
        push_task r Locals n.a
        push_task r List n.c
      }
      parse.Case => {
        push_task r Restore mark
        push_task r Visit n.c
        push_task r Locals n.d
        push_task r Visit n.b
        push_task r Visit n.a
      }
      parse.Loop | parse.While | parse.For => {
        push_task r Restore mark
        push_task r Visit n.b
        if n.kind == parse.For then push_task r Local id
        push_task r Visit n.a
      }
      parse.Assembly => push_task r List n.b
      parse.FunctionType => {
        push_task r List n.b
        push_task r List n.a
      }
      parse.Record | parse.Enumeration | parse.Variant | parse.Multi | parse.Await | parse.Select => push_task r List n.a
      parse.Index | parse.Range | parse.Binary | parse.Assign | parse.At | parse.Fixed => {
        push_task r Visit n.b
        push_task r Visit n.a
      }
      parse.Constructor => {
        if lex.same (parse.spelling input (int n.token)) "cap" && p.nodes[int n.a].kind == parse.NamedType then push_task r Kind n.a else push_task r Visit n.a
      }
      parse.Named | parse.Field | parse.Parameter | parse.Persist | parse.Prefix | parse.Unary | parse.Return | parse.Assert | parse.Panic | parse.Integer | parse.Decimal => push_task r Visit n.a
      _ => { }
    }
  }
  ""
}

fn check r ref Scope, b ref bind.Bindings, s ref snapshot.Snapshot, p ref parse.Parser, input ref parse.Input -> str = {
  for i in 0..s.definitions.len {
    let d = s.definitions[i]
    r.count = 0
    r.current = u32 (i + 1)
    r.reached = 0
    push_task r Visit d.node
    let issue = walk r b s p input
    if issue.len != 0 then return issue
    if r.reached != d.count then return "wrong source edge count"
    for j in 0..d.count {
      let edge = b.edges[int d.edge + j]
      if s.definitions[int edge.target].mark != r.current then return "wrong source binding"
    }
  }
  ""
}
