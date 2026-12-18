-- expect: E008 copy_it:1 Type clone takes a wchan, an rchan or a Memory capability, got cap prog0
-- expect: E008 fabricate:1 Type expected cap prog0, got prog0
-- expect: E009 empty:1 Arity this program takes no arguments
-- expect: E009 missing:1 Arity a program spawn takes one argument
-- expect: E008 direction:1 Type expected wchan int, got rchan int
-- expect: E011 mismatch:1 Generic T is cap prog bool and cap prog int
-- expect: E009 bare:0 Missing cap prog0 has no zero value
-- expect: E009 nested:0 Missing Stored has no zero value
-- expect: E008 direct:1 Type expected cap prog T, got cap prog0
-- expect: E011 direct:1 Generic the result of f is not determined by the arguments
-- expect: E008 indirect:1 Type expected rchan cap prog T, got rchan cap prog0
-- expect: E011 indirect:1 Generic the result of ch is not determined by the arguments
-- expect: E008 code:1 Type expected prog T, got prog0
-- expect: E011 code:1 Generic the result of identity is not determined by the arguments
fn copy_it p cap prog0 = { let _ = clone p }
fn take p cap prog0 = drop p
fn fabricate p prog0 = take p
fn empty p cap prog0 = { let _ = spawn prog p 1 }
fn missing p cap prog int = { let _ = spawn prog p () }
fn direction p cap prog wchan int, r rchan int = { let _ = spawn prog p r }
fn mismatch p cap prog int, out wchan cap prog bool = try send out p
type Stored = rec program cap prog int
global bare cap prog0
global nested Stored
global optional opt cap prog0
fn f p cap prog T -> opt T = None
fn ch p rchan cap prog T -> opt T = None
fn identity p prog T -> opt T = None
fn direct p cap prog0 = { let _ = f p }
fn indirect p rchan cap prog0 = { let _ = ch p }
fn code p prog0 = { let _ = identity p }
