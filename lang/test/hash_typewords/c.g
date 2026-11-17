fn f x arr N Item -> int = {
  let arr = encode x;
  if let back = decode arr N Item arr then return back.len;
  0;
};
