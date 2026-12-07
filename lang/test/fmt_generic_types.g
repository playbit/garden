-- fmt: same
-- Generic types as the renderer writes them (lang.md 2, "Types"): a type's
-- parameters after its name, and after a type's name its arguments, one
-- word each or a type in parentheses. A name with arguments stands in
-- parentheses as an argument and after arr and buffer without a count,
-- where a name before a type is the count.
type Pair A B = rec a A, b B
type Result T E = enum Ok value T | Err error E | Empty
type Node T = rec value T, next opt link Node T
type Table K V = rec entries buffer (Pair K V), free arr 4 Pair K int, last opt Pair K V
fn f p ref Pair int str, q Pair (opt int) (Pair str (arr 4 byte)), r Pair (fn int -> int) (cap Memory) = {
  let tx, rx = channel (Pair int (opt str)) 4
  let out = buffer (Pair int int)
}
