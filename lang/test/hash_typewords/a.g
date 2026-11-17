fn f x arr N Item -> int = {
  let buffer = encode x;
  if let back = decode buffer N Item buffer then return back.len;
  0;
};
