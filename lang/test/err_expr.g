-- expect: E001 f:1 Unexpected expected an expression, got ";"
-- expect: E001 f:1 Unexpected expected ";", got ".."
-- expect: E001 f:1 Unexpected expected an expression, got ")"
-- expect: E001 f:1 Unexpected expected ";", got the keyword "if"
-- expect: E001 f:1 Unexpected expected ")", got ";"
-- expect: E001 f:1 Unexpected expected an expression, got ";"
-- expect: E001 f:1 Unexpected expected a field name, got ";"
-- expect: E001 f:1 Unexpected expected a field name, got "B"
-- expect: E001 f:1 Unexpected expected an expression, got "}"
-- expect: E001 f:1 Unexpected expected "," or "}", got "="
-- expect: E001 f:1 Unexpected expected an expression, got "=>"
-- expect: E001 f:1 Unexpected expected ";", got "x"
-- expect: E001 f:1 Unexpected expected ";", got "="
-- expect: E001 f:1 Unexpected expected a type, got ";"
-- expect: E001 f:1 Unexpected expected a string, got ";"
-- expect: E001 f:1 Unexpected expected ";", got "1"
-- expect: E001 f:1 Unexpected expected an expression, got ";"
-- expect: E001 f:1 Unexpected expected an expression, got ";"
-- expect: E001 f:1 Unexpected expected ";", got "="
-- Expressions: operators, application, construction, blocks.
fn f = a +;
fn f = a..b..c;
fn f = ();
fn f = g if a then b else c;
fn f = (a;
fn f = a[;
fn f = a.;
fn f = a[0].B;
fn f = Item { a = };
fn f = Item { 1 = 2 };
fn f = Item { 1, };
fn f = { => a; };
fn f = g () x;
fn f = x = 1;
fn f = at 1;
fn f = asm;
fn f = asm "x" 1;
fn f = await;
fn f = try;
fn f = a, b = c;
