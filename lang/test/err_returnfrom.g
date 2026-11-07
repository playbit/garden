-- expect: E016 outer:1 ReturnFrom not inside a block
-- expect: E016 inner:1 ReturnFrom other is not the enclosing function
-- return from names the enclosing definition, from inside a block (lang.md 2).
fn each xs view int, f (fn int) = { for x in xs { f x; }; };
fn outer -> int = { return 1 from outer; };
fn inner xs view int -> int = { each xs { return 1 from other; }; 0; };
fn other -> int = 0;
