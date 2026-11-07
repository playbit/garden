-- expect: E014 f:4 Immutable r is a let reference
-- A let reference is never retargeted (lang.md 2); it writes through.
fn f = { var x = 1; var y = 2; let r = ref x; r = ref y; r = 3; };
