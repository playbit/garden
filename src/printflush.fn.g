fn printflush = { if printlen > 0 then { write printbuf[0..printlen]; printlen = 0; }; };
