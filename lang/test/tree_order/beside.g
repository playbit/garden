const KEY_UP int = 1; -- A comment beside the ";" goes on over the lines
                      -- directly under it when an empty line ends them.

const KEY_DOWN int = 0; -- Without the empty line the next line
-- is the next definition's.
const KEY_NONE int = 2; -- An empty line after this one frees nothing.

fn key -> int = KEY_UP + KEY_DOWN + KEY_NONE;
