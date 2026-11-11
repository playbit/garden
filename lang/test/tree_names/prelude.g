fn base -> int = 1;

-- Never reached from app.main: app.helper is nearer.
fn helper -> int = nothere 1;
