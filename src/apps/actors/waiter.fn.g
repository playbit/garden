fn waiter hold rchan int, done wchan int = { for v in hold { try send done v; }; };
