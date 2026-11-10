fn open id int -> rchan arr byte = {
  let tx, rx = channel arr byte 1;
  try send q.tx Req { id, tx };
  rx;
};
