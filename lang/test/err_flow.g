-- expect: E020 f:1 Flow break outside a loop
-- expect: E020 g:1 Flow continue outside a loop
-- expect: E020 h:1 Flow break outside a loop
-- break and continue need a loop, and do not leave a block.
fn each xs view int, f (fn int) = { for x in xs { f x; }; };
fn f = { break; };
fn g = { continue; };
fn h xs view int = { loop { each xs { break; }; }; };
