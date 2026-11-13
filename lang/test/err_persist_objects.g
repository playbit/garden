-- expect: E033 r32:0 Persist vec int is not fixed-size, and a program keeps at most 32 such roots
-- A root whose type is not fixed-size is an object of its own, a run of
-- the space slots (lang.md 3, "Persistent roots"): a program keeps at most
-- 32 of them, the runs the runtime keeps (cell/cell.h, CELL_RUNS_MAX).
persist r0 vec int;
persist r1 vec int;
persist r2 vec int;
persist r3 vec int;
persist r4 vec int;
persist r5 vec int;
persist r6 vec int;
persist r7 vec int;
persist r8 vec int;
persist r9 vec int;
persist r10 vec int;
persist r11 vec int;
persist r12 vec int;
persist r13 vec int;
persist r14 vec int;
persist r15 vec int;
persist r16 vec int;
persist r17 vec int;
persist r18 vec int;
persist r19 vec int;
persist r20 vec int;
persist r21 vec int;
persist r22 vec int;
persist r23 vec int;
persist r24 vec int;
persist r25 vec int;
persist r26 vec int;
persist r27 vec int;
persist r28 vec int;
persist r29 vec int;
persist r30 vec int;
persist r31 vec int;
persist r32 vec int;
fn main = { commit r0; };
