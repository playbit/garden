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

-- What the other 31 hold, which makes them the program's: a program is
-- what main reaches.
fn others -> int = r1.len + r2.len + r3.len + r4.len + r5.len + r6.len + r7.len + r8.len + r9.len + r10.len + r11.len + r12.len + r13.len + r14.len + r15.len + r16.len + r17.len + r18.len + r19.len + r20.len + r21.len + r22.len + r23.len + r24.len + r25.len + r26.len + r27.len + r28.len + r29.len + r30.len + r31.len;

fn main = {
  print "rootlimit: 32 roots, the others holding " (others ()) ", r0 grows by numbers\n";
  loop { push r0 r0.len; };
};
