-- SYNTAX TEST "Packages/Garden/glang.sublime-syntax"
-- The scopes of tools/sublime-text/glang.sublime-syntax on every kind of
-- token of lang/lex.c: each line is followed by the scopes its tokens get.
-- Not canonical glang, and not meant to be: tools/format.sh leaves it alone.

-- a comment, with fn and 12ab in it
-- <- comment.line.double-dash.glang
--                 ^^ comment.line.double-dash.glang
type Item = rec id int, w float;
-- <- keyword.declaration.type.glang
--   ^^^^ entity.name.type.glang
--          ^^^ keyword.declaration.struct.glang
--              ^^ variable.other.member.glang
--                 ^^^ storage.type.primitive.glang
--                    ^ punctuation.separator.fields.glang
--                      ^ variable.other.member.glang
--                        ^^^^^ storage.type.primitive.glang
--                             ^ punctuation.terminator.glang
type Node = rec key int, left opt link Node, right opt link Node;
--                       ^^^^ variable.other.member.glang
--                            ^^^ storage.type.glang
--                                ^^^^ storage.type.glang
--                                     ^^^^ support.type.glang
type Shape = enum Circle r float | Rect w float, h float | Dot;
--           ^^^^ keyword.declaration.enum.glang
--                ^^^^^^ entity.name.constant.variant.glang
--                       ^ variable.other.member.glang
--                               ^ punctuation.separator.variants.glang
--                                 ^^^^ entity.name.constant.variant.glang
--                                               ^ variable.other.member.glang
--                                                         ^^^ entity.name.constant.variant.glang
--                                                            ^ punctuation.terminator.glang
type Kind = enum#u32 First#100 | Last#0x200;
--              ^ punctuation.separator.tag.glang
--               ^^^ storage.type.primitive.glang
--                   ^^^^^ entity.name.constant.variant.glang
--                        ^ punctuation.separator.tag.glang
--                         ^^^ constant.numeric.integer.decimal.glang
--                             ^ punctuation.separator.variants.glang
--                               ^^^^ entity.name.constant.variant.glang
--                                    ^^^^^ constant.numeric.integer.hexadecimal.glang
type Geometry = enum#u32 Circle#100 r float | Rect#0x200 w float, h float | Dot#101;
--                                  ^ variable.other.member.glang
--                                    ^^^^^ storage.type.primitive.glang
--                                            ^^^^ entity.name.constant.variant.glang
--                                                 ^^^^^ constant.numeric.integer.hexadecimal.glang
--                                                                ^ variable.other.member.glang
--                                                                          ^^^ entity.name.constant.variant.glang
type Small = enum#byte A#1 | B#2;
--                ^^^^ storage.type.primitive.glang
--                     ^ entity.name.constant.variant.glang
type Wide = enum # u64 A#1;
--               ^ punctuation.separator.tag.glang
--                 ^^^ storage.type.primitive.glang
--                      ^ punctuation.separator.tag.glang
fn mul a int, b int -> int = a * b;
-- <- keyword.declaration.function.glang
-- ^^^ entity.name.function.glang
--     ^ variable.parameter.glang
--            ^ variable.parameter.glang
--                  ^^ punctuation.separator.result.glang
--                         ^ keyword.operator.assignment.glang
--                             ^ keyword.operator.arithmetic.glang
fn send ch cap Channel, msg view byte, gift opt cap Any;
--      ^^ variable.parameter.glang
--         ^^^ storage.type.glang
--             ^^^^^^^ support.type.glang
--                      ^^^ variable.parameter.glang
--                          ^^^^ storage.type.glang
--                               ^^^^ storage.type.primitive.glang
--                                     ^^^^ variable.parameter.glang
--                                                     ^ punctuation.terminator.glang
fn pong a rchan int, b wchan int;
--        ^^^^^ storage.type.glang
--                     ^^^^^ storage.type.glang
fn tail s str, xs slice int -> str;
--        ^^^ storage.type.primitive.glang
--                ^^^^^ storage.type.glang
--                      ^^^ storage.type.primitive.glang
--                             ^^^ storage.type.primitive.glang
fn filter xs view T, keep (fn T -> bool) -> buffer T;
--                   ^^^^ variable.parameter.glang
--                        ^ punctuation.section.parens.begin.glang
--                         ^^ keyword.declaration.function.glang
--                                 ^^^^ storage.type.primitive.glang
--                                     ^ punctuation.section.parens.end.glang
--                                          ^^^^^^ storage.type.glang
fn put to @std.utf8.Text, n int -> @std.Width;
--        ^ punctuation.accessor.glang
--             ^^^^ meta.function.glang - constant.numeric
--                  ^^^^ support.type.glang
--                                 ^ punctuation.accessor.glang
--                                      ^^^^^ support.type.glang
type Span = rec fooBar buffer int, text view int in fooBar;
--              ^^^^^^ variable.other.member.glang
--                                                  ^^^^^^ meta.struct.glang - support.type
type Doc = rec prog prog Span, obj obj opened Span;
--             ^^^^ variable.other.member.glang
--                  ^^^^ storage.type.glang
--                             ^^^ variable.other.member.glang
--                                 ^^^ storage.type.glang
--                                     ^^^^^^ storage.type.glang
fn item x obj.Item;
--        ^^^ meta.function.glang - storage
type MonoTime = point Duration;
--            ^ keyword.operator.assignment.glang
--              ^^^^^ storage.type.glang
--                    ^^^^^^^^ support.type.glang
type Spot = point.Spot;
--          ^^^^^ meta.type.glang - storage
type Spots = rec point arr 4 int;
--               ^^^^^ variable.other.member.glang
fn same x, y = x == y;
--      ^ variable.parameter.glang
--         ^ variable.parameter.glang
--               ^^ keyword.operator.comparison.glang
global count int = 0;
-- <- keyword.declaration.variable.glang
--     ^^^^^ entity.name.variable.glang
--                 ^ constant.numeric.integer.decimal.glang
persist doc Doc 4;
-- <- keyword.declaration.variable.glang
--      ^^^ entity.name.variable.glang
--          ^^^ support.type.glang
--              ^ constant.numeric.integer.decimal.glang
const KIND_PRESENT u32 = 3;
-- <- keyword.declaration.constant.glang
--    ^^^^^^^^^^^^ entity.name.constant.glang
--                 ^^^ storage.type.primitive.glang
--                       ^ constant.numeric.integer.decimal.glang
const LIMIT int = 4 * KIND_PRESENT;
--                    ^^^^^^^^^^^^ support.type.glang
raw fn barrier = asm "dsb sy; msr x, {v}\n" v;
-- <- storage.modifier.raw.glang
--     ^^^^^^^ entity.name.function.glang
--               ^^^ keyword.other.asm.glang
--                   ^^^^ string.quoted.double.glang
--                                   ^^^ constant.other.placeholder.glang
--                                      ^^ constant.character.escape.glang
-- Without ";" (docs/lang.md 2, "Semicolons"): a line that ends after a
-- name, a literal or a closing bracket ends the definition, and one that
-- ends after rec or a "," goes on.
type Point = rec x int, y int
-- <- keyword.declaration.type.glang
--                        ^^^ meta.struct.glang storage.type.primitive.glang
type Wide = rec
-- <- keyword.declaration.type.glang
--   ^^^^ entity.name.type.glang
--          ^^^ keyword.declaration.struct.glang
  first int,
--^^^^^ meta.struct.glang variable.other.member.glang
--      ^^^ storage.type.primitive.glang
  last buffer 8 byte  -- the last field
--^^^^ meta.struct.glang variable.other.member.glang
--     ^^^^^^ storage.type.glang
--                    ^^ comment.line.double-dash.glang - meta.type
type Kind = enum One | Two n int
-- <- keyword.declaration.type.glang - meta.struct
--                     ^^^ entity.name.constant.variant.glang
type Text = arr byte
-- <- keyword.declaration.type.glang - meta.enum
--          ^^^ storage.type.glang
fn decl a int, b int -> int
-- <- keyword.declaration.function.glang - meta.type
-- ^^^^ entity.name.function.glang
--                      ^^^ storage.type.primitive.glang
fn bare
-- <- keyword.declaration.function.glang
-- ^^^^ entity.name.function.glang
persist boots int
-- <- keyword.declaration.variable.glang - meta.function
--      ^^^^^ entity.name.variable.glang
global ring arr 4 byte align 8
-- <- keyword.declaration.variable.glang
--                     ^^^^^ storage.modifier.glang
const HALF int = 2
-- <- keyword.declaration.constant.glang
--    ^^^^ entity.name.constant.glang
const in_total int = 3
-- <- keyword.declaration.constant.glang
--    ^^^^^^^^ entity.name.constant.glang
--             ^^^ meta.variable.glang storage.type.primitive.glang
--                   ^ constant.numeric.integer.decimal.glang - meta.variable
resource DAY "shaders/day.wgsl"
-- <- keyword.declaration.constant.glang
--       ^^^ entity.name.constant.glang
--           ^^^^^^^^^^^^^^^^^^ string.quoted.double.glang - meta.variable
resource NIGHT "night.png" = v1 "00ff" 7
-- <- keyword.declaration.constant.glang
--       ^^^^^ entity.name.constant.glang
--                           ^^ variable.other.glang
type Tag = enum#u32 A # 1 resource Resource | B # 2 n byte
--                        ^^^^^^^^ variable.other.member.glang
resource LAST "last.png"
-- <- keyword.declaration.constant.glang - meta.enum
--       ^^^^ entity.name.constant.glang
fn mid = resource DAY "x"
--       ^^^^^^^^ variable.other.glang
fn bodyless =
resource DAY
-- <- variable.other.glang
type Reply = enum#u32 C # 3 n byte,
--                          ^ variable.other.member.glang
resource Resource
-- <- meta.enum.glang variable.other.member.glang
fn twice x int -> int = x * 2
-- <- keyword.declaration.function.glang
-- ^^^^^ entity.name.function.glang
fn main = {
-- ^^^^ entity.name.function.glang
--        ^ punctuation.section.block.begin.glang
  let a, b = f 0x1F 2.5;
--^^^ keyword.declaration.variable.glang
--    ^ variable.other.readwrite.glang
--       ^ variable.other.readwrite.glang
--             ^^ constant.numeric.base.glang
--               ^^ constant.numeric.integer.hexadecimal.glang
--                  ^^^ constant.numeric.float.decimal.glang
  let _, right = pair ();
--    ^ variable.language.glang
--       ^^^^^ variable.other.readwrite.glang
  var pool = buffer Node;
--^^^ keyword.declaration.variable.glang
--    ^^^^ variable.other.readwrite.glang
--           ^^^^^^ storage.type.glang
--                  ^^^^ support.type.glang
  let buffer = encode pool;
--    ^^^^^^ variable.other.readwrite.glang
  let back = decode buffer 4 Node buffer;
--                  ^^^^^^ storage.type.glang
--                                ^^^^^^ variable.other.glang
  let p = decode prog int b; spawn prog main "a" (prog lib.main) (decode prog lib.T b);
--               ^^^^ storage.type.glang
--                           ^^^^^ keyword.control.flow.glang
--                                 ^^^^ keyword.control.flow.glang
--                                                ^^^^ support.function.builtin.glang
--                                                     ^^^ variable.other.glang
--                                                                       ^^^^ storage.type.glang
  let o = opened (ref s) "a"; draw view m.w; decode opt @lib.T b; decode arr lib.N T b;
--        ^^^^^^ variable.other.glang
--                                 ^^^^ variable.other.glang
--                                                  ^^^ storage.type.glang
--                                                                       ^^^ storage.type.glang
  store b 8 (walltime ()); load u32 b 8; encode 5; print true "\n"; sleep @lib.n; sha256 `use`;
--^^^^^ support.function.builtin.glang
--           ^^^^^^^^ support.function.builtin.glang
--                         ^^^^ support.function.builtin.glang
--                                       ^^^^^^ support.function.builtin.glang
--                                                 ^^^^^ support.function.builtin.glang
--                                                                  ^^^^^ support.function.builtin.glang
--                                                                                ^^^^^^ support.function.builtin.glang
  memread m 0 b; memwrite m 0 b; recordhashstep slot key 0 n state; yield ();
--^^^^^^^ support.function.builtin.glang
--               ^^^^^^^^ support.function.builtin.glang
--                               ^^^^^^^^^^^^^^ support.function.builtin.glang
--                                                                  ^^^^^ support.function.builtin.glang
  for f in 0..frames { frames = frames + load; f store, monotime; if store then s.load 1; };
--            ^^^^^^ variable.other.glang
--                     ^^^^^^ variable.other.glang
--                              ^^^^^^ variable.other.glang
--                                       ^^^^ variable.other.glang
--                                               ^^^^^ variable.other.glang
--                                                      ^^^^^^^^ variable.other.glang
--                                                                   ^^^^^ variable.other.glang
--                                                                                ^^^^ variable.other.member.glang
  print "drew " frames " at " load "\n"; ns ticks n; f (a) store b; if load b 0 then store b 1;
--              ^^^^^^ variable.other.glang
--                            ^^^^ variable.other.glang
--                                          ^^^^^ variable.other.glang
--                                                         ^^^^^ variable.other.glang
--                                                                     ^^^^ support.function.builtin.glang
--                                                                                   ^^^^^ support.function.builtin.glang
  spawn prog cell.main "a"; std.display.frames Shown; decode buffer a.b.T c;
--^^^^^ keyword.control.flow.glang
--      ^^^^ keyword.control.flow.glang
--                                      ^^^^^^ variable.other.member.glang
--                                                           ^^^^^^ storage.type.glang
  resource = resource c + resource DAY;
--^^^^^^^^ variable.other.glang
--           ^^^^^^^^ variable.other.glang
--                        ^^^^^^^^ variable.other.glang
  var cur = ref pool[0];
--          ^^^ storage.modifier.reference.glang
--                  ^ punctuation.section.brackets.begin.glang
--                   ^ meta.brackets.glang constant.numeric.integer.decimal.glang
  use std.fs std.scene;
--^^^ keyword.declaration.namespace.glang
  for i in 0..n { push pool Node { i, None, None }; };
--^^^ keyword.control.conditional.glang
--      ^^ keyword.control.conditional.glang
--          ^^ keyword.operator.range.glang
--                ^^^^ support.function.builtin.glang
--                                    ^^^^ constant.language.option.glang
--                               ^ meta.block.glang meta.block.glang punctuation.section.block.begin.glang
  if let x = recv ch then print "got " x.len "\n" else exit 1;
--^^ keyword.control.conditional.glang
--   ^^^ keyword.declaration.variable.glang
--       ^ variable.other.readwrite.glang
--           ^^^^ support.function.builtin.glang
--                   ^^^^ keyword.control.conditional.glang
--                        ^^^^^ support.function.builtin.glang
--                              ^^^^^^ string.quoted.double.glang
--                                      ^ punctuation.accessor.glang
--                                       ^^^ variable.other.member.glang
--                                                     ^^^^ support.function.builtin.glang
  let w2 = clone w; drop w2;
--         ^^^^^ support.function.builtin.glang
--                  ^^^^ support.function.builtin.glang
  let tx, rx = channel int 4;
--             ^^^^^^^ support.function.builtin.glang
--                     ^^^ storage.type.primitive.glang
  match s { Circle r => 3.14 * r * r; Dot => 0; };
--^^^^^ keyword.control.conditional.glang
--          ^^^^^^ support.type.glang
--                   ^^ punctuation.separator.arm.glang
  assert x > 0 && true || !false; panic "no";
--^^^^^^ keyword.other.glang
--             ^^ keyword.operator.logical.glang
--                ^^^^ constant.language.boolean.glang
--                        ^ keyword.operator.logical.glang
--                                ^^^^^ keyword.other.glang
  try send ch (Pong { n + 1 }); return n from outer;
--^^^ keyword.control.flow.glang
--            ^ punctuation.section.parens.begin.glang
--             ^^^^ meta.group.glang support.type.glang
--                              ^^^^^^ keyword.control.flow.glang
--                                       ^^^^ keyword.control.flow.glang
  filter xs { it > 0; }; let c = copy r;
--            ^^ variable.language.glang
--                               ^^^^ keyword.operator.word.glang
  a - -b; x = 12ab + 0x; fooBar & y;
--    ^ keyword.operator.arithmetic.glang
--            ^^ constant.numeric.integer.decimal.glang
--              ^^ constant.numeric.suffix.glang
--                   ^^ invalid.illegal.numeric.glang
--                       ^^^^^^ variable.other.glang
--                              ^ keyword.operator.bitwise.glang
  x = 2in_total + 2.5cM * 7 - 12then - 0x12px + 1.5if;
--    ^ constant.numeric.integer.decimal.glang
--     ^^^^^^^^ constant.numeric.suffix.glang
--                ^^^ constant.numeric.float.decimal.glang
--                   ^^ constant.numeric.suffix.glang
--                        ^ constant.numeric.integer.decimal.glang
--                            ^^^^^^ invalid.illegal.numeric.glang
--                                     ^^^^^^ invalid.illegal.numeric.glang
--                                              ^^^^^ invalid.illegal.numeric.glang
  fn_one = letCase; _y;
--^^^^^^ variable.other.glang
--         ^^^^^^^ variable.other.glang
--                  ^ invalid.illegal.character.glang
--                   ^ variable.other.glang
  x = 12_ms + 0x_Foo - 1_9;
--    ^^ constant.numeric.integer.decimal.glang
--      ^ invalid.illegal.character.glang
--       ^^ variable.other.glang
--            ^^ invalid.illegal.numeric.glang
--              ^ invalid.illegal.character.glang
--               ^^^ support.type.glang
--                      ^ invalid.illegal.character.glang
--                       ^ constant.numeric.integer.decimal.glang
  x = 1_0x1F + 1_12then + 1_0x + 1_2.5;
--      ^^ constant.numeric.integer.hexadecimal.glang constant.numeric.base.glang
--        ^^ constant.numeric.integer.hexadecimal.glang
--               ^^^^^^ invalid.illegal.numeric.glang
--                          ^^ invalid.illegal.numeric.glang
--                                 ^^^ constant.numeric.float.decimal.glang
  x = 5@KB + @`use`;
--     ^ punctuation.accessor.glang
--      ^^ support.type.glang
--           ^ punctuation.accessor.glang
--            ^^^^^ variable.other.glang
  x = @std.scene.put 5@ms; @ y; @1;
--    ^ punctuation.accessor.glang
--     ^^^ variable.other.glang
--                   ^ constant.numeric.integer.decimal.glang
--                    ^ punctuation.accessor.glang
--                     ^^ variable.other.glang
--                         ^ invalid.illegal.character.glang
--                              ^ invalid.illegal.character.glang
  x = a & b ^ c << 2 >> 1 <= 3 && d # 1;
--      ^ keyword.operator.bitwise.glang
--          ^ keyword.operator.bitwise.glang
--              ^^ keyword.operator.bitwise.glang
--                   ^^ keyword.operator.bitwise.glang
--                        ^^ keyword.operator.comparison.glang
--                             ^^ keyword.operator.logical.glang
--                                  ^ punctuation.separator.tag.glang
  write "unterminated
--      ^^^^^^^^^^^^^ string.quoted.double.glang invalid.illegal.unterminated-string.glang
--                   ^ - invalid
  write "ends in a backslash\
--      ^^^^^^^^^^^^^^^^^^^^^ string.quoted.double.glang invalid.illegal.unterminated-string.glang
  asm "dsb
--^^^ keyword.other.asm.glang
--    ^^^^ string.quoted.double.glang invalid.illegal.unterminated-string.glang
  write "a" "b;
--      ^^^ string.quoted.double.glang - invalid
--          ^^^ string.quoted.double.glang invalid.illegal.unterminated-string.glang
};
-- <- punctuation.section.block.end.glang
)
-- <- invalid.illegal.stray.glang
fn f a (fn int;
--            ^ punctuation.terminator.glang - meta.function-type
fn g = a[(b;
--         ^ punctuation.terminator.glang - meta.group - meta.brackets
fn h = 1;
-- <- keyword.declaration.function.glang
