-- expect: E002 bad:1 Lexical bad character "@"
-- expect: E002 num:1 Lexical bad number "12ab"
-- expect: E002 hex:1 Lexical bad number "0x"
-- expect: E002 word:1 Lexical bad word "camelCase"
-- expect: E002 under:1 Lexical bad character "_"
-- expect: E002 tilde:1 Lexical bad character "~"
-- expect: E002 str:1 Lexical unterminated string
-- Lexical errors (lang.md 2, "Lexical"): one per definition.
fn bad = a @ b;
fn num = 12ab;
fn hex = 0x;
fn word = camelCase;
fn under = snake_case;
fn tilde = ~a;
fn str = "unterminated;
fn after = 1;
