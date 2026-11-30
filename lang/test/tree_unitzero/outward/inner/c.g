fn foo n int -> int = n + 1

fn inner n int -> int = n + 2

-- The same for outward.inner, which begins the full names of xs.q and not
-- their short form.
fn above n int -> int = {
  let x = outward.inner.foo n + outward.inner.foo 1
  if n > 1 then {
    let y = x + 0@outward.inner.xs.q.ms + 0@outward.inner.xs.q.ms + 0@outward.inner.xs.q.ms
    y + 0@outward.inner.xs.q.ms + 0@outward.inner.xs.q.ms
  } else x
}
