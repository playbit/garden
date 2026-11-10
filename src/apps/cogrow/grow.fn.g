fn grow n int, freq int -> int = {
  var xs = vec byte;
  let t0 = ticks ();
  fill xs n;
  let t1 = ticks ();
  report "pushes on fresh RAM" n (t1 - t0) freq;
  trim xs;
  let t2 = ticks ();
  fill xs n;
  let t3 = ticks ();
  report "pushes after a trim, the page-ins alone" n (t3 - t2) freq;
  xs = vec byte;
  let t4 = ticks ();
  fill xs n;
  let t5 = ticks ();
  report "pushes with the pages mapped" n (t5 - t4) freq;
  xs.len;
};
