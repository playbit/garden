-- tree_prog_build without its prog: worker is no program, and its call of
-- a declaration is fine until one reaches it.

fn helper;
fn worker = { helper (); };
fn starter = { };
