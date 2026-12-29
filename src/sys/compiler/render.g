-- The canonical form used for source identity has a fixed width.
-- Spelling a pre-keyword name with backticks does not change that width.
-- With names, write the stored form of a definition as its author
-- wrote it: every bound name is absolute and no use remains.
type Source = rec
  input ref parse.Input,
  nodes ref buffer parse.Node,
  stored bool,
  names opt ref Names

-- What unit.reference bound. Each definition written is added to edges,
-- once for every use.
type Names = rec
  refs view u32,
  unit ref snapshot.Snapshot,
  aliases ref buffer unit.Import,
  edges ref buffer u32

type Output = rec
  size int,
  column int,
  body_start int,
  multi bool,
  overflow bool,
  bytes buffer byte

fn write o ref Output, s str = {
  if s.len > lex.EDIT_MAX - o.size then {
    o.overflow = true
    return
  }
  for c in s {
    if o.size < o.bytes.len then o.bytes[o.size] = c else push o.bytes c
    o.size = o.size + 1
  }
  o.column = o.column + s.len
}

fn newline o ref Output, indent int = {
  write o "\n"
  o.column = 0
  for _ in 0..indent { write o "  " }
}

fn text s ref Source, index u32 -> str = {
  let t = s.input.tokens[int index]
  s.input.source[int t.offset..int t.offset + int t.length]
}

fn token o ref Output, s ref Source, index u32 = {
  let word = text s index
  if !s.stored && s.input.tokens[int index].kind == lex.Lower && lex.same word "use" then {
    write o "`use`"
    o.column = o.column - 2
  } else write o word
}

-- A local's reference has the high bit set.
fn bound s ref Source, index u32 -> bool = {
  if let names = s.names then {
    let target = names.refs[int index]
    return target != 0 && target < 0x80000000
  }
  false
}

fn path o ref Output, s ref Source, index u32, words u32 = {
  let first = if words == 0 then index else s.nodes[int words].token
  var q = words
  if let names = s.names then {
    if bound s index then {
      let target = names.refs[int index] - 1
      let owner = types.member names.unit.definitions[0..names.unit.definitions.len] target
      let ns = names.unit.spaces[names.unit.definitions[owner].ns]
      write o "@"
      write o s.input.source[ns.start..ns.end]
      token o s target
      push names.edges (u32 owner)
      return
    }
    for alias in names.aliases {
      if alias.token != first then continue
      let ns = names.unit.spaces[alias.space]
      write o "@"
      write o s.input.source[ns.start..ns.end - 1]
      if words == 0 then return
      write o "."
      q = s.nodes[int words].next
    }
  }
  if first > 0 && s.input.tokens[int first - 1].kind == lex.Full then write o "@"
  while q != 0 {
    token o s s.nodes[int q].token
    write o "."
    q = s.nodes[int q].next
  }
  token o s index
}

fn comment o ref Output, s ref Source, index u32 = {
  let word = text s index
  var end = word.len
  while end > 2 && (word[end - 1] == 32 || word[end - 1] == 9 || word[end - 1] == 13) {
    end = end - 1
  }
  write o "--"
  if end > 2 then {
    write o " "
    let start = if word[2] == 32 || word[2] == 9 then 3 else 2
    write o word[start..end]
  }
  newline o 0
}

fn comments o ref Output, s ref Source, head u32 = {
  var id = head
  while id != 0 {
    let n = s.nodes[int id]
    comment o s n.token
    id = n.next
  }
}

type TypeFrame = rec
  id u32,
  cursor u32,
  step byte,
  parens bool

-- A point declaration wraps a complete type of up to 64 levels.
fn type_text o ref Output, s ref Source, root u32 = {
  var stack = arr 65 TypeFrame
  stack[0].id = root
  var depth = 0
  while depth >= 0 {
    var f = stack[depth]
    let n = s.nodes[int f.id]
    var child = u32 0
    var parens = false
    if f.step == 0 then {
      if f.parens then write o "("
      match n.kind {
        parse.Primitive => token o s n.token
        parse.NamedType => {
          path o s n.token n.a
          f.cursor = n.b
        }
        parse.Constructor | parse.Fixed => {
          token o s n.token
          write o " "
          if n.kind == parse.Fixed then {
            let count = s.nodes[int n.a]
            path o s count.token count.a
            write o " "
            child = n.b
          } else {
            child = n.a
            let t = s.nodes[int child]
            let word = text s n.token
            parens = t.kind == parse.NamedType && t.b != 0 && (lex.same word "arr" || lex.same word "buffer")
          }
        }
        parse.FunctionType => {
          write o "(fn"
          if n.a != 0 then write o " "
          f.cursor = n.a
        }
        _ => panic "type node"
      }
      f.step = 1
    } else if n.kind == parse.FunctionType && f.cursor != 0 then write o ", "
    if n.kind == parse.FunctionType && f.cursor == 0 && f.step == 1 then {
      if n.b != 0 then write o " -> "
      f.cursor = n.b
      f.step = 2
    }
    if f.cursor != 0 then {
      child = f.cursor
      let item = s.nodes[int child]
      f.cursor = item.next
      if n.kind == parse.NamedType then {
        write o " "
        parens = item.kind == parse.Constructor || item.kind == parse.Fixed || item.kind == parse.NamedType && item.b != 0
      }
    }
    if child != 0 then {
      stack[depth] = f
      depth = depth + 1
      stack[depth] = TypeFrame { id = child, parens = parens }
    } else {
      if n.kind == parse.FunctionType then write o ")"
      if f.parens then write o ")"
      depth = depth - 1
    }
  }
}

fn names o ref Output, s ref Source, head u32, sep str = {
  var id = head
  while id != 0 {
    if id != head then write o sep
    let n = s.nodes[int id]
    token o s n.token
    id = n.next
  }
}

fn params o ref Output, s ref Source, head u32, broken bool = {
  var id = head
  while id != 0 {
    if broken then newline o 1 else write o " "
    let n = s.nodes[int id]
    token o s n.token
    if n.a != 0 then {
      write o " "
      type_text o s n.a
    }
    if n.b != 0 then {
      write o " in "
      token o s n.b
    }
    if n.flags & 2 != 0 then write o " deprecated"
    id = n.next
    if id != 0 then write o ","
  }
}

fn type_definition o ref Output, s ref Source, d parse.Node = {
  write o "type "
  token o s d.token
  if d.b != 0 then {
    write o " "
    names o s d.b " "
  }
  write o " = "
  let n = s.nodes[int d.a]
  if n.kind == parse.Record then {
    write o "rec"
    var count = 0
    var id = n.a
    while id != 0 {
      count = count + 1
      id = s.nodes[int id].next
    }
    if count == 0 then write o ";" else params o s n.a (count > 3)
  } else if n.kind == parse.Enumeration then {
    write o "enum"
    if n.b != 0 then {
      write o "#"
      token o s s.nodes[int n.b].token
    }
    var id = n.a
    while id != 0 {
      let v = s.nodes[int id]
      write o " "
      token o s v.token
      if v.b != 0 then {
        write o "#"
        token o s s.nodes[int v.b].token
      }
      params o s v.a false
      id = v.next
      if id != 0 then write o " |"
    }
  } else type_text o s d.a
}

fn head o ref Output, s ref Source, d parse.Node -> u32 = {
  if d.kind == parse.Type then {
    type_definition o s d
    return 0
  }
  if d.kind == parse.Function then {
    if d.flags == 1 then write o "raw " else if d.flags == 2 then write o "scrub "
    write o "fn "
    token o s d.token
    params o s d.a false
    var result = d.b
    while result != 0 {
      write o (if result == d.b then " -> " else ", ")
      type_text o s result
      result = s.nodes[int result].next
    }
    return d.c
  }
  write o (if d.kind == parse.Constant then "const " else if d.kind == parse.Global then "global " else "persist ")
  token o s d.token
  write o " "
  type_text o s d.a
  if d.kind == parse.Persist then {
    if d.b != 0 then {
      write o " in "
      token o s d.b
    }
    return 0
  }
  var id = d.c
  while id != 0 {
    let a = s.nodes[int id]
    write o (if a.kind == parse.Align then " align " else " section ")
    token o s s.nodes[int a.a].token
    id = a.next
  }
  d.b
}

const WRAP byte = 1
const HEADER byte = 2
const DANGLING byte = 4
const UPPER byte = 8
const COMMA byte = 16
const BEFORE_IN byte = 32
const UNARY int = 11
const PREFIX int = 12
const ATOM int = 14

fn level s ref Source, n parse.Node -> int = match n.kind {
  parse.Binary | parse.Range => 1 + parse.precedence s.input.tokens[int n.token].kind
  parse.Unary => UNARY
  parse.Prefix | parse.Await | parse.At | parse.Assembly | parse.Match | parse.Select | parse.Loop | parse.While | parse.For => PREFIX
  parse.Call => ATOM - 1
  parse.If | parse.IfLet | parse.Multi | parse.Let | parse.Assign | parse.Return | parse.Break | parse.Continue | parse.Assert | parse.Panic => 0
  _ => ATOM
}

type Phase = enum#byte Expression#0 | Items#1 | Trial#2

type Frame = rec
  id u32,
  cursor u32,
  other u32,
  mark u32,
  phase Phase,
  step byte,
  flags byte,
  need byte,
  indent byte,
  parens bool

type Stack = rec top int, frames buffer Frame

fn enter stack ref Stack, f Frame = {
  if stack.top == stack.frames.len then push stack.frames f else stack.frames[stack.top] = f
  stack.top = stack.top + 1
}

fn child stack ref Stack, id u32, need int, flags byte, indent byte = {
  enter stack { id = id, need = byte need, flags = flags, indent = indent }
}

fn parens s ref Source, f ref Frame, n parse.Node -> bool = {
  if level s n < int f.need || f.flags & COMMA != 0 && n.kind == parse.Await then return true
  if f.flags & BEFORE_IN != 0 && n.kind == parse.Prefix && n.flags != 1 && n.b == 0 then return true
  if f.flags & HEADER != 0 && (n.kind == parse.Construct || n.kind == parse.Block) then return true
  if f.flags & DANGLING != 0 && (n.kind == parse.If || n.kind == parse.IfLet) && n.c == 0 then return true
  f.flags & UPPER != 0 && (n.kind == parse.Block || n.kind == parse.Construct && n.flags == 1)
}

fn items o ref Output, s ref Source, stack ref Stack, f ref Frame = {
  let wrap = f.flags & WRAP
  if f.cursor == 0 && f.other == 0 then {
    if f.step != 0 && wrap != 0 then newline o (int f.indent) else write o " "
    write o "}"
    return
  }
  var id = f.cursor
  if f.other != 0 && (id == 0 || s.nodes[int f.other].token < s.nodes[int id].token) then {
    id = f.other
    f.other = s.nodes[int id].next
  } else f.cursor = s.nodes[int id].next
  if wrap != 0 then {
    newline o (int f.indent + 1)
    o.multi = false
    enter stack { phase = Trial, id = id, mark = u32 o.size, indent = f.indent + 1 }
  } else {
    if f.step == 0 then write o " " else {
      o.multi = true
      write o "; "
    }
    child stack id 0 0 (f.indent + 1)
  }
  f.step = 1
}

-- Without the comma, a single field reparses as assignment.
fn list o ref Output, s ref Source, stack ref Stack, f ref Frame, n parse.Node = {
  let keep = f.flags & (WRAP | HEADER | UPPER)
  if f.step == 0 then {
    f.step = 1
    f.cursor = n.a
    if n.kind == parse.Call then {
      var id = n.a
      if s.nodes[int id].kind == parse.Call && s.nodes[int id].flags == 1 then id = s.nodes[int id].b
      f.other = id
      f.cursor = n.b
      child stack id ATOM keep f.indent
      return
    }
    if n.kind == parse.Await then write o "await "
    if n.kind == parse.Construct then {
      if n.flags == 0 then {
        path o s n.token n.b
        write o " "
      }
      write o "{"
    }
  }
  if f.cursor == 0 then {
    if n.kind == parse.Call && n.b == 0 then write o " ()"
    if n.kind == parse.Construct then {
      if n.flags == 1 && n.a != 0 && s.nodes[int n.a].next == 0 then write o ","
      write o " }"
    }
    return
  }
  let id = f.cursor
  let a = s.nodes[int id]
  f.cursor = a.next
  if n.kind == parse.Call then {
    write o " "
    let prev = s.nodes[int f.other]
    var flags = keep
    if prev.kind == parse.Name && s.input.tokens[int prev.token].kind == lex.Upper then flags = flags | UPPER
    child stack id ATOM flags f.indent
    f.other = id
  } else if n.kind == parse.Construct then {
    if id != n.a then write o ","
    write o " "
    var value = id
    if a.kind == parse.Named then {
      token o s a.token
      write o " = "
      value = a.a
    }
    let comma = a.next != 0 || n.flags == 1 && id == n.a
    child stack value 1 (f.flags & WRAP | (if comma then COMMA else byte 0)) f.indent
  } else {
    if id != n.a then write o ", "
    let need = if n.kind == parse.Await then PREFIX else if a.next == 0 then 0 else 1
    child stack id need (if a.next == 0 then f.flags else keep | COMMA) f.indent
  }
}

fn control o ref Output, s ref Source, stack ref Stack, f ref Frame, n parse.Node = {
  let wrap = f.flags & WRAP
  let keep = f.flags & (WRAP | HEADER)
  let step = f.step
  f.step = step + 1
  match n.kind {
    parse.Block => {
      if step == 0 then {
        write o "{"
        if n.a != 0 then {
          write o " "
          names o s n.a " "
          write o " =>"
        }
        let directives = if let _ = s.names then u32 0 else n.c
        enter stack { phase = Items, cursor = n.b, other = directives, flags = wrap, indent = f.indent }
      }
    }
    parse.If | parse.IfLet => {
      if step == 0 then {
        write o "if "
        if n.kind == parse.IfLet then {
          write o "let "
          token o s n.token
          write o " = "
        }
        child stack n.a 0 keep f.indent
      } else if step == 1 then {
        write o " then "
        child stack n.b 0 (if n.c != 0 then keep | DANGLING else keep) f.indent
      } else if step == 2 && n.c != 0 then {
        write o " else "
        child stack n.c 0 f.flags f.indent
      }
    }
    parse.Loop => {
      if step == 0 then {
        write o "loop "
        child stack n.a 0 wrap f.indent
      }
    }
    parse.For | parse.While | parse.Match => {
      if step == 0 then {
        if n.kind == parse.For then {
          write o (if n.flags == 1 then "for var " else "for ")
          token o s n.token
          write o " in "
        } else write o (if n.kind == parse.While then "while " else "match ")
        child stack n.a 0 (wrap | HEADER) f.indent
      } else if step == 1 then {
        if n.kind == parse.Match then {
          write o " {"
          enter stack { phase = Items, cursor = n.b, flags = wrap, indent = f.indent }
        } else {
          write o " "
          child stack n.b 0 wrap f.indent
        }
      }
    }
    parse.Select => {
      if step == 0 then {
        write o "select {"
        enter stack { phase = Items, cursor = n.a, flags = wrap, indent = f.indent }
      }
    }
    parse.Arm => {
      if step == 0 then {
        var id = n.c
        if id == 0 then write o "_"
        while id != 0 {
          let h = s.nodes[int id]
          if id != n.c then write o " | "
          path o s h.token h.a
          id = h.next
        }
        if n.a != 0 then {
          write o " "
          names o s n.a " "
        }
        write o " => "
        child stack n.b 0 wrap f.indent
      }
    }
    parse.Case => {
      if step == 0 then {
        token o s n.token
        if n.a != 0 then {
          write o " "
          child stack n.a ATOM wrap f.indent
          return
        }
      }
      if step == 1 && n.b != 0 then {
        write o " "
        let channel = s.nodes[int n.a]
        let upper = channel.kind == parse.Name && s.input.tokens[int channel.token].kind == lex.Upper
        child stack n.b ATOM (if upper then wrap | UPPER else wrap) f.indent
        return
      }
      if step <= 2 then {
        if n.d != 0 then {
          write o " "
          token o s s.nodes[int n.d].token
        }
        write o " => "
        child stack n.c 0 wrap f.indent
        f.step = 3
      }
    }
    _ => panic "control node"
  }
}

-- The parser puts the implicit call at the prog token.
-- Keep a bare prefix operand out of callee parentheses.
-- An in clause closes an await, but an inner prefix
-- without a clause of its own could absorb it.
fn expression o ref Output, s ref Source, stack ref Stack, f ref Frame = {
  let n = s.nodes[int f.id]
  let step = f.step
  let leading = o.size == o.body_start && n.kind == parse.Construct && n.flags == 1
  if step == 0 && (leading || parens s f n) then {
    write o "("
    f.parens = true
    f.flags = f.flags & WRAP
  }
  let keep = f.flags & (WRAP | HEADER | UPPER)
  match n.kind {
    parse.Integer | parse.Decimal => {
      token o s n.token
      if n.a != 0 then {
        let u = s.nodes[int n.a]
        path o s u.token u.a
      }
    }
    parse.Blob => {
      write o "blob "
      token o s n.token
    }
    parse.String | parse.Boolean | parse.Break | parse.Continue => token o s n.token
    parse.Name => path o s n.token n.a
    parse.Multi | parse.Call | parse.Construct | parse.Await => list o s stack f n
    parse.Field | parse.Index | parse.Binary | parse.Range | parse.Assign | parse.At => {
      if n.kind == parse.Field && bound s n.token then {
        path o s n.token 0
        return
      }
      f.step = step + 1
      if step == 0 then {
        if n.kind == parse.At then write o "at "
        let need = match n.kind {
          parse.Binary => level s n
          parse.Range => level s n + 1
          parse.Assign => 0
          _ => ATOM
        }
        child stack n.a need keep f.indent
      } else if step == 1 then {
        match n.kind {
          parse.Field => {
            let base = s.nodes[int n.a]
            if (base.kind == parse.Integer || base.kind == parse.Decimal) && base.a != 0 then write o " "
            write o "."
            token o s n.token
          }
          parse.Index => {
            write o "["
            child stack n.b 0 (f.flags & WRAP) f.indent
          }
          parse.At => {
            write o " "
            type_text o s n.b
          }
          parse.Assign => {
            write o " = "
            child stack n.b 0 f.flags f.indent
          }
          _ => {
            if n.kind == parse.Range then write o ".." else {
              write o " "
              token o s n.token
              write o " "
            }
            child stack n.b (level s n + 1) f.flags f.indent
          }
        }
      } else if n.kind == parse.Index then write o "]"
    }
    parse.Unary | parse.Prefix | parse.Return | parse.Let | parse.Assert | parse.Panic => {
      if step == 0 then {
        token o s n.token
        f.step = 1
        var need = 0
        var value = n.a
        if n.kind == parse.Unary then {
          need = UNARY
          let a = s.nodes[int n.a]
          if s.input.tokens[int n.token].kind == lex.Minus && a.kind == parse.Unary && s.input.tokens[int a.token].kind == lex.Minus then write o " "
        } else {
          if n.kind == parse.Prefix then {
            need = PREFIX
            if n.flags == 3 then {
              let app = s.nodes[int n.a]
              let call = s.nodes[int app.a]
              if app.token == call.token && level s s.nodes[int call.b] == PREFIX then value = call.b
            }
            if n.flags == 1 then write o " coro" else if n.flags == 2 then write o " cell" else if n.flags == 3 then write o " prog"
          }
          if n.kind == parse.Let then {
            write o " "
            names o s n.a ", "
            write o " ="
            value = n.b
          }
          if value != 0 then write o " "
        }
        if value != 0 then {
          var flags = f.flags
          if n.b != 0 && n.kind == parse.Prefix then flags = keep | BEFORE_IN
          if n.b != 0 && n.kind == parse.Return then flags = keep
          child stack value need flags f.indent
          return
        }
      }
      if n.b != 0 && n.kind != parse.Let then {
        write o (if n.kind == parse.Return then " from " else " in ")
        names o s n.b " "
      }
    }
    parse.Assembly => {
      write o "asm "
      token o s s.nodes[int n.a].token
      if n.b != 0 then {
        write o " "
        names o s n.b " "
      }
    }
    parse.Use => {
      write o "use"
      var id = n.a
      while id != 0 {
        write o " "
        let item = s.nodes[int id]
        path o s item.token item.a
        id = item.next
      }
    }
    _ => control o s stack f n
  }
}

-- A wrapped list tries each item flat at its own indentation. Only
-- nested statement lists break, never the tokens of an expression.
fn body o ref Output, s ref Source, stack ref Stack, id u32 = {
  o.multi = false
  enter stack { phase = Trial, id = id, mark = u32 o.size, other = u32 o.column }
  while stack.top > 0 && !o.overflow {
    let top = stack.top
    var f = stack.frames[top - 1]
    match f.phase {
      Expression => expression o s stack f
      Items => items o s stack f
      Trial => {
        if f.step == 0 then {
          child stack f.id 0 0 f.indent
          f.step = 1
        } else if f.step == 1 && (o.column > 100 || o.multi) then {
          o.size = int f.mark
          o.column = if f.indent == 0 then int f.other else 2 * int f.indent
          child stack f.id 0 WRAP f.indent
          f.step = 2
        }
      }
    }
    if stack.top == top then {
      if f.parens then write o ")"
      stack.top = top - 1
    } else stack.frames[top - 1] = f
  }
}

fn definition o ref Output, s ref Source, stack ref Stack, d parse.Node = {
  let value = head o s d
  if value != 0 then {
    write o " = "
    o.body_start = if d.kind == parse.Function then o.size else -1
    body o s stack value
  }
  newline o 0
}

fn file o ref Output, s ref Source, stack ref Stack, first u32, tail u32 = {
  var id = first
  while id != 0 && !o.overflow {
    let d = s.nodes[int id]
    comments o s d.d
    definition o s stack d
    id = d.next
  }
  comments o s tail
}
