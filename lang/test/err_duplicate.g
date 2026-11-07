-- expect: E006 f:0 Duplicate f is defined twice
-- expect: E006 Shape:0 Duplicate Dot is defined twice
-- expect: E006 Item:0 Duplicate field a is defined twice
-- expect: E006 g:2 Duplicate x is already bound
-- expect: E006 h:0 Duplicate parameter a is defined twice
-- A name is defined once: a definition, a variant, a field, a parameter,
-- and a local while another of the name is visible.
fn f = 1;
fn f = 2;
type Shape = enum Dot | Dot;
type Item = rec a int, a int;
fn g = { let x = 1; let x = 2; };
fn h a int, a int = 1;
