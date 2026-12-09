-- expect: E001 a:1 Unexpected expected an expression, got "}"
-- expect: E001 b:1 Unexpected expected an expression, got "}"
-- expect: E001 c:1 Unexpected expected an expression, got "}"
-- expect: E001 d:1 Unexpected expected an expression, got "}"
-- expect: E001 e:1 Unexpected expected an expression, got "}"
-- expect: E001 f:1 Unexpected expected an expression, got "}"
-- expect: E001 g:1 Unexpected expected an expression, got "}"
-- expect: E001 h:1 Unexpected expected an expression, got "}"
-- expect: E001 i:1 Unexpected expected an expression, got "}"
-- expect: E001 y:1 Unexpected expected an expression, got "}"
-- A definition starts at nesting depth 0, however deep the failed ones before
-- it were when they failed: a shallow one says its own error, and one as deep
-- as the limit allows parses.
fn a = { { { { { { { { 1 + } } } } } } } }
fn b = { { { { { { { { 1 + } } } } } } } }
fn c = { { { { { { { { 1 + } } } } } } } }
fn d = { { { { { { { { 1 + } } } } } } } }
fn e = { { { { { { { { 1 + } } } } } } } }
fn f = { { { { { { { { 1 + } } } } } } } }
fn g = { { { { { { { { 1 + } } } } } } } }
fn h = { { { { { { { { 1 + } } } } } } } }
fn i = { { { { { { { { 1 + } } } } } } } }
fn y = { 1 + }
fn deep = { { { { { { { { { { { { { { { { { { { { { { { { { { { { { { { 1 } } } } } } } } } } } } } } } } } } } } } } } } } } } } } } }
