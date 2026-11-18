-- expect: E026 deep:0 Stacks 65 stacks, the limit is 64
-- Over the stack limit (lang.md 3, "Fixed limits"): at most 64 data
-- stacks per program, counted over the call graph. main keeps 60 growable
-- locals live and calls deep, whose five sit above them.
fn deep = {
  var d0 = buffer int
  push d0 0
  var d1 = buffer int
  push d1 1
  var d2 = buffer int
  push d2 2
  var d3 = buffer int
  push d3 3
  var d4 = buffer int
  push d4 4
}
fn main = {
  var v0 = buffer int
  var v1 = buffer int
  var v2 = buffer int
  var v3 = buffer int
  var v4 = buffer int
  var v5 = buffer int
  var v6 = buffer int
  var v7 = buffer int
  var v8 = buffer int
  var v9 = buffer int
  var v10 = buffer int
  var v11 = buffer int
  var v12 = buffer int
  var v13 = buffer int
  var v14 = buffer int
  var v15 = buffer int
  var v16 = buffer int
  var v17 = buffer int
  var v18 = buffer int
  var v19 = buffer int
  var v20 = buffer int
  var v21 = buffer int
  var v22 = buffer int
  var v23 = buffer int
  var v24 = buffer int
  var v25 = buffer int
  var v26 = buffer int
  var v27 = buffer int
  var v28 = buffer int
  var v29 = buffer int
  var v30 = buffer int
  var v31 = buffer int
  var v32 = buffer int
  var v33 = buffer int
  var v34 = buffer int
  var v35 = buffer int
  var v36 = buffer int
  var v37 = buffer int
  var v38 = buffer int
  var v39 = buffer int
  var v40 = buffer int
  var v41 = buffer int
  var v42 = buffer int
  var v43 = buffer int
  var v44 = buffer int
  var v45 = buffer int
  var v46 = buffer int
  var v47 = buffer int
  var v48 = buffer int
  var v49 = buffer int
  var v50 = buffer int
  var v51 = buffer int
  var v52 = buffer int
  var v53 = buffer int
  var v54 = buffer int
  var v55 = buffer int
  var v56 = buffer int
  var v57 = buffer int
  var v58 = buffer int
  var v59 = buffer int
  deep ()
  push v0 0
  push v1 1
  push v2 2
  push v3 3
  push v4 4
  push v5 5
  push v6 6
  push v7 7
  push v8 8
  push v9 9
  push v10 10
  push v11 11
  push v12 12
  push v13 13
  push v14 14
  push v15 15
  push v16 16
  push v17 17
  push v18 18
  push v19 19
  push v20 20
  push v21 21
  push v22 22
  push v23 23
  push v24 24
  push v25 25
  push v26 26
  push v27 27
  push v28 28
  push v29 29
  push v30 30
  push v31 31
  push v32 32
  push v33 33
  push v34 34
  push v35 35
  push v36 36
  push v37 37
  push v38 38
  push v39 39
  push v40 40
  push v41 41
  push v42 42
  push v43 43
  push v44 44
  push v45 45
  push v46 46
  push v47 47
  push v48 48
  push v49 49
  push v50 50
  push v51 51
  push v52 52
  push v53 53
  push v54 54
  push v55 55
  push v56 56
  push v57 57
  push v58 58
  push v59 59
  exit 0
}
