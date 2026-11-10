-- The same where a type is written as an expression.
fn chan n Memory -> int = { let tx, rx = channel cap Memory; drop tx; drop rx; n.a; };
