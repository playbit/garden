-- app.wait's text with an ms of another value: another code.

type Time = int

const us Time = 1000
const ms Time = 2000us

fn wait t Time -> int = (t + 2.5ms) / 1us
