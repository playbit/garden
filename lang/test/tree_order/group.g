fn b -> int = 2;
type Kind = rec kind u32;
const LINE_ID u32 = 2;
const NODE_INPUT u32 = 2;
-- A comment parts its definition from both neighbours.
const NODE_RECT u32 = 2;
const NODE_TEXT u32 = 4;
const NODE_ZED u32 = 5;
type Wide = rec first u32, second u32, third u32, fourth u32;
fn a -> int = 1;
fn c -> int = { let one = 1; let two = 2; let three = 3; let four = 4; let five = 5; return one + two + three + four + five; };
fn d -> int = 4;
