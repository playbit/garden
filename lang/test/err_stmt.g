-- expect: E001 f:1 Unexpected expected the end of the line or ";", got the keyword "let"
-- expect: E001 f:1 Unexpected expected a name, got "="
-- expect: E001 f:1 Unexpected expected "=", got "1"
-- expect: E001 f:1 Unexpected expected a function name, got ";"
-- expect: E001 f:1 Unexpected expected an expression, got ";"
-- expect: E001 f:1 Unexpected expected "then", got ";"
-- expect: E001 f:1 Unexpected expected "=", got the keyword "then"
-- expect: E001 f:2 Unexpected expected an expression, got the keyword "else"
-- expect: E001 f:1 Unexpected expected a constructor, a constant or a number, got "b"
-- expect: E001 f:1 Unexpected expected "=>", got "1"
-- expect: E001 f:1 Unexpected expected a name, got "=>"
-- expect: E001 f:1 Unexpected expected an expression, got "=>"
-- expect: E001 f:1 Unexpected expected a name, got "=>"
-- expect: E001 f:1 Unexpected expected "recv", "send", "await", "until" or "default", got "other"
-- expect: E001 f:1 Unexpected expected "in", got "xs"
-- expect: E001 f:1 Unexpected expected "{", got ";"
-- expect: E001 f:1 Unexpected expected the end of the line or ";", got "{"
-- expect: E001 f:1 Unexpected expected "{", got ";"
-- expect: E001 f:1 Unexpected expected "{", got ";"
-- expect: E001 f:5 Unexpected expected an expression, got ")"
-- expect: E001 f:3 Unexpected expected the end of the line or ";", got ")"
-- expect: E001 f:1 Unexpected expected the end of the line or ";", got "1"
-- expect: E001 f:1 Unexpected expected an expression, got ";"
-- expect: E001 f:1 Unexpected expected an expression, got ";"
-- expect: E001 f:1 Unexpected expected an expression, got the keyword "else"
-- expect: E001 f:1 Unexpected expected a namespace name, got ";"
-- expect: E001 f:1 Unexpected expected a namespace name, got "Shape"
-- expect: E001 blank:2 Unexpected expected an expression, got "_"
-- Statements: let, return, blocks, match, select, loops.
fn f = { let x = 1 let y = 2; }
fn f = { let = 1; }
fn f = { let x 1; }
fn f = { return from; }
fn f = { if a then b else; }
fn f = { if a b; }
fn f = { if let x then 1; }
fn f = { if let x = 1 then 1; else 2; }
fn f = { match a { b => 1; }; }
fn f = { match a { B 1 => 1; }; }
fn f = { select { recv a => 1; }; }
fn f = { select { send a => 1; }; }
fn f = { select { send a 1 => 1; }; }
fn f = { select { other => 1; }; }
fn f = { for x xs { }; }
fn f = { for x in xs; }
fn f = { for x in Item { 1 } { }; }
fn f = { while a; }
fn f = { loop; }
fn f = { a; b; c d e; f; )
fn f = { a; b; { c; d e ) }; f; }
fn f = { break 1; }
fn f = { assert; }
fn f = { x = ; }
fn f = { else; }
fn f = { use; }
fn f = { use lib.Shape }
fn blank = { let _ = 1; _ }
