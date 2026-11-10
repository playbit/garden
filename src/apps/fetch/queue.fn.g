fn queue -> Queue = { let t, r = channel Req; Queue { t, r }; };
