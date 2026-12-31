-- Byte spans index the original source. Token tags agree with lang/lex.h
-- so the differential test can compare whole streams, including errors.
type Kind = enum#byte End#0 | Error#1 | Comment#2 | Lower#3 | Upper#4 | Integer#5 | Decimal#6 | String#7 | Lparen#8 | Rparen#9 | Lbrace#10 | Rbrace#11 | Lbracket#12 | Rbracket#13 | Comma#14 | Semi#15 | Dot#16 | Range#17 | Equal#18 | FatArrow#19 | Arrow#20 | Bar#21 | Plus#22 | Minus#23 | Star#24 | Slash#25 | Percent#26 | Bang#27 | Eq#28 | Ne#29 | Lt#30 | Le#31 | Gt#32 | Ge#33 | And#34 | Or#35 | Amp#36 | Caret#37 | Shl#38 | Shr#39 | Hash#40 | Full#41 | Fn#42 | Type#43 | Rec#44 | Enum#45 | Global#46 | Persist#47 | Const#48 | Let#49 | Var#50 | Ref#51 | Copy#52 | If#53 | Then#54 | Else#55 | For#56 | In#57 | Loop#58 | While#59 | Break#60 | Continue#61 | Return#62 | From#63 | Match#64 | Assert#65 | Panic#66 | Try#67 | Go#68 | Await#69 | Spawn#70 | Select#71 | Default#72 | Raw#73 | Asm#74 | At#75 | Align#76 | Section#77 | True#78 | False#79 | Use#80 | Blank#82 | Colon#83

type Token = rec
  offset u32,
  length u32,
  kind Kind,
  bad_escape bool

-- The source budget excludes the delimiters around a quoted identifier.
const MAX int = 2560 * 1024

const SOURCE_MAX int = 10 * 1024 * 1024
const EDIT_MAX int = SOURCE_MAX + 2 * MAX

type Unit = rec
  bytes int,
  quotes int,
  extra_ends int,
  tokens buffer Token

fn digit c byte -> bool = c >= 48 && c <= 57
fn lower c byte -> bool = c >= 97 && c <= 122
fn upper c byte -> bool = c >= 65 && c <= 90
fn letter c byte -> bool = lower c || upper c
fn word c byte -> bool = letter c || digit c || c == 95

fn same a str, b str -> bool = {
  if a.len != b.len then return false
  for i in 0..a.len { if a[i] != b[i] then return false }
  true
}

fn keyword s str -> Kind = {
  match s.len {
    2 => {
      if same s "fn" then return Fn
      if same s "if" then return If
      if same s "in" then return In
      if same s "go" then return Go
      if same s "at" then return At
    }
    3 => {
      if same s "rec" then return Rec
      if same s "let" then return Let
      if same s "var" then return Var
      if same s "ref" then return Ref
      if same s "for" then return For
      if same s "try" then return Try
      if same s "raw" then return Raw
      if same s "asm" then return Asm
      if same s "use" then return Use
    }
    4 => {
      if same s "type" then return Type
      if same s "enum" then return Enum
      if same s "copy" then return Copy
      if same s "then" then return Then
      if same s "else" then return Else
      if same s "loop" then return Loop
      if same s "from" then return From
      if same s "true" then return True
    }
    5 => {
      if same s "const" then return Const
      if same s "while" then return While
      if same s "break" then return Break
      if same s "match" then return Match
      if same s "panic" then return Panic
      if same s "await" then return Await
      if same s "spawn" then return Spawn
      if same s "align" then return Align
      if same s "false" then return False
    }
    6 => {
      if same s "global" then return Global
      if same s "return" then return Return
      if same s "assert" then return Assert
      if same s "select" then return Select
    }
    7 => {
      if same s "persist" then return Persist
      if same s "default" then return Default
      if same s "section" then return Section
    }
    8 => if same s "continue" then return Continue
    _ => { }
  }
  Lower
}

fn word_end s str, start int -> int = {
  var i = start
  while i < s.len && word s[i] { i = i + 1 }
  i
}

-- A decimal may have a unit. A keyword there, or a suffix on a hex
-- integer, belongs to the error span.
fn number s str, start int -> Kind, int = {
  var i = start
  var kind = Integer
  let hex = s[i] == 48 && i + 1 < s.len && s[i + 1] == 120
  if hex then {
    i = i + 2
    while i < s.len {
      let c = s[i]
      if !digit c && !(c >= 65 && c <= 70) && !(c >= 97 && c <= 102) then break
      i = i + 1
    }
    if i == start + 2 then kind = Error
  } else {
    while i < s.len && digit s[i] { i = i + 1 }
    if i + 1 < s.len && s[i] == 46 && digit s[i + 1] then {
      kind = Decimal
      i = i + 1
      while i < s.len && digit s[i] { i = i + 1 }
    }
  }
  if i < s.len && letter s[i] then {
    let end = word_end s i
    if hex || keyword s[i..end] != Lower then return Error, end
  }
  kind, i
}

fn escape c byte -> int = match c {
  110 => 10
  116 => 9
  114 => 13
  48 => 0
  34 | 92 => int c
  _ => -1
}

-- Unknown escapes still form a string token. Remember them while
-- scanning so repeated reads of a constant need no further scan.
fn quoted s str, start int, bad ref bool -> Kind, int = {
  var i = start + 1
  while i < s.len && s[i] != 10 {
    if s[i] == 34 then return String, i + 1
    if s[i] == 92 && i + 1 < s.len && s[i + 1] != 10 then {
      i = i + 1
      if escape s[i] < 0 then bad = true
    }
    i = i + 1
  }
  Error, i
}

fn punctuation c byte, next byte -> Kind, int = {
  match c {
    40 => return Lparen, 1
    41 => return Rparen, 1
    123 => return Lbrace, 1
    125 => return Rbrace, 1
    91 => return Lbracket, 1
    93 => return Rbracket, 1
    95 => if !word next then return Blank, 1
    35 => return Hash, 1
    44 => return Comma, 1
    58 => return Colon, 1
    59 => return Semi, 1
    43 => return Plus, 1
    42 => return Star, 1
    47 => return Slash, 1
    37 => return Percent, 1
    94 => return Caret, 1
    46 => {
      if next == 46 then return Range, 2
      return Dot, 1
    }
    61 => {
      if next == 61 then return Eq, 2
      if next == 62 then return FatArrow, 2
      return Equal, 1
    }
    45 => {
      if next == 62 then return Arrow, 2
      return Minus, 1
    }
    33 => {
      if next == 61 then return Ne, 2
      return Bang, 1
    }
    60 => {
      if next == 61 then return Le, 2
      if next == 60 then return Shl, 2
      return Lt, 1
    }
    62 => {
      if next == 61 then return Ge, 2
      if next == 62 then return Shr, 2
      return Gt, 1
    }
    38 => {
      if next == 38 then return And, 2
      return Amp, 1
    }
    124 => {
      if next == 124 then return Or, 2
      return Bar, 1
    }
    64 => if letter next || next == 96 then return Full, 1
    _ => { }
  }
  Error, 1
}

fn ends kind Kind -> bool = match kind {
  Error | Blank | Lower | Use | Upper | Integer | Decimal | String | True | False | Break | Continue | Return | Rparen | Rbracket | Rbrace => true
  _ => false
}

fn token s str, start int, next byte, bad ref bool -> Kind, int = {
  let c = s[start]
  if letter c then {
    let end = word_end s start
    return (if upper c then Upper else keyword s[start..end]), end
  }
  if digit c then return number s start
  if c == 34 then return quoted s start bad
  let kind, width = punctuation c next
  var i = start + width
  if kind == Error then { while i < s.len && s[i] & 192 == 128 { i = i + 1 } }
  kind, i
}

-- Append one file, including its End token. An implicit semicolon is
-- at the preceding token's end even when a comment follows whitespace.
fn scan u ref Unit, s str -> str = scan_at u s u.bytes

-- Token offsets can address immutable pack bytes directly. Charge
-- each occurrence of a definition against the unit budget.
fn scan_at u ref Unit, s str, base int -> str = {
  if s.len > EDIT_MAX - u.bytes then return "source exceeds edit capacity"
  var i = 0
  var pending = false
  var quotes = u.quotes
  while u.tokens.len < MAX + u.extra_ends {
    let end = i
    var broke = false
    while i < s.len {
      let c = s[i]
      if c == 10 then broke = true else if c != 32 && c != 9 && c != 13 then break
      i = i + 1
    }
    let next = if i + 1 < s.len then s[i + 1] else byte 0
    let comment = i < s.len && s[i] == 45 && next == 45
    if pending && (broke || i == s.len || comment) then {
      push u.tokens Token { u32 (base + end), 0, Semi, false }
      pending = false
      continue
    }
    if i == s.len then {
      push u.tokens Token { u32 (base + i), 0, End, false }
      if u.bytes + i - quotes > SOURCE_MAX then return "the source is larger than 10485760 bytes excluding identifier quotes"
      u.bytes = u.bytes + i
      u.quotes = quotes
      return ""
    }
    if comment then {
      let start = i
      while i < s.len && s[i] != 10 { i = i + 1 }
      push u.tokens Token { u32 (base + start), u32 (i - start), Comment, false }
      pending = false
    } else if s[i] == 96 && i + 5 <= s.len && same s[i..i + 5] "`use`" then {
      push u.tokens Token { u32 (base + i + 1), 3, Lower, false }
      i = i + 5
      quotes = quotes + 2
      pending = true
    } else {
      var bad = false
      let kind, limit = token s i next bad
      push u.tokens Token { u32 (base + i), u32 (limit - i), kind, bad }
      i = limit
      pending = ends kind
    }
  }
  "the source has more than 2621440 tokens"
}
