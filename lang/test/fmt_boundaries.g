-- fmt: same
fn fields = T { a = (await x), b = y }
fn results = (await a), b
fn binary = 1 + (await a), b
fn nested = await (await a), b
fn send_block = select { send X ({ 1 }) ok => 2 }
fn send_bare = select { send ns.X ({ x = 1, }) ok => 2 }
fn unit = (1ms).value
fn decimal = (1.5@lib.ms).value
fn argument = g { x = (if c then a else b), }
