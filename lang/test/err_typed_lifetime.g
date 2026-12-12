-- expect: E021 escape:1 RootEscapes m -> the result
-- expect: E022 bad:3 Shrunk m under p
-- expect: E022 replace:3 Shrunk m under p
-- expect: E022 move:2 Shrunk m under v
-- expect: E013 unbound:1 Discarded opt cap Memory, which no binding holds: bind it first
-- expect: E021 unbound:1 RootEscapes a temporary -> _
fn escape m cap Memory -> slice u32 = map slice u32 m
fn bad m cap Memory = { let p = try map u16 m; let r = ref p[0]; drop m; print (copy r) }
fn replace = { var m = try memcreate 4096; let p = (map slice u32 m)[0..2]; m = try memcreate 4096; print p[0] }
fn move m cap Memory = { let v = try map u32 m; let n = m; print v[0] (memsize n) }
fn unbound = { let _ = map int (try memcreate 4096) }
