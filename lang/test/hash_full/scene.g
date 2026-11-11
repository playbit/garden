type Scene = rec n int;

-- The parameter scene has the name of its namespace: @ tells them apart.
fn draw scene ref Scene = put scene;

fn put s ref Scene = { s.n = 1; };

-- A field of the local scene stays bare.
fn read scene Scene -> int = scene.n + nop () + id 1;
