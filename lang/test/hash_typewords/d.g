fn f x arr N Item -> int = {
  let bytes = encode x;
  if let back = decode arr N Item bytes then return back.len;
  0;
};
