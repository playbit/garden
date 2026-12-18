-- Source trees use indices. Node zero is absent. Each item can belong
-- to one list, in source order. Token indices refer to the lexer's spans.
type Kind = enum#byte Missing#0 | Comment#1 | Type#2 | Function#3 | Global#4 | Persist#5 | Constant#6 | Record#8 | Enumeration#9 | Variant#10 | Parameter#11 | Align#12 | Section#13 | Primitive#14 | NamedType#15 | Constructor#16 | Fixed#17 | FunctionType#18 | Integer#19 | Decimal#20 | String#21 | Blob#22 | Boolean#23 | Name#24 | Field#26 | Index#27 | Range#28 | Call#29 | Construct#30 | Named#31 | Block#32 | Unary#33 | Binary#34 | If#39 | Loop#45 | While#46 | For#47 | Let#48 | Assign#49 | Return#50 | Break#51 | Continue#52 | Assert#53 | Panic#54

type Node = rec
  kind Kind,
  flags byte,
  token u32,
  a u32,
  b u32,
  c u32,
  d u32,
  next u32

type Phase = enum#byte Expression#0 | Operator#1 | Right#2 | Negated#3 | Atom#4 | Postfix#5 | Parenthesis#6 | Subscript#7 | Arguments#8 | Argument#9 | Statement#10 | Assigned#11 | Value#12 | Place#13 | Statements#14 | Item#15 | Condition#16 | Then#17 | Otherwise#18 | Header#19 | Body#20 | Fields#21 | FieldValue#22
type HeaderMode = enum#byte Normal#0 | ConditionHeader#1 | LoopHeader#2

type Frame = rec
  phase Phase,
  depth int,
  minimum int,
  header HeaderMode,
  node u32,
  left u32,
  head u32,
  tail u32

-- The language permits 64 nested forms. Within one expression at most
-- ten increasing binary precedences can wait for a right operand.
type Input = rec source str, tokens slice lex.Token

type Fault = enum#byte OK#0 | Unexpected#1 | TypeParameter#2 | Lexical#3 | Nesting#4 | Limit#5 | UnknownType#6 | TypeArgument#7 | Syntax#8 | Literal#9 | TagOverflow#10

type Parser = rec
  pos int,
  name int,
  stmt int,
  start int,
  fault Fault,
  detail buffer 128 byte,
  comments u32,
  last u32,
  first u32,
  value u32,
  top int,
  frames arr 1024 Frame,
  nodes buffer Node

fn kind p ref Parser, input ref Input -> lex.Kind = input.tokens[p.pos].kind

fn spelling input ref Input, i int -> str = {
  let t = input.tokens[i]
  input.source[int t.offset..int t.offset + int t.length]
}

fn text p ref Parser, input ref Input -> str = spelling input p.pos

fn report p ref Parser, fault Fault, reason str = {
  if p.fault != OK then return
  p.fault = fault
  for c in reason { push p.detail c }
}

fn fail p ref Parser, reason str = report p Unexpected reason
fn put out ref buffer byte, s str = { for b in s { push out b } }

fn diagnostic p ref Parser, input ref Input -> buffer byte = {
  var out = buffer byte
  let reason = p.detail[0..p.detail.len]
  let k = kind p input
  let token = text p input
  let bad = p.fault == Unexpected && k == lex.Error
  put out (match p.fault {
    Nesting => "E003 "
    Limit => "E004 "
    UnknownType => "E005 "
    Lexical | Syntax => "E002 "
    Literal | TagOverflow => "E010 "
    _ => if bad then "E002 " else "E001 "
  })
  if p.name == 0 then put out "?" else put out (spelling input p.name)
  push out (byte 58)
  var scale = 1
  while scale <= p.stmt / 10 { scale = scale * 10 }
  while scale > 0 {
    push out (byte (48 + p.stmt / scale % 10))
    scale = scale / 10
  }
  if p.fault == TypeParameter then {
    put out " Unexpected a type parameter is one upper-case letter, got \""
    put out token
    put out "\""
  } else if p.fault == TypeArgument then {
    put out " Unexpected a type argument is one word: write ("
    put out token
    put out " ...) in parentheses"
  } else if p.fault == TagOverflow then {
    put out " Literal "
    put out token
    put out " does not fit "
    put out reason
  } else if p.fault == UnknownType then {
    put out " UnknownType \""
    put out token
    put out "\" is not a type"
  } else if p.fault != Unexpected then {
    put out (match p.fault {
      Nesting => " Nesting "
      Limit => " Limit "
      Literal => " Literal "
      Lexical => " Lexical "
      _ => " Syntax "
    })
    put out reason
  } else if bad then {
    if token[0] == 34 then put out " Lexical unterminated string" else {
      if lex.digit token[0] then put out " Lexical bad number \"" else put out " Lexical bad character \""
      for b in token {
        if b == 0 then break
        push out b
      }
      put out "\""
    }
  } else {
    put out " Unexpected expected "
    put out reason
    put out ", got "
    if k == lex.End then put out "end of file" else if k == lex.String then put out "a string" else if k == lex.Semi && token.len == 0 then put out "the end of the line" else {
      if byte k >= byte lex.Fn && byte k <= byte lex.Use then put out "the keyword "
      put out "\""
      put out token[0..(if token.len > 32 then 32 else token.len)]
      put out "\""
    }
  }
  out
}

fn add p ref Parser, k Kind, tok u32 -> u32 = {
  if p.fault != OK then return 0
  if p.nodes.len == lex.MAX then {
    report p Limit "more than 2359296 nodes"
    return 0
  }
  let id = u32 p.nodes.len
  push p.nodes Node { kind = k, token = tok }
  id
}

fn comments p ref Parser, input ref Input = {
  while kind p input == lex.Comment && p.fault == OK {
    let id = add p Comment (u32 p.pos)
    if p.last == 0 then p.comments = id else p.nodes[int p.last].next = id
    p.last = id
    p.pos = p.pos + 1
  }
}

fn advance p ref Parser, input ref Input = {
  if kind p input != lex.End && p.fault == OK then {
    p.pos = p.pos + 1
    comments p input
  }
}

fn accept p ref Parser, input ref Input, k lex.Kind -> bool = {
  if kind p input != k || p.fault != OK then return false
  advance p input
  true
}

fn expect p ref Parser, input ref Input, k lex.Kind, reason str = {
  if !accept p input k then fail p reason
}

fn leaf p ref Parser, input ref Input, k Kind -> u32 = {
  let id = add p k (u32 p.pos)
  advance p input
  id
}

fn append p ref Parser, f ref Frame, id u32 = {
  if f.tail == 0 then f.head = id else p.nodes[int f.tail].next = id
  f.tail = id
}

fn precedence k lex.Kind -> int = match k {
  lex.Or => 0
  lex.And => 1
  lex.Eq | lex.Ne | lex.Lt | lex.Le | lex.Gt | lex.Ge => 2
  lex.Range => 3
  lex.Bar => 4
  lex.Caret => 5
  lex.Amp => 6
  lex.Shl | lex.Shr => 7
  lex.Plus | lex.Minus => 8
  lex.Star | lex.Slash | lex.Percent => 9
  _ => -1
}

fn starts k lex.Kind -> bool = match k {
  lex.Lower | lex.Upper | lex.Integer | lex.Decimal | lex.String | lex.True | lex.False | lex.Lparen | lex.Full => true
  _ => false
}

fn after input ref Input, i int -> int = {
  var j = i
  if input.tokens[j].kind != lex.End then j = j + 1
  while input.tokens[j].kind == lex.Comment { j = j + 1 }
  j
}

-- In an if condition a brace continues the expression only when
-- another token after its matching brace still needs a branch.
fn takes_brace input ref Input, pos int, mode HeaderMode -> bool = {
  if mode == Normal then return true
  if mode == LoopHeader then return false
  var depth = 0
  for i in pos..input.tokens.len {
    let k = input.tokens[i].kind
    if k == lex.Semi then {
      let next = input.tokens[i + 1].kind
      if next == lex.Fn || next == lex.Type || next == lex.Global || next == lex.Persist || next == lex.Const || next == lex.Raw then return false
      if next == lex.Lower && lex.same (spelling input (i + 1)) "scrub" && input.tokens[i + 2].kind == lex.Fn then return false
    }
    if k == lex.Lbrace then depth = depth + 1
    if k == lex.Rbrace then {
      depth = depth - 1
      if depth == 0 then {
        let next = input.tokens[i + 1].kind
        return next != lex.Semi && next != lex.Else && next != lex.Rbrace && next != lex.End
      }
    }
  }
  false
}

fn starts_expression input ref Input, i int, mode HeaderMode -> bool = match input.tokens[i].kind {
  lex.Minus | lex.Bang | lex.Try | lex.Ref | lex.Copy | lex.Go | lex.Spawn | lex.Await | lex.At | lex.Asm | lex.If | lex.Match | lex.Select | lex.Loop | lex.While | lex.For => true
  lex.Lbrace => takes_brace input i mode
  _ => starts input.tokens[i].kind
}

fn enter p ref Parser, f Frame = {
  if f.depth > 64 || p.top + 1 == p.frames.len then {
    report p Nesting "deeper than 64"
    return
  }
  p.top = p.top + 1
  p.frames[p.top] = f
}

fn finish p ref Parser, id u32 = {
  p.value = id
  p.top = p.top - 1
}

-- A second range must reach the enclosing delimiter. Tighter
-- operators could still be the left side of the first range.
fn expression p ref Parser, input ref Input, f ref Frame = {
  let k = kind p input
  match f.phase {
    Expression => {
      f.phase = Operator
      if k == lex.Minus || k == lex.Bang then {
        f.node = leaf p input Unary
        f.phase = Negated
        enter p { phase = Expression, depth = f.depth + 1, minimum = 10, header = f.header }
      } else if accept p input lex.If then {
        f.node = add p If (u32 p.pos)
        f.phase = Condition
        enter p { depth = f.depth + 1, header = ConditionHeader }
      } else if k == lex.For || k == lex.While || k == lex.Loop then {
        if accept p input lex.For then {
          if kind p input != lex.Lower && kind p input != lex.Blank then fail p "a name"
          f.node = leaf p input For
          expect p input lex.In "\"in\""
        } else f.node = leaf p input (if k == lex.Loop then Loop else While)
        f.phase = Header
        if k != lex.Loop then enter p { depth = f.depth + 1, header = LoopHeader }
      } else {
        f.phase = Arguments
        enter p { phase = Atom, depth = f.depth, header = f.header }
      }
    }
    Negated => {
      p.nodes[int f.node].a = p.value
      f.left = f.node
      f.phase = Operator
    }
    Arguments | Argument => {
      if f.phase == Arguments then f.left = p.value else append p f p.value
      if f.phase == Arguments && k == lex.Lparen && input.tokens[p.pos + 1].kind == lex.Rparen then {
        let call = leaf p input Call
        advance p input
        p.nodes[int call].a = f.left
        f.left = call
      } else if starts k || k == lex.Lbrace && takes_brace input p.pos f.header then {
        f.phase = Argument
        enter p { phase = Atom, depth = f.depth, header = f.header }
        return
      } else if f.head != 0 then {
        let call = add p Call p.nodes[int f.left].token
        p.nodes[int call].a = f.left
        p.nodes[int call].b = f.head
        f.left = call
      }
      f.phase = Operator
    }
    Operator => {
      let level = precedence k
      if level < f.minimum then {
        finish p f.left
        return
      }
      f.node = leaf p input (if k == lex.Range then Range else Binary)
      p.nodes[int f.node].a = f.left
      f.phase = Right
      enter p { depth = f.depth, minimum = level + 1, header = f.header }
    }
    Right => {
      p.nodes[int f.node].b = p.value
      f.left = f.node
      if k == lex.Range && precedence input.tokens[int p.nodes[int f.left].token].kind <= precedence lex.Range then {
        finish p f.left
        return
      }
      f.phase = Operator
    }
    _ => panic "expression state"
  }
}

-- After an upper word ends a dotted path, each preceding word
-- is a namespace. Reuse the field nodes as a source-ordered list.
fn qualifier p ref Parser, input ref Input, chain u32 -> u32 = {
  var n = chain
  var words = u32 0
  while p.nodes[int n].kind == Field {
    let base = p.nodes[int n].a
    p.nodes[int n].kind = Name
    p.nodes[int n].a = 0
    p.nodes[int n].next = words
    words = n
    n = base
  }
  let first = p.nodes[int n]
  if first.kind != Name || first.a != 0 || input.tokens[int first.token].kind != lex.Lower then {
    fail p "a field name"
    return 0
  }
  p.nodes[int n].next = words
  n
}

fn reference p ref Parser, input ref Input, f ref Frame, words u32 = {
  let upper = kind p input == lex.Upper
  f.left = leaf p input Name
  if upper && kind p input == lex.Lbrace && takes_brace input p.pos f.header then {
    f.node = f.left
    p.nodes[int f.node].kind = Construct
    p.nodes[int f.node].b = words
    advance p input
    f.phase = Fields
  } else p.nodes[int f.left].a = words
}

fn atom p ref Parser, input ref Input, f ref Frame = {
  let k = kind p input
  match f.phase {
    Atom => {
      f.phase = Postfix
      match k {
        lex.Lower | lex.Upper => reference p input f 0
        lex.Integer | lex.Decimal => {
          let t = input.tokens[p.pos]
          f.left = leaf p input (if k == lex.Integer then Integer else Decimal)
          let next = input.tokens[p.pos]
          if next.offset == t.offset + t.length && (next.kind == lex.Lower || next.kind == lex.Upper) then {
            let unit = leaf p input Name
            p.nodes[int f.left].a = unit
          }
        }
        lex.String => f.left = leaf p input String
        lex.True | lex.False => f.left = leaf p input Boolean
        lex.Lparen => {
          advance p input
          f.phase = Parenthesis
          enter p { depth = f.depth + 2 }
        }
        lex.Lbrace => {
          f.node = leaf p input Block
          f.depth = f.depth + 1
          if f.depth > 64 then report p Nesting "deeper than 64"
          f.phase = Statements
        }
        lex.Full => {
          advance p input
          if kind p input != lex.Lower && kind p input != lex.Upper then fail p "a name"
          reference p input f 0
        }
        _ => fail p "an expression"
      }
    }
    Parenthesis => {
      expect p input lex.Rparen "\")\""
      f.left = p.value
      f.phase = Postfix
    }
    Subscript => {
      expect p input lex.Rbracket "\"]\""
      p.nodes[int f.left].b = p.value
      f.phase = Postfix
    }
    Postfix => {
      if accept p input lex.Dot then {
        if kind p input == lex.Upper then {
          let words = qualifier p input f.left
          reference p input f words
          return
        }
        if kind p input != lex.Lower then fail p "a field name"
        let field = leaf p input Field
        p.nodes[int field].a = f.left
        f.left = field
      } else if k == lex.Lbracket then {
        let index = leaf p input Index
        p.nodes[int index].a = f.left
        f.left = index
        f.phase = Subscript
        enter p { depth = f.depth + 2 }
      } else finish p f.left
    }
    Fields | FieldValue => {
      if f.phase == FieldValue then {
        if f.left != 0 then p.nodes[int f.left].a = p.value
        append p f (if f.left != 0 then f.left else p.value)
        if !accept p input lex.Comma && k != lex.Rbrace then fail p "\"}\""
      }
      if kind p input == lex.End then fail p "\"}\""
      if accept p input lex.Rbrace then {
        p.nodes[int f.node].a = f.head
        f.left = f.node
        f.phase = Postfix
        return
      }
      f.left = 0
      if kind p input == lex.Lower && input.tokens[p.pos + 1].kind == lex.Equal then {
        f.left = leaf p input Named
        advance p input
      }
      f.phase = FieldValue
      enter p { depth = f.depth + 1 }
    }
    _ => panic "atom state"
  }
}

fn statement p ref Parser, input ref Input, f ref Frame = {
  let k = kind p input
  match f.phase {
    Statements | Item => {
      if f.phase == Item then {
        append p f p.value
        if k != lex.Rbrace then expect p input lex.Semi "the end of the line or \";\""
      }
      if kind p input == lex.End then fail p "\"}\""
      if accept p input lex.Rbrace then {
        p.nodes[int f.node].b = f.head
        if p.frames[p.top - 1].phase == Body then {
          finish p f.node
          return
        }
        f.depth = f.depth - 1
        f.left = f.node
        f.phase = Postfix
      } else {
        if int p.nodes[int f.node].token == p.start && f.head != 0 then p.stmt = p.stmt + 1
        f.phase = Item
        enter p { phase = Statement, depth = f.depth }
      }
    }
    Statement => {
      f.phase = Value
      match k {
        lex.Let | lex.Var => {
          f.node = leaf p input Let
          loop {
            if kind p input != lex.Lower && kind p input != lex.Blank then {
              fail p "a name"
              return
            }
            let name = leaf p input Name
            append p f name
            if !accept p input lex.Comma then break
          }
          p.nodes[int f.node].a = f.head
          expect p input lex.Equal "\"=\""
          f.phase = Assigned
        }
        lex.Return => {
          f.node = leaf p input Return
          if !starts_expression input p.pos f.header then {
            finish p f.node
            return
          }
        }
        lex.Break | lex.Continue => {
          let id = leaf p input (if k == lex.Break then Break else Continue)
          finish p id
          return
        }
        lex.Assert | lex.Panic => f.node = leaf p input (if k == lex.Assert then Assert else Panic)
        _ => f.phase = Place
      }
      enter p { depth = f.depth + 1, header = f.header }
    }
    Place => {
      if k == lex.Equal then {
        f.node = leaf p input Assign
        p.nodes[int f.node].a = p.value
        f.phase = Assigned
        enter p { depth = f.depth + 1, header = f.header }
      } else finish p p.value
    }
    Assigned | Value => {
      if f.phase == Assigned then p.nodes[int f.node].b = p.value else p.nodes[int f.node].a = p.value
      finish p f.node
    }
    _ => panic "statement state"
  }
}

fn branch p ref Parser, input ref Input, f ref Frame = {
  match f.phase {
    Condition => {
      p.nodes[int f.node].a = p.value
      if kind p input != lex.Lbrace then expect p input lex.Then "\"then\""
      f.phase = Then
      enter p { phase = Statement, depth = f.depth, header = (if f.header == LoopHeader then LoopHeader else Normal) }
      return
    }
    Then => {
      p.nodes[int f.node].b = p.value
      if kind p input == lex.Semi && input.tokens[p.pos].length == 0 && input.tokens[after input p.pos].kind == lex.Else then advance p input
      if accept p input lex.Else then {
        f.phase = Otherwise
        enter p { phase = Statement, depth = f.depth, header = f.header }
        return
      }
    }
    Otherwise => p.nodes[int f.node].c = p.value
    Header => {
      if p.nodes[int f.node].kind != Loop then p.nodes[int f.node].a = p.value
      if kind p input != lex.Lbrace then fail p "\"{\""
      f.phase = Body
      enter p { phase = Atom, depth = f.depth, header = LoopHeader }
      return
    }
    Body => {
      if p.nodes[int f.node].kind == Loop then p.nodes[int f.node].a = p.value else p.nodes[int f.node].b = p.value
    }
    _ => panic "branch state"
  }
  f.left = f.node
  f.phase = Operator
}

fn body p ref Parser, input ref Input -> u32 = {
  enter p { depth = 1 }
  while p.top > 0 && p.fault == OK {
    let level = p.top
    var f = p.frames[level]
    match f.phase {
      Expression | Operator | Right | Negated | Arguments | Argument => expression p input f
      Atom | Postfix | Parenthesis | Subscript | Fields | FieldValue => atom p input f
      Statement | Assigned | Value | Place | Statements | Item => statement p input f
      Condition | Then | Otherwise | Header | Body => branch p input f
    }
    p.frames[level] = f
  }
  p.value
}

fn primitive s str -> bool = {
  lex.same s "int" || lex.same s "byte" || lex.same s "float" || lex.same s "bool" || lex.same s "i8" || lex.same s "i16" || lex.same s "i32" || lex.same s "u16" || lex.same s "u32" || lex.same s "u64" || lex.same s "f32" || lex.same s "cell" || lex.same s "str" || lex.same s "prog0"
}

fn constructor s str -> bool = {
  lex.same s "view" || lex.same s "slice" || lex.same s "ref" || lex.same s "link" || lex.same s "opt" || lex.same s "packed" || lex.same s "cap" || lex.same s "wchan" || lex.same s "rchan" || lex.same s "task" || lex.same s "prog" || lex.same s "obj" || lex.same s "opened" || lex.same s "arr" || lex.same s "buffer"
}

fn type_at input ref Input, i int -> bool = match input.tokens[i].kind {
  lex.Upper | lex.Ref | lex.Full | lex.Lparen => true
  lex.Lower => {
    let s = spelling input i
    input.tokens[i + 1].kind == lex.Dot || primitive s || constructor s
  }
  _ => false
}

fn has_count input ref Input, start int -> bool = {
  var i = start
  if input.tokens[i].kind == lex.Integer then return true
  if input.tokens[i].kind == lex.Full then i = after input i
  if input.tokens[i].kind == lex.Lower && input.tokens[i + 1].kind == lex.Dot then {
    i = after input (i + 1)
    while input.tokens[i].kind == lex.Lower && input.tokens[after input i].kind == lex.Dot {
      i = after input (after input i)
    }
  }
  let k = input.tokens[i].kind
  (k == lex.Upper || k == lex.Lower && !type_at input i) && type_at input (after input i)
}

fn qualified p ref Parser, input ref Input, tag Kind -> u32 = {
  var words = Frame { }
  if kind p input == lex.Lower && input.tokens[p.pos + 1].kind == lex.Dot then {
    while kind p input == lex.Lower && p.fault == OK {
      let word = leaf p input Name
      append p words word
      expect p input lex.Dot "\".\""
    }
    if kind p input != lex.Upper then fail p "a name"
  }
  let n = leaf p input tag
  p.nodes[int n].a = words.head
  n
}

fn number p ref Parser, input ref Input -> u32 = {
  let lit = input.tokens[p.pos]
  let n = leaf p input Integer
  let next = input.tokens[p.pos]
  if next.offset == lit.offset + lit.length && (next.kind == lex.Lower || next.kind == lex.Upper || next.kind == lex.Full) then {
    report p Lexical "a number takes a unit in an expression alone"
  }
  n
}

fn starts_type k lex.Kind -> bool = k == lex.Lower || k == lex.Upper || k == lex.Lparen || k == lex.Ref || k == lex.Full

type TypePhase = enum#byte Start#0 | Element#1 | Group#2 | TypeArgs#3 | Inputs#4 | Results#5

type TypeFrame = rec
  phase TypePhase,
  node u32,
  head u32,
  tail u32,
  argument bool

-- Each level represents a pending type. Siblings, including the
-- arguments of a named type, reuse the same level.
fn type_expr p ref Parser, input ref Input, depth int -> u32 = {
  var frames = arr 64 TypeFrame
  var level = 0
  var child = u32 0
  while level >= 0 && p.fault == OK {
    if level + depth >= 64 then {
      report p Nesting "deeper than 64"
      return 0
    }
    var f = frames[level]
    var more = false
    match f.phase {
      Start => {
        let full = accept p input lex.Full
        let k = kind p input
        let word = text p input
        if k == lex.Upper || k == lex.Lower && input.tokens[p.pos + 1].kind == lex.Dot then {
          f.node = qualified p input NamedType
          f.phase = TypeArgs
          more = !f.argument && type_at input p.pos
        } else if full then fail p "a type's full name" else if k == lex.Lparen then {
          if input.tokens[p.pos + 1].kind == lex.Fn then {
            f.node = leaf p input FunctionType
            advance p input
            f.phase = Inputs
            if accept p input lex.Arrow then f.phase = Results
            if f.phase == Inputs && !starts_type (kind p input) then {
              expect p input lex.Rparen "\")\""
            } else more = true
          } else {
            advance p input
            f.phase = Group
            more = true
          }
        } else if k != lex.Lower && k != lex.Ref then fail p "a type" else if primitive word then f.node = leaf p input Primitive else if !constructor word then report p UnknownType "" else if f.argument then report p TypeArgument "" else {
          f.node = leaf p input Constructor
          if (lex.same word "arr" || lex.same word "buffer") && has_count input p.pos then {
            var count = u32 0
            if kind p input == lex.Integer then count = number p input else {
              if kind p input == lex.Full then advance p input
              count = qualified p input Name
            }
            p.nodes[int f.node].kind = Fixed
            p.nodes[int f.node].a = count
          }
          f.phase = Element
          more = true
        }
      }
      Element => {
        if p.nodes[int f.node].kind == Fixed then p.nodes[int f.node].b = child else p.nodes[int f.node].a = child
      }
      Group => {
        expect p input lex.Rparen "\")\""
        f.node = child
      }
      TypeArgs | Inputs | Results => {
        if f.head == 0 then f.head = child else p.nodes[int f.tail].next = child
        f.tail = child
        if f.phase == TypeArgs then {
          p.nodes[int f.node].b = f.head
          more = type_at input p.pos
        } else if accept p input lex.Comma then more = true else {
          if f.phase == Inputs then p.nodes[int f.node].a = f.head else p.nodes[int f.node].b = f.head
          if f.phase == Inputs && accept p input lex.Arrow then {
            f.phase = Results
            f.head = 0
            more = true
          } else expect p input lex.Rparen "\")\""
        }
      }
    }
    if more && f.phase == Results && f.head == 0 && !starts_type (kind p input) then fail p "a type"
    if more then {
      frames[level] = f
      level = level + 1
      if level < 64 then frames[level] = TypeFrame { argument = f.phase == TypeArgs }
    } else {
      child = f.node
      level = level - 1
    }
  }
  child
}

fn parameters p ref Parser, input ref Input, typed bool -> u32 = {
  var list = Frame { }
  while kind p input == lex.Lower && p.fault == OK {
    let param = leaf p input Parameter
    let k = kind p input
    if typed || k != lex.Comma && k != lex.Arrow && k != lex.Equal && k != lex.Semi && k != lex.Bar && k != lex.Rparen then {
      let ty = type_expr p input 0
      p.nodes[int param].a = ty
      if typed && accept p input lex.In then {
        p.nodes[int param].b = u32 p.pos
        expect p input lex.Lower "a field's name"
      }
      if typed && kind p input == lex.Lower && lex.same (text p input) "deprecated" then {
        p.nodes[int param].flags = 2
        advance p input
      }
    }
    append p list param
    if !accept p input lex.Comma then break
    if kind p input != lex.Lower then fail p "a parameter"
  }
  list.head
}

fn fits token str, maximum u64 -> bool = {
  var base = u64 10
  var value = u64 0
  var start = 0
  if token.len > 2 && token[1] == 120 then {
    base = 16
    start = 2
  }
  for c in token[start..token.len] {
    var digit = u64 c - 48
    if c >= 97 then digit = u64 c - 87 else if c >= 65 then digit = u64 c - 55
    if value > (maximum - digit) / base then return false
    value = value * base + digit
  }
  true
}

fn enumeration p ref Parser, input ref Input -> u32 = {
  let n = leaf p input Enumeration
  var tag = 0
  var maximum = u64 0
  if accept p input lex.Hash then {
    tag = p.pos
    let word = text p input
    if lex.same word "byte" then maximum = 255 else if lex.same word "u16" then maximum = 65535 else if lex.same word "u32" then maximum = 0xffffffff else if lex.same word "u64" then maximum = 0xffffffffffffffff else {
      fail p "a tag type, one of byte, u16, u32 and u64"
      return 0
    }
    let ty = leaf p input Primitive
    p.nodes[int n].b = ty
    if kind p input == lex.Semi && input.tokens[p.pos].length == 0 then advance p input
  }
  var variants = Frame { }
  var index = u32 0
  while p.fault == OK {
    if kind p input != lex.Upper then {
      fail p "a variant"
      return 0
    }
    let v = leaf p input Variant
    if tag == 0 then p.nodes[int v].d = index else {
      expect p input lex.Hash "\"#\""
      if kind p input != lex.Integer then {
        fail p "an unsigned integer tag"
        return 0
      }
      if !fits (text p input) maximum then {
        report p TagOverflow (spelling input tag)
        return 0
      }
      let lit = number p input
      p.nodes[int v].b = lit
    }
    let fields = parameters p input true
    p.nodes[int v].a = fields
    append p variants v
    index = index + 1
    if kind p input == lex.Semi && input.tokens[p.pos].length == 0 && input.tokens[after input p.pos].kind == lex.Bar then advance p input
    if !accept p input lex.Bar then break
  }
  p.nodes[int n].a = variants.head
  n
}

fn data_definition p ref Parser, input ref Input, tag Kind -> u32 = {
  advance p input
  if kind p input != lex.Lower then {
    if tag != Constant then fail p "a name" else if kind p input != lex.Upper then fail p "a constant name"
  }
  if p.fault != OK then return 0
  p.name = p.pos
  let d = leaf p input tag
  let ty = type_expr p input 0
  p.nodes[int d].a = ty
  if tag == Persist then {
    if accept p input lex.In then {
      p.nodes[int d].b = u32 p.pos
      expect p input lex.Lower "a storage namespace"
    }
    return d
  }
  if tag == Global then {
    var attrs = Frame { }
    if kind p input == lex.Align then {
      let a = leaf p input Align
      if kind p input != lex.Integer then {
        fail p "an alignment"
        return 0
      }
      let value = number p input
      p.nodes[int a].a = value
      append p attrs a
    }
    if kind p input == lex.Section then {
      let a = leaf p input Section
      if kind p input != lex.String then fail p "a section name"
      let value = leaf p input String
      p.nodes[int a].a = value
      append p attrs a
    }
    p.nodes[int d].c = attrs.head
    if kind p input != lex.Equal then return d
  }
  expect p input lex.Equal "\"=\""
  if p.fault != OK then return 0
  p.stmt = 1
  if tag == Constant && kind p input == lex.Lower && lex.same (text p input) "blob" && input.tokens[p.pos + 1].kind == lex.String then {
    advance p input
    let s = text p input
    if let _ = std.base58.decode32 s[1..s.len - 1] then {
      let blob = leaf p input Blob
      p.nodes[int d].b = blob
    } else report p Literal "a blob id is the base58 of 32 bytes"
  } else {
    let expr = body p input
    p.nodes[int d].b = expr
  }
  d
}

fn definition p ref Parser, input ref Input -> u32 = {
  if accept p input lex.Type then {
    if kind p input != lex.Upper then fail p "a type name"
    if p.fault == OK then p.name = p.pos
    let d = leaf p input Type
    var args = Frame { }
    while kind p input == lex.Upper && p.fault == OK {
      if input.tokens[p.pos].length != 1 then {
        report p TypeParameter ""
        return 0
      }
      let arg = leaf p input NamedType
      append p args arg
    }
    p.nodes[int d].b = args.head
    expect p input lex.Equal "\"=\""
    if kind p input == lex.Rec then {
      let fields = leaf p input Record
      let params = parameters p input true
      p.nodes[int fields].a = params
      p.nodes[int d].a = fields
    } else if kind p input == lex.Enum then {
      let e = enumeration p input
      p.nodes[int d].a = e
    } else if kind p input == lex.Lower && lex.same (text p input) "point" && type_at input (after input p.pos) then {
      let point = leaf p input Constructor
      let span = type_expr p input 0
      p.nodes[int point].a = span
      p.nodes[int d].a = point
    } else {
      let ty = type_expr p input 0
      p.nodes[int d].a = ty
    }
    return d
  }
  let k = kind p input
  if k == lex.Const then return data_definition p input Constant
  if k == lex.Global then return data_definition p input Global
  if k == lex.Persist then return data_definition p input Persist
  var flags = byte 0
  if accept p input lex.Raw then flags = 1 else if k == lex.Lower && lex.same (text p input) "scrub" && input.tokens[p.pos + 1].kind == lex.Fn then {
    flags = 2
    advance p input
  }
  expect p input lex.Fn (if flags == 0 then "a definition" else "\"fn\"")
  if kind p input != lex.Lower then fail p "a name"
  if p.fault == OK then p.name = p.pos
  let d = leaf p input Function
  p.nodes[int d].flags = flags
  let params = parameters p input false
  p.nodes[int d].a = params
  if accept p input lex.Arrow then {
    var results = Frame { }
    loop {
      let ty = type_expr p input 0
      append p results ty
      if !accept p input lex.Comma then break
    }
    p.nodes[int d].b = results.head
  }
  if accept p input lex.Equal then {
    p.stmt = 1
    p.start = p.pos
    let expr = body p input
    p.nodes[int d].c = expr
  } else if flags == 2 then report p Syntax "scrub fn requires a body"
  d
}

fn file p ref Parser, input ref Input = {
  push p.nodes Node { }
  var entries = Frame { }
  comments p input
  var count = 0
  while kind p input != lex.End && p.fault == OK {
    let d = definition p input
    if p.fault != OK then return
    if kind p input != lex.Semi then {
      fail p "the end of the line or \";\""
      return
    }
    let semi = input.tokens[p.pos]
    p.pos = p.pos + 1
    if kind p input == lex.Comment then {
      var beside = true
      for b in input.source[int semi.offset..int input.tokens[p.pos].offset] {
        if b == 10 || b == 13 then beside = false
      }
      if beside then {
        let c = add p Comment (u32 p.pos)
        if p.last == 0 then p.comments = c else p.nodes[int p.last].next = c
        p.pos = p.pos + 1
      }
    }
    p.nodes[int d].d = p.comments
    p.comments = 0
    p.last = 0
    p.name = 0
    p.stmt = 0
    append p entries d
    count = count + 1
    if count > 4096 then report p Limit "more than 4096 definitions and free comments in one file"
    comments p input
  }
  p.first = entries.head
}
