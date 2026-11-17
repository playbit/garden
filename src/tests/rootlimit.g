-- tests.rootlimit: a persistent root grown past its limit (docs/lang.md 3,
-- "Persistent roots"; docs/lang_plan.md A8b): the program keeps 32 roots
-- that are objects, the most it may, and each has an equal share of the
-- space slots the default store leaves, 56 of 1,792, the last a guard: 55
-- blocks of 2 MiB. Pushing numbers onto r0 until the push that touches
-- the guard ends the cell with a line that names the root and the
-- limit, then the fault record. The first start makes the 32 objects. Run
-- with incognito=1: its 110 MiB are written to no store.
-- run: rootlimit: 32 roots, the others holding 0, r0 grows by numbers
-- run: persist r0: grew past its run of 55 blocks of 2 MiB
-- run: (a fault record)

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

-- What the other 31 hold, which makes them the program's: a program is
-- what main reaches.
fn others -> int = r1.len + r2.len + r3.len + r4.len + r5.len + r6.len + r7.len + r8.len + r9.len + r10.len + r11.len + r12.len + r13.len + r14.len + r15.len + r16.len + r17.len + r18.len + r19.len + r20.len + r21.len + r22.len + r23.len + r24.len + r25.len + r26.len + r27.len + r28.len + r29.len + r30.len + r31.len;

fn main = {
  print "rootlimit: 32 roots, the others holding " (others ()) ", r0 grows by numbers\n";
  loop { push r0 r0.len; };
};
