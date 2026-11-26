persist score int in shared

fn value -> int = score
fn printint n int = { assert n == value () }
fn printbool b bool = { if b then commit score }
fn printflush = {}
