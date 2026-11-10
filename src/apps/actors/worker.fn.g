fn worker work rchan int, done wchan int = { for v in work { try send done (v * 10); }; };
