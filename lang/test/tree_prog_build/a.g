-- A function a prog names is a program, whatever its name: the tree's
-- check holds it to what a build of it refuses, here the call of a raw
-- fn, which a definition no program reaches may make.
-- tree_prog_clean is this tree without the prog, and checks.

raw fn helper = asm "dsb ishst"
fn worker = { helper () }
fn starter = { let p = prog worker }
