fn hold src rchan int -> int = { var xs = vec int; push xs 1; let v = try recv src; v + xs.len; };
