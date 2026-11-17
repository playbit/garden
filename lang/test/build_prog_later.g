-- expect: ok
-- build: E036 main:1 Prog prog worker: a program's hash in another's binary waits for spawn of a prog (lang_plan.md A8g) and start (source_plan.md G4)
-- build: E036 main:2 Prog prog main: a program's hash in another's binary waits for spawn of a prog (lang_plan.md A8g) and start (source_plan.md G4)
-- What check accepts and build refuses until a later step (lang.md 5):
-- prog f in a program. f is in the program to be checked and hashed, and
-- all of a checked program is emitted, so f's code would be in this binary.
-- A prog of the program's own root is a cycle, which the hash takes as
-- one (hash_prog_b).
fn worker = exit 0;
fn main = { let p = prog worker; let q = prog main; exit 0; };
