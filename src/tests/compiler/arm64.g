-- A single corpus shared with the independent assembler check.
fn run target sys.compiler.input.Target = {
  use sys.compiler.arm64 sys.compiler sys.compiler.ssa sys.compiler.arm64.scalar sys.compiler.input
  use sys.compiler.arm64.fp sys.compiler.arm64.atomic
  var backing = arr arm64.LIMIT byte
  var p = arm64.Buffer { bytes = backing[0..backing.len] }
  assert arm64.begin p target
  arm64.word p (arm64.move 30 0)
  arm64.constant p 0 0
  arm64.constant p 30 65535
  arm64.constant p 30 (-1)
  arm64.constant p 3 0x7fffffffffffffff
  arm64.constant p 4 (-0x7fffffffffffffff - 1)
  arm64.constant p 5 (-65537)
  arm64.constant p 6 0x123400005678
  arm64.constant p 7 0x5000000000000
  arm64.constant p 8 (-0x1234000050001)
  arm64.word p (arm64.triple 0xab000000 0 30 0)
  arm64.word p (arm64.triple 0x38606800 30 0 30)
  arm64.word p (arm64.triple 0x38206800 0 30 0)
  arm64.word p (arm64.cmp 30 0)
  for op in ssa.EQ..ssa.INBOUNDS + 1 { arm64.word p (arm64.cset 30 (arm64.condition op)) }
  arm64.word p (arm64.cset 0 (arm64.condition ssa.OVERFLOW))
  arm64.word p (arm64.branch (-134217728))
  arm64.word p (arm64.branch 134217724)
  arm64.word p (arm64.conditional arm64.HELD (-1048576))
  arm64.word p (arm64.conditional (arm64.HELD + 60) 1048572)
  arm64.word p (arm64.conditional (arm64.HELD + 1) 1048572)
  arm64.word p (arm64.conditional (arm64.HELD + 61) (-1048576))
  arm64.word p 0x53001c21
  arm64.word p 0xd4200000
  arm64.word p 0xd65f03c0
  arm64.word p (arm64.immediate 0x91000000 30 0 0)
  arm64.word p (arm64.immediate 0xb1000000 0 30 4095)
  arm64.word p (arm64.triple 0x8b000000 30 0 30)
  arm64.word p (arm64.immediate 0x39400000 0 30 4095)
  arm64.word p (arm64.immediate 0x39000000 30 0 0)
  arm64.word p (arm64.immediate 0xf100001f 0 30 4095)
  arm64.word p (arm64.conditional 0 (-1048576))
  arm64.word p (arm64.conditional 13 1048572)
  assert arm64.immediate 0x91000000 3 4 (-1) == 0 && arm64.immediate 0x91000000 3 4 4096 == 0
  assert arm64.conditional 14 0 == 0 && arm64.conditional 0 2 == 0
  arm64.word p (arm64.adrp 0 (-1048576))
  arm64.word p (arm64.adrp 30 1048575)
  assert arm64.adrp 0 (-1048577) == 0 && arm64.adrp 30 1048576 == 0
  arm64.word p (arm64.stack 32760 30 true)
  arm64.word p (arm64.stack 0 0 false)
  assert arm64.stack 4 0 true == 0 && arm64.stack 32768 0 true == 0
  arm64.extend p ssa.I32 30 0
  arm64.extend p ssa.BYTE 0 30
  scalar.math p { op = ssa.REM, ty = ssa.INT } 8 9 10 (-1) true
  scalar.math p { op = ssa.DIV, ty = input.U64 } 8 9 10 (-1) false
  scalar.math p { op = ssa.DIV, ty = ssa.INT } 8 9 0 32 false
  scalar.math p { op = ssa.REM, ty = ssa.INT } 8 9 0 32 false
  scalar.math p { op = ssa.MUL, ty = ssa.INT } 9 9 10 (-1) true
  scalar.math p { op = ssa.MUL, ty = input.U64 } 10 9 10 (-1) true
  scalar.math p { op = ssa.MUL, ty = input.U32 } 10 9 10 (-1) true
  scalar.math p { op = ssa.MUL, ty = ssa.INT } 10 9 10 (-1) false
  scalar.math p { op = ssa.SUB, ty = input.I16 } 8 9 10 (-1) true
  scalar.math p { op = ssa.SUB, ty = ssa.INT } 8 9 0 4095 true
  scalar.math p { op = ssa.ADD, ty = ssa.BYTE } 8 9 0 1 true
  scalar.math p { op = ssa.ADD, ty = input.U64 } 8 9 0 7 false
  scalar.convert p input.U32 ssa.INT 8 8 true
  scalar.convert p input.U64 ssa.INT 8 9 true
  scalar.convert p ssa.INT input.U64 8 9 true
  scalar.convert p input.I16 ssa.INT 8 9 true
  scalar.convert p input.I8 input.U64 8 9 true
  scalar.convert p ssa.INT ssa.INT 8 9 true
  scalar.convert p input.U64 input.U64 8 9 true
  scalar.convert p ssa.BYTE ssa.INT 8 9 false
  scalar.bitwise p { op = ssa.SHL, ty = ssa.BYTE } 10 9 10 0 false
  scalar.bitwise p { op = ssa.SHL, ty = input.U64 } 10 9 0 13 true
  scalar.bitwise p { op = ssa.SHL, ty = input.U64 } 10 9 0 0 true
  scalar.bitwise p { op = ssa.SHR, ty = input.U64 } 10 9 0 63 true
  scalar.bitwise p { op = ssa.BITAND, ty = input.U64 } 10 9 0 255 true
  scalar.bitwise p { op = ssa.BITOR, ty = input.U64 } 10 9 0 0x3fffc00 true
  scalar.bitwise p { op = ssa.BITXOR, ty = input.U64 } 10 9 0 (-4096) true
  scalar.bitwise p { op = ssa.BITAND, ty = input.U64 } 10 9 0 (-8193) true
  scalar.bitwise p { op = ssa.NOT, ty = ssa.BOOL } 10 9 0 0 false
  assert arm64.ones 0 == 0 && arm64.ones (-1) == 0 && arm64.ones 5 == 0 && arm64.ones (-6) == 0
  assert arm64.power 1 == 0 && arm64.power 4096 == 12 && arm64.power 24 == -1
  arm64.word p (arm64.csel 8 16 9)
  access p
  fp.math p { op = ssa.ADD, ty = input.F32 } 8 9 10
  fp.math p { op = ssa.SUB, ty = input.F64 } 8 9 10
  fp.math p { op = ssa.MUL, ty = input.F32 } 8 9 10
  fp.math p { op = ssa.DIV, ty = input.F64 } 8 9 10
  fp.math p { op = ssa.FNEG, ty = input.F32 } 8 9 0
  fp.compare p input.F32 9 10
  fp.compare p input.F64 9 10
  fp.convert p input.F32 input.INT 8 9
  fp.convert p input.F64 input.U64 8 9
  fp.convert p input.F32 input.F64 8 9
  fp.convert p input.INT input.F32 8 9
  fp.convert p input.U64 input.F64 8 9
  atomic.fits p 4 8 9 10
  atomic.access p ssa.ALOAD input.I8 8 9 0 0
  atomic.access p ssa.ASTORE input.U16 0 9 10 0
  atomic.access p ssa.AADD input.I32 8 9 10 0
  atomic.access p ssa.ASWAP input.U64 8 9 10 0
  atomic.access p ssa.ACAS input.I16 8 9 10 11
  var c = arm64.Copies { }
  arm64.assign c 3 4
  arm64.assign c 4 5
  arm64.assign c 5 3
  arm64.assign c 6 4
  var l = arm64.Layout { }
  arm64.moves p l c
  assert p.error == 0 && c.count == 0
  print "arm64 vectors\n"
  for i in 0..(p.size - target.header) / 4 {
    print "arm64 word " (load u32 p.bytes (target.header + i * 4)) "\n"
  }
  assert arm64.branch 2 == 0 && arm64.branch 134217728 == 0 && arm64.branch (-134217732) == 0
  assert arm64.conditional arm64.HELD (-2) == 0 && arm64.conditional arm64.HELD 1048576 == 0 && arm64.conditional arm64.HELD (-1048580) == 0
  assert arm64.conditional (arm64.HELD + 62) 0 == 0 && arm64.move (-1) 0 == 0 && arm64.move 0 31 == 0
  assert arm64.cset 0 14 == 0 && arm64.triple 0xab000000 0 31 0 == 0
  for _ in 0..(arm64.LIMIT - p.size) / 4 { arm64.word p 0xd65f03c0 }
  assert p.size == arm64.LIMIT && p.error == 0
  arm64.word p 0xd65f03c0
  assert p.error == arm64.TOO_BIG && p.size == 0
  assert arm64.begin p target
  arm64.word p (arm64.move 31 0)
  assert p.error == arm64.BAD_OPERAND && p.size == 0
  constraints ()
  badliteral ()
}

-- Loads, stores and slices, from storage 32 bytes into the frame.
fn access p ref sys.compiler.arm64.Buffer = {
  use sys.compiler.ssa sys.compiler sys.compiler.arm64 sys.compiler.input
  var f = ssa.Func { nb = 1, nv = 6 }
  for _ in 0..7 { push f.values ssa.Value { } }
  f.values[1] = ssa.Value { op = ssa.FRAME, ty = ssa.PTR, imm = 32 }
  f.values[2] = ssa.Value { op = ssa.ARG, ty = ssa.PTR }
  f.values[3] = ssa.Value { op = ssa.ARG, ty = ssa.INT }
  f.values[4] = ssa.Value { op = ssa.ARG, ty = input.U16 }
  f.values[5] = ssa.Value { op = ssa.CONST, ty = input.U32 }
  var l = arm64.Layout { }
  for i in 2..5 { l.plan.loc[i] = 7 + i }
  l.plan.folded[1] = true
  l.plan.folded[5] = true
  let mem = 6
  arm64.memory p f l { op = ssa.READ, ty = ssa.INT, a = 2, b = 3, c = mem, imm = 8 } 8
  arm64.memory p f l { op = ssa.READ, ty = ssa.BYTE, a = 2, b = 3, c = mem, imm = 1 } 8
  arm64.memory p f l { op = ssa.READ, ty = input.I32, a = 2, c = mem, imm = 16380 } 8
  arm64.memory p f l { op = ssa.READ, ty = ssa.INT, a = 1, c = mem, imm = 8 } 8
  arm64.memory p f l { op = ssa.READ, ty = ssa.INT, a = 2, c = mem, imm = 32768 } 8
  arm64.memory p f l { op = ssa.UPDATE, ty = ssa.MEM, a = 2, b = 4, c = 3, d = mem, imm = 2 } 0
  arm64.memory p f l { op = ssa.UPDATE, ty = ssa.MEM, a = 1, b = 5, d = mem, imm = 4 } 0
  arm64.brief p f l { op = ssa.MOVE, a = 2, b = 3, imm = 8 }
  arm64.brief p f l { op = ssa.MOVE, a = 2, b = 1, imm = 56 + 256 * 16 }
  arm64.brief p f l { op = ssa.MOVE, a = 1, b = 2, imm = 3 + 8388608 * 7 }
  arm64.brief p f l { op = ssa.MOVE, a = 2, b = 3, imm = 32 + 256 * 512 }
  arm64.brief p f l { op = ssa.MOVE, a = 2, b = 3, imm = 12 + 8388608 * 500 }
  arm64.brief p f l { op = ssa.WIPE, a = 2, imm = 24 }
  arm64.brief p f l { op = ssa.WIPE, a = 1, imm = 5 }
}

-- A single available register cannot represent both live values.
fn constraints = {
  use sys.compiler.reg sys.compiler.ssa
  var f = ssa.Func { entry = 1, nb = 1, nv = 3 }
  f.blocks[1] = ssa.Block { first = 1, end = 4, term = ssa.RETURN, ctrl = 3 }
  push f.values ssa.Value { }
  push f.values ssa.Value { op = ssa.CONST, ty = ssa.INT, block = 1 }
  push f.values ssa.Value { op = ssa.CONST, ty = ssa.INT, block = 1, imm = 1 }
  push f.values ssa.Value { op = ssa.ADD, ty = ssa.INT, block = 1, a = 1, b = 2 }
  var plan = reg.Plan { available = 1 }
  assert !reg.allocate f plan
  plan = reg.Plan { available = 3 }
  plan.forced[1] = 2
  plan.forced[3] = 2
  plan.tied[3] = 1
  assert reg.allocate f plan
  assert plan.loc[1] == 1 && plan.loc[2] == 0 && plan.loc[3] == 1
  var live = arr reg.WORDS u64
  reg.add live 63
  reg.add live 64
  reg.add live ssa.VALUES
  assert reg.member live 1 64 == 63
  assert reg.member live 64 65 == 64
  assert reg.member live 65 70 == 70
  assert reg.member live 65 reg.SLOTS == ssa.VALUES
  var inputs = arr 2 reg.Set
  var graph = arr 4 reg.Set
  var flow = reg.Flow { inputs = inputs, graph = graph, folded = plan.folded[0..reg.SLOTS] }
  assert reg.analyze f flow
  plan.loc[2] = 1
  assert !reg.audit f plan flow
}

-- A literal reference past the pool must never publish an object.
fn badliteral = {
  use sys.compiler.ssa sys.compiler.arm64.object
  var obj = object.create true
  let sym = object.symbol obj "bad_offset"
  var f = ssa.Func { nb = 1, nv = 1 }
  f.blocks[1] = ssa.Block { first = 1, end = 2, term = ssa.RETURN, ctrl = 1 }
  push f.values ssa.Value { }
  push f.values ssa.Value { op = ssa.DATA, ty = ssa.PTR, imm = 1048576, block = 1 }
  assert object.add obj f sym
  assert !object.finish obj "x" && obj.failed && obj.size == 0
}
