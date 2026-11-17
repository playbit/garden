-- expect: E033 r32:0 Persist buffer int is not fixed-size, and a program keeps at most 32 such roots
-- A root whose type is not fixed-size is an object of its own, a run of
-- the space slots (lang.md 3, "Persistent roots"): a program keeps at most
-- 32 of them, the runs the runtime keeps (cell/cell.h, CELL_RUNS_MAX).
persist r0 buffer int;
persist r1 buffer int;
persist r2 buffer int;
persist r3 buffer int;
persist r4 buffer int;
persist r5 buffer int;
persist r6 buffer int;
persist r7 buffer int;
persist r8 buffer int;
persist r9 buffer int;
persist r10 buffer int;
persist r11 buffer int;
persist r12 buffer int;
persist r13 buffer int;
persist r14 buffer int;
persist r15 buffer int;
persist r16 buffer int;
persist r17 buffer int;
persist r18 buffer int;
persist r19 buffer int;
persist r20 buffer int;
persist r21 buffer int;
persist r22 buffer int;
persist r23 buffer int;
persist r24 buffer int;
persist r25 buffer int;
persist r26 buffer int;
persist r27 buffer int;
persist r28 buffer int;
persist r29 buffer int;
persist r30 buffer int;
persist r31 buffer int;
persist r32 buffer int;
fn main = { commit r0; };
