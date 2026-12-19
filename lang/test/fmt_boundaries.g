-- fmt: same
fn fields = T { a = (await x), b = y }
fn results = (await a), b
fn binary = 1 + (await a), b
fn nested = await (await a), b
fn send_block = select { send X ({ 1 }) ok => 2 }
fn send_bare = select { send ns.X ({ x = 1, }) ok => 2 }
fn unit = 1ms .value
fn decimal = 1.5@lib.ms .value
fn argument = g { x = (if c then a else b), }
fn bare = ({ x = 1, })
fn initial = ({ x = 1, y = 2 }).x + 1, b
fn deep = !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!1ms .value
fn spawn_in = !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!spawn cell await a in ns, b
fn nested_in = spawn cell await (spawn cell a) in ns, b
fn coro_in = spawn cell spawn coro (try a) in ns
fn prog_in = !!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!spawn prog await a in ns, b
