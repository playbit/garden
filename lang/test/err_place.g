-- expect: E019 f:1 Place not a place
-- expect: E019 g:1 Place ref needs a place
-- Assignment and ref need a place (lang.md 2).
fn f = { 1 = 2; };
fn g = { let r = ref (1 + 2); };
