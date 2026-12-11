-- Unicode 16.0.0, UAX #14 revision 53. A token is one line-break base
-- and its LB9 continuations. Three tokens of lookahead cover the longest
-- right context (the prefix, delimiter, decimal mark and digit in LB25).

const MUST byte = 2
const EDGE u32 = 63
const INITIAL u32 = 1 << 24
const FINAL u32 = 1 << 25
const EAST u32 = 1 << 26
const UNASSIGNED_PICTOGRAPH u32 = 1 << 27

type Token = rec
  cp u32,
  kind u32,
  flags u32,
  start int,
  end int,
  joiner bool,
  southeast bool

type Reader = rec head Token

fn mandatory k u32 -> bool = k == unicode.data.BK || k == unicode.data.CR || k == unicode.data.LF || k == unicode.data.NL

-- Whether this scalar ends a hard line (CR LF together end one).
fn hard cp u32 -> bool = mandatory (unicode.properties cp >> 18 & 63)

-- Number of bytes in the mandatory separator at i, zero for ordinary
-- text. CR LF is one separator. Continuation bytes are never starts.
fn separator s str, i int -> int = {
  let c = s[i]
  if c >= 14 && c < 192 then return 0
  let cp, n = codepoint s i
  if !hard cp then return 0
  if cp == 13 && i + 1 < s.len && s[i + 1] == 10 then 2 else n
}

-- The paragraph at start ends before a mandatory separator. Leave an
-- empty paragraph after a final separator.
fn paragraph s str, start int -> int, int = {
  var i = start
  while i < s.len {
    let n = separator s i
    if n != 0 then return i, i + n
    i = i + 1
  }
  i, i
}

fn scalar s str, pos int -> Token = {
  use unicode.data
  if pos == s.len then return Token { kind = EDGE, start = pos, end = pos }
  let cp, n = codepoint s pos
  let flags = unicode.properties cp
  var k = flags >> 18 & 63
  if k == data.H2 && (cp - 0xAC00) % 28 != 0 then k = data.H3
  let sa = k == data.SA
  if sa then k = data.AL
  Token { cp, k, flags, pos, pos + n, k == data.ZWJ, sa }
}

fn take s str, r ref Reader -> Token = {
  use unicode.data
  var t = r.head
  if t.kind == EDGE then return t
  r.head = scalar s t.end
  if mandatory t.kind || t.kind == data.SP || t.kind == data.ZW then return t
  if t.kind == data.CM || t.kind == data.ZWJ then {
    t.kind = data.AL
    t.flags = 0
  }
  while r.head.kind == data.CM || r.head.kind == data.ZWJ {
    t.end = r.head.end
    t.joiner = r.head.kind == data.ZWJ
    r.head = scalar s t.end
  }
  t
}

-- The context ending at left: the last non-space and whether it opened
-- a quotation, the numeric suffix of LB25, and the parity of a run of RI.
type History = rec
  prior Token,
  left Token,
  nonspace u32,
  opens bool,
  numeric bool,
  closednum bool,
  odd bool

fn pushleft h ref History, t Token = {
  use unicode.data
  let prev = h.left.kind
  h.prior = h.left
  h.left = t
  if t.kind != data.SP then {
    h.nonspace = t.kind
    h.opens = t.kind == data.QU && t.flags & INITIAL != 0 && (prev == EDGE || mandatory prev || prev == data.OP || prev == data.QU || prev == data.GL || prev == data.SP || prev == data.ZW)
  }
  h.closednum = h.numeric && (t.kind == data.CL || t.kind == data.CP)
  h.numeric = t.kind == data.NU || h.numeric && (t.kind == data.IS || t.kind == data.SY)
  h.odd = t.kind == data.RI && !h.odd
}

fn letter k u32 -> bool = k == unicode.data.AL || k == unicode.data.HL
fn affix k u32 -> bool = k == unicode.data.PR || k == unicode.data.PO
fn ideograph k u32 -> bool = k == unicode.data.ID || k == unicode.data.EB || k == unicode.data.EM
fn korean k u32 -> bool = k == unicode.data.JL || k == unicode.data.JV || k == unicode.data.JT || k == unicode.data.H2 || k == unicode.data.H3
fn aksara t Token -> bool = t.kind == unicode.data.AK || t.kind == unicode.data.AS || t.cp == 0x25CC

-- LB4..LB12a. LB9 was applied by take.
-- LB13..LB18. The lookahead distinguishes final quotes and fractions.
-- LB19..LB22. A soft hyphen is invisible; taking it requires a drawn
-- discretionary hyphen, which Garden does not yet produce.
-- LB23..LB25. numeric is a digit followed by zero or more separators;
-- closednum includes a closing bracket after that suffix.
-- LB26..LB28a. Within a complex-context word the kit offers grapheme
-- edges; the caller below checks the grapheme before accepting one.
-- LB29..LB31.
fn boundary h ref History, cur Token, ahead Token, nextkind u32 -> byte = {
  use unicode.data
  let left = h.left
  let a = left.kind
  let b = cur.kind
  let c = ahead.kind
  let p = h.prior.kind
  if a == data.CR && b == data.LF then return 0
  if mandatory a then return MUST
  if mandatory b || b == data.SP || b == data.ZW then return 0
  if h.nonspace == data.ZW then return 1
  if left.joiner || a == data.WJ || b == data.WJ || a == data.GL then return 0
  if b == data.GL && a != data.SP && a != data.BA && a != data.HY then return 0
  if b == data.CL || b == data.CP || b == data.EX || b == data.SY then return 0
  if h.nonspace == data.OP || h.opens then return 0
  if b == data.QU && cur.flags & FINAL != 0 && (c == EDGE || mandatory c || c == data.SP || c == data.GL || c == data.WJ || c == data.CL || c == data.QU || c == data.CP || c == data.EX || c == data.IS || c == data.SY || c == data.ZW) then return 0
  if a == data.SP && b == data.IS && c == data.NU then return 1
  if b == data.IS then return 0
  if (h.nonspace == data.CL || h.nonspace == data.CP) && b == data.NS then return 0
  if h.nonspace == data.B2 && b == data.B2 then return 0
  if a == data.SP then return 1
  if left.cp == 0xAD then return 0
  if b == data.QU && (cur.flags & INITIAL == 0 || left.flags & EAST == 0 || ahead.flags & EAST == 0) then return 0
  if a == data.QU && (left.flags & FINAL == 0 || cur.flags & EAST == 0 || h.prior.flags & EAST == 0) then return 0
  if a == data.CB || b == data.CB then return 1
  if (p == EDGE || mandatory p || p == data.SP || p == data.ZW || p == data.CB || p == data.GL) && (a == data.HY || left.cp == 0x2010) && b == data.AL then return 0
  if b == data.BA || b == data.HY || b == data.NS || a == data.BB then return 0
  if p == data.HL && (a == data.HY || a == data.BA && left.flags & EAST == 0) && b != data.HL then return 0
  if a == data.SY && b == data.HL || b == data.IN then return 0
  if letter a && b == data.NU || a == data.NU && letter b then return 0
  if a == data.PR && ideograph b || ideograph a && b == data.PO then return 0
  if affix a && letter b || letter a && affix b then return 0
  if affix b && (h.numeric || h.closednum) then return 0
  if affix a && (b == data.NU || b == data.OP && (c == data.NU || c == data.IS && nextkind == data.NU)) then return 0
  if (a == data.HY || a == data.IS || h.numeric) && b == data.NU then return 0
  if a == data.JL && (b == data.JL || b == data.JV || b == data.H2 || b == data.H3) then return 0
  if (a == data.JV || a == data.H2) && (b == data.JV || b == data.JT) then return 0
  if (a == data.JT || a == data.H3) && b == data.JT then return 0
  if korean a && b == data.PO || a == data.PR && korean b then return 0
  if letter a && letter b then return if left.southeast && cur.southeast then 1 else 0
  if a == data.AP && aksara cur || aksara left && (b == data.VF || b == data.VI) then return 0
  if aksara h.prior && a == data.VI && (b == data.AK || cur.cp == 0x25CC) then return 0
  if aksara left && aksara cur && c == data.VF then return 0
  if a == data.IS && letter b then return 0
  if (letter a || a == data.NU) && b == data.OP && cur.flags & EAST == 0 then return 0
  if a == data.CP && left.flags & EAST == 0 && (letter b || b == data.NU) then return 0
  if h.odd && b == data.RI then return 0
  if (a == data.EB || left.flags & UNASSIGNED_PICTOGRAPH != 0) && b == data.EM then return 0
  1
}
