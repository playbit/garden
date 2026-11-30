-- tree_prog_build without its prog: worker is no program, and its call of
-- a raw fn is fine until one reaches it.

raw fn helper = asm "dsb ishst"
fn worker = { helper () }
fn starter = { }
