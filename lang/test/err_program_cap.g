-- expect: E008 copy_it:1 Type clone takes a wchan, an rchan or a Memory capability, got cap prog0
-- expect: E008 fabricate:1 Type expected cap prog0, got prog0
-- expect: E009 empty:1 Arity this program takes no arguments
-- expect: E009 missing:1 Arity a program spawn takes one argument
-- expect: E008 direction:1 Type expected wchan int, got rchan int
-- expect: E011 mismatch:1 Generic T is cap prog bool and cap prog int
fn copy_it p cap prog0 = { let _ = clone p }
fn take p cap prog0 = drop p
fn fabricate p prog0 = take p
fn empty p cap prog0 = { let _ = spawn prog p 1 }
fn missing p cap prog int = { let _ = spawn prog p () }
fn direction p cap prog wchan int, r rchan int = { let _ = spawn prog p r }
fn mismatch p cap prog int, out wchan cap prog bool = try send out p
