fn pong a rchan int, b wchan int = { for v in a { try send b (v + 1); }; };
