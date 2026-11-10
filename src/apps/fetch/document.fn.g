fn document id int -> arr byte = {
  var d = vec byte;
  for i in 0..id * 100 { push d (if id == 1 then 97 else 98); };
  copy d[0..d.len];
};
