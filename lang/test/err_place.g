-- expect: E019 f:1 Place not a place
-- expect: E019 g:1 Place ref needs a place
-- expect: E019 immutable:3 Place not a place
-- expect: E019 rooted:4 Place not a place
-- Assignment and ref need a place (lang.md 2).
fn f = { 1 = 2; }
fn g = { let r = ref (1 + 2); }
-- A ref expression cannot bypass the binding or its original root.
fn immutable = { var x = 1; let r = ref x; ref r = ref x }
fn rooted = { var x = 1; var y = 2; var r = ref x; (ref r) = ref y; assert copy r == 2 }
