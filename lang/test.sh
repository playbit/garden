#!/bin/sh
# lang/test.sh: the compiler's tests (docs/lang_plan.md 1, "Tests are
# programs"). Run by the Makefile after _build/lang is built, with CELL_CC set
# to the cell compiler and its flags; a failing test fails the build.
# The separate test-lang-docs target invokes --docs to check the examples.
#
#   lang/test/<name>.g   a program and, in comments at its top, what the
#                        compiler must do with it, one of:
#     -- expect: ok      `lang check` is silent, the rendering is a fixed
#                        point and `lang build` emits C that compiles with
#                        the cell flags and -Werror; the Makefile then
#                        links it with the runtime (below)
#     -- expect: same    the same, and the file is its own rendering
#     -- expect: <line>  `lang check` prints exactly these lines, in order
#     -- fmt: ok         the rendering is a fixed point; check is not run
#     -- fmt: same       the file is its own rendering; check is not run
#                        and, beside "-- expect:", optionally
#     -- only: <name>    check runs as `lang check file.g <name>`: that
#                        definition and what it depends on; build is not run
#     -- stacks: <line>  the stack report `lang check` prints on stdout when
#                        the program is clean (lang.md 5) is exactly these
#                        lines, in order; without the marker it is ignored
#     -- suspends: <name>  the suspension report after it (lang.md 4, 5), one
#                        "suspends fn f" or "suspends block f:n" line per
#                        instance or block that suspends and one "coro fn f"
#                        line per root spawn coro starts that never does, names
#                        exactly these without the first word, in order;
#                        without the marker it is ignored
#     -- build: <line>   with "-- expect: ok": `lang build` prints exactly
#                        these lines, the refusals of lang.md 5 (E026 and
#                        up), instead of emitting C. They are the checks':
#                        a refusal of the emitter's alone ends in a line
#                        that says so (lang/run.c emit_program)
#     -- run: <line>     what the program prints on the Garden image; not
#                        checked here, since running is a boot
#   lang/test/<name>/    a source tree (docs/lang.md 2, "Namespaces and
#                        files") and, in its file "expect", which is no
#                        definition's and which the compiler skips, what the
#                        compiler must do with it: one block per command,
#     $ <command> [name] `lang <command> lang/test/<name> [name]` for fmt,
#                        full, check, build, hash, list, show and find,
#                        the name a definition's or, for fmt and
#                        full, a file's path or a directory's to its "/"
#                        and, for list, a namespace's,
#                        and for show a width in columns after it; or
#                        "cc <program>": its C compiles with the cell flags
#                        and -Werror; the Makefile then links it with the
#                        runtime (below)
#     = <status>         the exit status, then
#     <line>             exactly what the command prints, stderr before
#                        stdout; for build, stderr alone
#   the full form        src/ and every tree here, each file written in
#                        its full form into a copy: the copy's full form is
#                        itself and its short form the tree's
#   the two hashes       the relations of docs/source.md 3 between the
#                        hash trees lang/test/hash_*/ (acceptance 2), as
#                        assertions: which hashes are one and which differ
#   docs/lang.md (--docs only)
#                        every fenced code example (a block with no info
#                        string whose first line begins a definition or a
#                        comment) checks clean and renders as a fixed point;
#                        one that defines main also builds, to C that
#                        compiles, unless build refuses it with nothing but
#                        the refusals of a later step
#   src/sys/home/llm.g (--docs only)
#                        the code of WINDOW_API checks clean beside src/std
#
# Why two markers: "-- expect:" is what `lang check` does with a program,
# the parser's errors included, since check parses first. The renderer's
# own tests are shapes of syntax whose names resolve to nothing, and
# "-- fmt:" keeps them out of check.
#
# The compiler suite writes to _build/lang-test/. Every object is listed in
# _build/lang-test/objects, and the Makefile's _build/lang-link.ok links each
# with the runtime: C that needs what the runtime lacks, such as a function
# the C compiler calls on its own, fails there. The link is the Makefile's,
# so that a change of the runtime relinks them without running these again.
# The documentation checks write to _build/lang-docs-test/ and test-lang-docs
# links the objects listed there.
#
# Each part prints a line as it starts. The programs, the trees and the
# trees that read back run in parallel, by default one shell per CPU
# (spread, below). The compiler runs some 1,200 times here
# (docs/measurements/lang-test-full-form.md).
set -eu
cd "$(dirname "$0")/.."
lang=_build/lang
case "$#:${1-}" in
    0:) OUT=${GARDEN_BUILD:-_build}/lang-test ;;
    1:--docs) OUT=${GARDEN_BUILD:-_build}/lang-docs-test ;;
    *) echo "usage: lang/test.sh [--docs]" >&2; exit 2 ;;
esac
: "${CELL_CC:?lang/test.sh: CELL_CC is the cell compiler and its flags (run make)}"
# A spread starts its own shells outside make's jobserver. On a shared
# runner use the same limit as the host test step.
JOBS="${GARDEN_TEST_JOBS:-$(getconf _NPROCESSORS_ONLN)}"
case "$JOBS" in
    ''|0*|*[!0-9]*) echo "lang/test.sh: invalid job count: $JOBS" >&2; exit 2 ;;
esac
mkdir -p "$OUT"
: > "$OUT/objects"
failed=0
passed=0

# Every run of the compiler but lang cursor's, which has memory of its own,
# starts in memory filled with this byte, as after another program in a source
# cell (lang/main.c). A pass that counts on zeroed memory then fails some test
# here.
export LANG_TEST_FILL=1

fail() { # <test> <message>
  echo "lang/test.sh: $1: $2" >&2
  failed=$((failed + 1))
}

# say <what>: a line as a part starts. On a descriptor of its own, this
# script's stdout, so that a started shell's line is printed when it is said
# and not with what the shell kept.
exec 3>&1
say() { echo "lang/test.sh: $*" >&3; }

# ends: the shells this one started and has not waited for are sent a TERM,
# and each ends its own the same way. It is this shell's EXIT trap until its
# last line takes the trap off: an end before that, at a command that fails
# (set -e) or a name that is not set (set -u), ends the shells and has status
# 1 whatever the shell's was, which bash 3.2 makes 0 after a trap for the
# name. A signal ends them too, and this shell then dies of it, so that what
# ran it sees an interrupt as one. The keyboard's interrupt alone would not
# end them: a shell started with & ignores it, and so does every command
# that shell runs (POSIX, "Signals and Error Handling"), so they would go on
# with no script to collect them, some ten seconds on every CPU. PIPE is
# here for the reader of this script's lines that closes early, as head
# does. The jobs are listed by a process of this shell's, so the shell is
# deaf to the signals first: a second interrupt would end the listing. The
# one command a shell is in the middle of ends by itself.
ends() {
  trap '' HUP INT PIPE QUIT TERM
  # shellcheck disable=SC2046
  kill $(jobs -p) 2> /dev/null || true
}
trap 'ends; exit 1' EXIT
for sig in HUP INT PIPE QUIT TERM; do
  # shellcheck disable=SC2064
  trap "ends; trap - EXIT $sig; kill -s $sig $$" "$sig"
done

# start <id> <function> [<argument>...]: the function in a shell of its own
# beside this one, $! its process. The shell is a copy of this one: it has
# the functions and the names here, and this one sees nothing it sets, so it
# keeps what it prints and, when the function returns, its two counts in
# files for collect. The counts' file is open from the start, on a
# descriptor: the shell's own names are no longer these once it starts a
# shell itself. A command that fails ends it, as one does this shell
# (set -e), and so does a function that returns another status than 0; it
# leaves no counts then. Its traps are the defaults again and its jobs are
# none, so it sets ends for itself; $$ is still this shell's process, so at
# a signal it exits, and the signals are the ones it does not ignore.
start() {
  st_id="$1"
  shift
  (
    trap 'ends; exit 1' EXIT
    trap 'exit 1' HUP PIPE TERM
    passed=0
    failed=0
    "$@"
    echo "$passed $failed" >&4
    trap - EXIT
  ) > "$OUT/shell.$st_id.log" 2>&1 4> "$OUT/shell.$st_id.count" &
}

# collect <id>: what a started shell printed, and its counts added to this
# shell's, after a wait for it
collect() {
  cat "$OUT/shell.$1.log" >&2
  if read -r co_passed co_failed < "$OUT/shell.$1.count"; then
    passed=$((passed + co_passed))
    failed=$((failed + co_failed))
  else
    fail "shell $1" "ended before its tests were done, at a command that failed or at a signal"
  fi
}

# every <n> <i> <function> <argument>...: the function on argument i and
# each n-th after it, in the list's order
every() {
  ev_n="$1"
  ev_i="$2"
  ev_fn="$3"
  shift 3
  ev_at=0
  for ev_arg; do
    if [ $((ev_at % ev_n)) = "$ev_i" ]; then
      "$ev_fn" "$ev_arg"
    fi
    ev_at=$((ev_at + 1))
  done
}

# spread <function> <argument>...: the function once on each argument, the
# arguments dealt out to $JOBS shells at once, or to one each when they are
# fewer. The shells are named by the function, so two spreads at once are of
# two functions. Bound: one turn a shell.
spread() {
  sp_fn="$1"
  shift
  sp_n="$JOBS"
  [ "$#" -ge "$sp_n" ] || sp_n="$#"
  [ "$sp_n" != 0 ] || return 0
  sp_pids=""
  sp_i=0
  while [ "$sp_i" -lt "$sp_n" ]; do
    start "$sp_fn.$sp_i" every "$sp_n" "$sp_i" "$sp_fn" "$@"
    sp_pids="$sp_pids $!"
    sp_i=$((sp_i + 1))
  done
  # shellcheck disable=SC2086
  wait $sp_pids || true # collect says which ended early
  sp_i=0
  while [ "$sp_i" -lt "$sp_n" ]; do
    collect "$sp_fn.$sp_i"
    sp_i=$((sp_i + 1))
  done
}

# fixed_point <test> <rendering>: rendering the rendering changes nothing
fixed_point() {
  if ! "$lang" fmt "$2" > "$2.again" 2> "$2.again.err"; then
    cat "$2.again.err" >&2
    fail "$1" "its rendering does not parse"
  elif ! cmp -s "$2" "$2.again"; then
    diff "$2" "$2.again" >&2 || true
    fail "$1" "its rendering is not a fixed point"
  else
    passed=$((passed + 1))
  fi
}

# render <test> <file> <ok|same>: the file renders, as a fixed point or to itself
render() {
  if ! "$lang" fmt "$2" > "$OUT/$1.out" 2> "$OUT/$1.err"; then
    cat "$OUT/$1.err" >&2
    fail "$1" "does not render"
  elif [ "$3" = same ] && ! cmp -s "$2" "$OUT/$1.out"; then
    diff "$2" "$OUT/$1.out" >&2 || true
    fail "$1" "expected the file to be its own rendering"
  else
    fixed_point "$1" "$OUT/$1.out"
  fi
}

# clean <test> <file> [<name>]: check is silent on stderr; the reports on
# stdout are kept in $OUT/<test>.stacks for the -- stacks: and -- suspends:
# lines
clean() {
  if ! "$lang" check "$2" ${3:-} > "$OUT/$1.stacks" 2> "$OUT/$1.check" || [ -s "$OUT/$1.check" ]
  then
    cat "$OUT/$1.check" >&2
    fail "$1" "expected check to be silent"
    return 1
  fi
  passed=$((passed + 1))
}

# stacks <test> <expected lines>: the stack report is exactly these lines
stacks() {
  printf '%s\n' "$2" > "$OUT/$1.stacks.expect"
  grep -v '^suspends \|^coro ' "$OUT/$1.stacks" > "$OUT/$1.stacks.got" || true
  if ! cmp -s "$OUT/$1.stacks.expect" "$OUT/$1.stacks.got"; then
    diff "$OUT/$1.stacks.expect" "$OUT/$1.stacks.got" >&2 || true
    fail "$1" "the stack report differs from the -- stacks: lines"
  else
    passed=$((passed + 1))
  fi
}

# suspends <test> <expected lines>: the suspension report is exactly these
suspends() {
  printf '%s\n' "$2" > "$OUT/$1.suspends.expect"
  sed -n -e 's/^suspends //p' -e 's/^coro //p' "$OUT/$1.stacks" > "$OUT/$1.suspends.got"
  if ! cmp -s "$OUT/$1.suspends.expect" "$OUT/$1.suspends.got"; then
    diff "$OUT/$1.suspends.expect" "$OUT/$1.suspends.got" >&2 || true
    fail "$1" "the suspension report differs from the -- suspends: lines"
  else
    passed=$((passed + 1))
  fi
}

# compiles <test>: the C in $OUT/<test>.c compiles with the cell flags
compiles() {
  # shellcheck disable=SC2086
  if ! $CELL_CC -c "$OUT/$1.c" -o "$OUT/$1.o" 2> "$OUT/$1.cc"; then
    cat "$OUT/$1.cc" >&2
    fail "$1" "its C does not compile with the cell flags"
  else
    echo "$OUT/$1.o" >> "$OUT/objects"
    passed=$((passed + 1))
  fi
}

finish() {
    # The shells append to the list as they compile: sorted, it is the same list
    # every run, and the Makefile links the runtime whole with its first.
    LC_ALL=C sort -o "$OUT/objects" "$OUT/objects"

    if [ "$failed" != 0 ]; then
        echo "lang/test.sh: $failed failed, $passed passed" >&2
        exit 1
    fi
    echo "lang/test.sh: $passed passed"
    trap - EXIT
}

docs_examples() {
    # The documentation's examples: fenced blocks with no info string whose
    # first line begins a definition or a comment. Each becomes a unit.
    say "the examples of docs/lang.md"
    rm -f "$OUT"/doc_*.g
    awk -v out="$OUT" '
        /^```/ {
            if (inblock) { inblock = 0; next }
            inblock = 1; keep = ($0 == "```"); first = 1; n++
            file = sprintf("%s/doc_lang_%02d.g", out, n); next
        }
        inblock && keep {
            if (first && $0 !~ /^[ \t]*$/) {
                first = 0
                if ($0 !~ /^(fn|type|global|persist|raw) / && $0 !~ /^--/) keep = 0
            }
            if (keep) print > file
        }' docs/lang.md
    for file in "$OUT"/doc_*.g; do
        [ -e "$file" ] || continue
        name="$(basename "$file" .g)"
        clean "$name" "$file" && render "$name" "$file" ok || continue
        grep -q '^fn main' "$file" || continue
        status=0
        "$lang" build "$file" > "$OUT/$name.c" 2> "$OUT/$name.build" || status=$?
        if [ "$status" = 0 ] && [ ! -s "$OUT/$name.build" ]; then
            compiles "$name"
        elif [ "$status" = 1 ] && ! grep -q -v '^E0\(29\|3[0-2]\) ' "$OUT/$name.build"; then
            passed=$((passed + 1)) # refused by a later step, every line a refusal
        else
            cat "$OUT/$name.build" >&2
            fail "$name" "expected build to emit C or to refuse with a later step's lines"
        fi
    done
}

# The code Home's own model is shown for a window app, beside the library it
# calls. A changed signature there would teach the model a call that fails.
home_example() {
    say "the window app in Home's instructions"
    rm -rf "$OUT/home"
    mkdir -p "$OUT/home"
    cp -R src/std src/std.g src/sys.g src/prelude.g "$OUT/home/"
    text="$(sed -n 's/^const WINDOW_API str = "\(.*\)"$/\1/p' src/sys/home/llm.g | sed 's/\\"/"/g')"
    printf '%b' "$text" | awk '/^```/ { on = $0 == "```g"; next } on' > "$OUT/home/window_app.g"
    : > "$OUT/home.err"
    for name in main heading; do
        if grep -q "^fn $name " "$OUT/home/window_app.g" &&
            "$lang" check "$OUT/home" "window_app.$name" > /dev/null 2> "$OUT/home.err" && [ ! -s "$OUT/home.err" ]; then
            passed=$((passed + 1))
        else
            cat "$OUT/home.err" >&2
            fail "home_example" "expected window_app.$name of WINDOW_API to check clean"
        fi
    done
}

if [ "${1-}" = --docs ]; then
    docs_examples
    home_example
    finish
    exit 0
fi

# builds <test> <file> [<refusal lines>]: build emits C that compiles, or
# prints exactly the refusal lines
builds() {
  status=0
  "$lang" build "$2" > "$OUT/$1.c" 2> "$OUT/$1.build" || status=$?
  if [ -n "${3:-}" ]; then
    printf '%s\n' "$3" > "$OUT/$1.build.expect"
    if [ "$status" != 1 ]; then
      cat "$OUT/$1.build" >&2
      fail "$1" "expected build to refuse with status 1, got $status"
    elif ! cmp -s "$OUT/$1.build.expect" "$OUT/$1.build"; then
      diff "$OUT/$1.build.expect" "$OUT/$1.build" >&2 || true
      fail "$1" "the refusals differ from the -- build: lines"
    else
      passed=$((passed + 1))
    fi
  elif [ "$status" != 0 ] || [ -s "$OUT/$1.build" ]; then
    cat "$OUT/$1.build" >&2
    fail "$1" "expected build to be silent"
  else
    compiles "$1"
  fi
}

# program <file>: a program of lang/test/ and what its markers say
program() {
  file="$1"
  name="$(basename "$file" .g)"
  expect="$(sed -n 's/^-- expect: //p' "$file")"
  fmt="$(sed -n 's/^-- fmt: //p' "$file")"
  only="$(sed -n 's/^-- only: //p' "$file")"
  report="$(sed -n 's/^-- stacks: //p' "$file")"
  suspension="$(sed -n 's/^-- suspends: //p' "$file")"
  refusals="$(sed -n 's/^-- build: //p' "$file")"
  if [ -n "$fmt" ] && [ -z "$expect" ]; then
    render "$name" "$file" "$fmt"
    return 0
  fi
  if [ -z "$expect" ] || [ -n "$fmt" ]; then
    fail "$name" "needs one of -- expect: and -- fmt:"
    return 0
  fi
  case "$expect" in
  ok | same)
    if clean "$name" "$file" "$only"; then
      [ -z "$report" ] || stacks "$name" "$report"
      [ -z "$suspension" ] || suspends "$name" "$suspension"
      render "$name" "$file" "$expect"
      [ -n "$only" ] || builds "$name" "$file" "$refusals"
    fi
    ;;
  *)
    printf '%s\n' "$expect" > "$OUT/$name.expect"
    status=0
    "$lang" check "$file" $only > /dev/null 2> "$OUT/$name.err" || status=$?
    if [ "$status" != 1 ]; then
      cat "$OUT/$name.err" >&2
      fail "$name" "expected exit status 1, got $status"
    elif ! cmp -s "$OUT/$name.expect" "$OUT/$name.err"; then
      diff "$OUT/$name.expect" "$OUT/$name.err" >&2 || true
      fail "$name" "the diagnostics differ from the -- expect: lines"
    else
      passed=$((passed + 1))
    fi
    ;;
  esac
}
set -- lang/test/*.g
say "$# programs, lang/test/*.g"
spread program "$@"

# Execute the emitted C for the WRITE batch marked in build_sys.g against
# an in-memory ring. This observes slots and doorbells directly; the -- run:
# lines document image output but cannot establish batching behavior.
write_batch_ring() {
  say "the generated WRITE batch at SYS_WRITE_MAX"
  if [ -z "${HOST_CC:-}" ]; then
    fail write-batch-ring "HOST_CC is required for the executable ring test"
    return 0
  fi
  {
    printf '%s\n' 'fn main = {'
    sed -n '/write-batch-test-begin/,/write-batch-test-end/{
      /write-batch-test-/d
      p
    }' lang/test/build_sys.g
    printf '%s\n' '}'
  } > "$OUT/write-batch-ring.g"
  batch_status=0
  "$lang" build "$OUT/write-batch-ring.g" > "$OUT/write-batch-ring.c" \
    2> "$OUT/write-batch-ring.build" || batch_status=$?
  if [ "$batch_status" != 0 ] || [ -s "$OUT/write-batch-ring.build" ]; then
    cat "$OUT/write-batch-ring.build" >&2
    fail write-batch-ring "its G fragment did not emit C"
  # The emitted fault instruction is AArch64-specific; the batching path is
  # host-independent, so normalize only that unreachable instruction here.
  elif ! sed 's/__asm__ volatile("brk #0");/__builtin_trap();/g' \
      "$OUT/write-batch-ring.c" > "$OUT/write-batch-ring.host.c"
  then
    fail write-batch-ring "its emitted C could not be prepared for the host"
  # shellcheck disable=SC2086
  elif ! $HOST_CC -std=c11 -O1 -g -Wall -Wextra -Werror -I. \
      "$OUT/write-batch-ring.host.c" lang/test/write_batch_test.c \
      -o "$OUT/write-batch-ring" 2> "$OUT/write-batch-ring.cc"
  then
    cat "$OUT/write-batch-ring.cc" >&2
    fail write-batch-ring "its emitted C and ring model did not compile"
  elif ! "$OUT/write-batch-ring" > "$OUT/write-batch-ring.out" \
      2> "$OUT/write-batch-ring.err"
  then
    cat "$OUT/write-batch-ring.err" "$OUT/write-batch-ring.out" >&2
    fail write-batch-ring "the emitted batch violated the ring assertions"
  else
    passed=$((passed + 1))
  fi
}
write_batch_ring

# Named layouts computed leaf first can be deeper than one recursive type walk.
# Their cached ownership still distinguishes a move-only leaf from a scalar.
awk 'BEGIN {
  print "type Level0 = rec leaf obj int"
  for (i = 1; i <= 67; i++) printf "type Level%d = rec value Level%d\n", i, i - 1
  print "type Packet = rec items slice Level67"
  print "fn main = { let _, _ = channel Packet }"
}' > "$OUT/deep-owner.g"
builds deep-owner "$OUT/deep-owner.g" "E025 Packet:0 Schema slice Level67 has elements that hold an owned object"
sed 's/leaf obj int/leaf int/' "$OUT/deep-owner.g" > "$OUT/deep-scalar.g"
clean deep-scalar "$OUT/deep-scalar.g"

# The descriptor walk must account for every attachment. At this
# depth the cached flags still decide whether a message is flat.
sed 's/slice Level67/wchan Level67/' "$OUT/deep-scalar.g" > "$OUT/deep-channel.g"
clean deep-channel "$OUT/deep-channel.g"
sed 's/leaf int/leaf cap Memory/;s/wchan Level67/wchan arr 10000 Level67/' "$OUT/deep-channel.g" > "$OUT/deep-cap.g"
builds deep-cap "$OUT/deep-cap.g" "E004 Packet:0 Limit types nest deeper than 64"
sed 's/leaf int/leaf ref int/' "$OUT/deep-channel.g" > "$OUT/deep-ref.g"
builds deep-ref "$OUT/deep-ref.g" "E024 Packet:0 NotFlat message holds a reference"
sed 's/leaf int/leaf opened int/' "$OUT/deep-channel.g" > "$OUT/deep-open.g"
builds deep-open "$OUT/deep-open.g" "E024 Packet:0 NotFlat object ownership and open handles are local to their table"

# A call through a block parameter contributes one edge per
# instance, even when later passes refresh the expression types.
awk 'BEGIN {
  print "fn invoke f (fn) = {"
  for (i = 0; i < 510; i++) print "  f ()"
  print "}\nfn main = {"
  for (i = 0; i < 512; i++) print "  invoke { }"
  print "}"
}' > "$OUT/block-edges.g"
clean block-edges "$OUT/block-edges.g"

# After name erasure wrap calls the int specialization of leaf. Its
# ownership summary must be ready before checking the return from wrap.
cat > "$OUT/erased-edge.g" <<'EOF'
type Px = int
const px Px = 1
fn leaf x T, s str -> str = { print x; s }
fn wrap x T -> str = { let a = copy "abc"; leaf x a }
fn main = { start (); print (wrap 1px) }
fn other = print (leaf 2 "ok")
fn start = other ()
EOF
builds erased-edge "$OUT/erased-edge.g" "E021 wrap:2 RootEscapes a -> the result"

# A block's parameter written through a view is a copy that its caller makes
# (docs/lang.md 3, "Data stacks"), in a global's initializer too. Native G has no blocks in
# one, so this is not in lang/test/.
cat > "$OUT/init-block.g" <<'EOF'
fn list n int -> buffer int = {
  var ys = buffer int
  push ys n
  ys
}
fn nine w view int = { w[0] = 9 }
fn both ys buffer int, f (fn buffer int -> int) -> int = {
  let a = f ys
  a * 10 + ys[0]
}
global xs buffer int = list 1
global got int = both xs { nine it; it[0] }
fn main = { print got "\n" }
EOF
builds init-block "$OUT/init-block.g"
[ "$(grep -c 'g_slot(.*"both:1"' "$OUT/init-block.c")" = 2 ] || fail init-block "the block writes its caller's value"

# Each initializer fits the visible-binding limit, including when the first
# reads a global whose initializer has not been checked yet.
awk 'BEGIN {
  for (g = 1; g <= 2; g++) {
    printf "global g%d int = {\n  let x0 = 0\n", g
    for (i = 1; i <= 2100; i++) printf "  let x%d = x%d\n", i, i - 1
    print (g == 1 ? "  x2100 + g2" : "  x2100")
    print "}"
  }
}' > "$OUT/global-locals.g"
clean global-locals "$OUT/global-locals.g"

# A program reaches at most 60 distinct blobs (lang.md 2, "Blobs"): 60
# are 60 slots, and one more is E004 when the program is built. The ids
# are two-byte values after 30 zero bytes.
blobs_tree() { # <directory> <count>
  mkdir -p "$1"
  awk -v n="$2" 'BEGIN {
    a = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
    for (i = 0; i < n; i++)
      printf "const B%d str = blob \"111111111111111111111111111111%s%s\"\n", i,
        substr(a, 6 + int(i / 58), 1), substr(a, 1 + i % 58, 1)
    printf "fn main = {\n  var n = 0\n"
    for (i = 0; i < n; i++) printf "  n = n + B%d.len\n", i
    print "  assert n >= 0\n}"
  }' > "$1/p.g"
}
blobs_tree "$OUT/blobs60" 60
blobs_tree "$OUT/blobs61" 61
if [ "$("$lang" assets "$OUT/blobs60" p.main 2> /dev/null | wc -l | tr -d ' ')" != 60 ]; then
  fail blobs60 "expected 60 slots"
elif ! "$lang" build "$OUT/blobs60" p.main > /dev/null 2>&1; then
  fail blobs60 "expected a program of 60 blobs to build"
else
  passed=$((passed + 1))
fi
if "$lang" build "$OUT/blobs61" p.main > /dev/null 2> "$OUT/blobs61.err" \
  || ! grep -q '^E004 .* Limit more than 60 blobs in a program$' "$OUT/blobs61.err"; then
  cat "$OUT/blobs61.err" >&2
  fail blobs61 "expected E004 for a program of 61 blobs"
else
  passed=$((passed + 1))
fi

# A chain of 14 functions that each may call the one before it twice and
# suspend gives the emitted C 2^14 resume sites, past what the emitter holds.
# A check makes no C, so the tree, its assets and the program's requirements
# are answered, and only a build is refused.
mkdir -p "$OUT/branches"
cp src/prelude.g "$OUT/branches/prelude.g"
awk 'BEGIN {
  print "fn leaf x int -> int = { yield (); x + 1 }"
  f = "leaf"
  for (i = 0; i < 14; i++) {
    printf "fn step%d x int -> int = if x < %d then %s (x + 1) else %s (x - 1)\n", i, i + 1, f, f
    f = "step" i
  }
  printf "fn main = print (%s 5) \"\\n\"\n", f
}' > "$OUT/branches/app.g"
branches_status=0
"$lang" build "$OUT/branches" app.main > /dev/null 2> "$OUT/branches.build" || branches_status=$?
if ! "$lang" check "$OUT/branches" > /dev/null 2> "$OUT/branches.err" \
  || ! "$lang" assets "$OUT/branches" app.main > /dev/null 2>> "$OUT/branches.err" \
  || ! "$lang" check "$OUT/branches" app.main "$OUT/branches.deps" > "$OUT/branches.out" 2>> "$OUT/branches.err" \
  || [ -s "$OUT/branches.err" ] || [ -s "$OUT/branches.out" ] \
  || ! grep -q '^[0-9a-f]\{64\} [0-9a-f]\{64\} 0$' "$OUT/branches.deps"; then
  cat "$OUT/branches.err" >&2
  fail branches "expected checks that make no C"
elif [ "$branches_status" = 0 ]; then
  fail branches "the emitter held it: give the chain more functions"
else
  passed=$((passed + 1))
fi

# Many programs checked from one reading: each has the status, the
# requirements and the diagnostics of a check of its own, whatever the one
# before it was. A tree that does not read, or defines a name twice, is said
# once, with no status.
mkdir -p "$OUT/each/tree" "$OUT/each/alone" "$OUT/each/out"
cp src/prelude.g "$OUT/each/tree/"
cat > "$OUT/each/tree/util.g" <<'END'
const WORD str = "x"
fn wrong n int -> str = n
fn twice n int -> int = n + n
END
printf '%s\n' 'fn main = print util.WORD (util.twice 2)' > "$OUT/each/tree/good.g"
printf '%s\n' 'fn main = print util.WORD (util.wrong 2)' > "$OUT/each/tree/bad.g"
printf '%s\n' 'fn main = print (util.twice util.WORD)' > "$OUT/each/tree/worse.g"
each_names="bad.main good.main gone.main worse.main util.twice"
each_same=1
: > "$OUT/each/want"
for name in $each_names; do
  status=0
  "$lang" check "$OUT/each/tree" $name "$OUT/each/alone/$name.deps" 2> "$OUT/each/alone/$name.err" || status=$?
  echo $status >> "$OUT/each/want"
done
"$lang" check "$OUT/each/tree" "$OUT/each/out/" $each_names > "$OUT/each/got" && each_same=0
cmp -s "$OUT/each/want" "$OUT/each/got" || each_same=0
diff -r "$OUT/each/alone" "$OUT/each/out" > "$OUT/each/diff" || each_same=0
[ "$(tr '\n' ' ' < "$OUT/each/got")" = "1 0 2 1 1 " ] || each_same=0
printf '%s\n' 'fn main = print (' > "$OUT/each/tree/bad.g"
"$lang" check "$OUT/each/tree" "$OUT/each/out/" $each_names > "$OUT/each/broken" 2> "$OUT/each/broken.err" && each_same=0
printf '%s\n' 'fn main = {}' 'fn main = {}' > "$OUT/each/tree/bad.g"
"$lang" check "$OUT/each/tree" "$OUT/each/out/" $each_names >> "$OUT/each/broken" 2>> "$OUT/each/broken.err" && each_same=0
if [ $each_same = 0 ] || [ -s "$OUT/each/broken" ] || [ "$(grep -c . "$OUT/each/broken.err")" != 2 ]; then
  cat "$OUT/each/want" "$OUT/each/got" "$OUT/each/diff" "$OUT/each/broken.err" >&2
  fail each "expected of many programs what a check of each says"
else
  passed=$((passed + 1))
fi

# The trees: each block of an expect file is a command, its status and its
# output.
tree_block() { # <test> <dir> <n> <command line> <status> <expected file>
  # The shell has one scope: the names here are the block's own, not the
  # loop's name and status.
  t="$1.$3"
  set -- "$1" "$2" "$3" "$4" "$5" "$6" ${4}
  t_cmd="$7"
  t_arg="${8:-} ${9:-}" # the name, and show's width or find's --refs
  t_status=0
  case "$t_cmd" in
  cc)
    "$lang" build "$2" $t_arg > "$OUT/$t.c" 2> "$OUT/$t.err" || t_status=$?
    : > "$OUT/$t.out"
    if [ "$t_status" = 0 ] && ! $CELL_CC -c "$OUT/$t.c" -o "$OUT/$t.o" 2>> "$OUT/$t.err"; then
      t_status=cc
    elif [ "$t_status" = 0 ]; then
      echo "$OUT/$t.o" >> "$OUT/objects"
    fi
    ;;
  build)
    "$lang" build "$2" $t_arg > "$OUT/$t.c" 2> "$OUT/$t.err" || t_status=$?
    : > "$OUT/$t.out"
    ;;
  *) "$lang" "$t_cmd" "$2" $t_arg > "$OUT/$t.out" 2> "$OUT/$t.err" || t_status=$? ;;
  esac
  cat "$OUT/$t.err" "$OUT/$t.out" > "$OUT/$t.got"
  if [ "$t_status" != "$5" ]; then
    cat "$OUT/$t.got" >&2
    fail "$1" "\$ $4: expected status $5, got $t_status"
  elif ! cmp -s "$6" "$OUT/$t.got"; then
    diff "$6" "$OUT/$t.got" >&2 || true
    fail "$1" "\$ $4: the output differs from the expect file's"
  else
    passed=$((passed + 1))
  fi
}

# tree <expect file>: the blocks of a tree's expect file
tree() {
  expect="$1"
  [ -e "$expect" ] || return 0
  dir="$(dirname "$expect")"
  name="$(basename "$dir")"
  n=0
  line=""
  status=""
  rm -f "$OUT/$name".*.want
  # Bound: one turn per line of the expect file.
  while IFS= read -r l || [ -n "$l" ]; do
    case "$l" in
    '$ '*)
      [ -z "$line" ] || tree_block "$name" "$dir" "$n" "$line" "$status" "$OUT/$name.$n.want"
      n=$((n + 1))
      line="${l#\$ }"
      status=0
      : > "$OUT/$name.$n.want"
      ;;
    '= '*) status="${l#= }" ;;
    *) [ -z "$line" ] || printf '%s\n' "$l" >> "$OUT/$name.$n.want" ;;
    esac
  done < "$expect"
  [ -z "$line" ] || tree_block "$name" "$dir" "$n" "$line" "$status" "$OUT/$name.$n.want"
  [ "$n" != 0 ] || fail "$name" "its expect file has no command"
}
set -- lang/test/*/expect
say "$# trees, lang/test/*/"
spread tree "$@"

# Both forms read back (docs/lang.md 2, "Namespaces and files", the
# canonical form): a tree with every file in its full form is the same tree,
# and one with every file in its short form has the tree's full form.
# Each file of the copy renders in full as itself and in short as the
# canonical form of the file it was made from, so the short form is a
# function of the definitions alone. A full name that names nothing is
# rendered as written, so those two would not see one that stopped reading
# back: the tree's check of the copy says what the tree's says, each
# unresolved name and every other diagnostic. For src/ and every tree here
# whose files parse and whose names are a table; a path with a space is
# split, and the Makefile's list of these files has none.
#
# A tree is seven runs of the compiler however many files it has, each a
# parse of the tree: its files in their full form, which are the copy; the
# copy's in their full form and in their short; the tree's in their short,
# and those in their full form; and the two checks. Each of the first five
# is every file of a tree in one text, which files_of deals out to files.
# The trees are spread, and src/ is most of their time, so they are started
# in a shell beside the parts below, which go one command after another,
# and collected at the end. The copies are under _build/lang-test/full/ and
# what is read back from them under _build/lang-test/back/, a directory a
# tree.

# files_of <tree> <command> <dir> <to> <list> <what>: every file of the tree
# at dir in the command's form, fmt or full, one run of the compiler
# (docs/lang.md 6, "Reading and checking"), each under <to> at its path in
# the tree, whose directories <to> has. What the compiler printed is
# <to>.all: before each file, a line of its count of lines and its path.
# Status 1, a failure said that begins with <what>, when the compiler
# fails, when it printed another text than that, and when the files are not
# the ones <list> names, each once: a path a line, as find prints them
# under the tree.
files_of() {
  fo_status=0
  "$lang" "$2" "$3" "$3/" > "$4.all" 2> "$4.err" || fo_status=$?
  if [ "$fo_status" != 0 ]; then
    cat "$4.err" >&2
    fail "$1" "$6: lang $2 $3 $3/ ended with status $fo_status"
    return 1
  fi
  if ! LC_ALL=C awk -v from="$3/" -v to="$4/" -v list="$5" '
      FILENAME == list { want[substr($0, 3)] = 1; wants++; next }
      left == 0 {
        path = substr($0, length($1) + 2)
        if ($1 !~ /^[0-9]+$/ || substr(path, 1, length(from)) != from) {
          print "line " FNR " is no count of lines and path of a file: " $0 > "/dev/stderr"
          bad = 1
          exit
        }
        name = substr(path, length(from) + 1)
        if (!(name in want) || (name in seen)) {
          print "line " FNR " is " (name in seen ? "a file a second time" : "no file of the tree") ": " $0 > "/dev/stderr"
          bad = 1
          exit
        }
        seen[name] = 1
        files++
        if (file != "") close(file)
        file = to name
        printf "" > file
        left = $1 + 0
        next
      }
      { print > file; left-- }
      END {
        if (!bad && left != 0) print "the last file is " left " lines short" > "/dev/stderr"
        else if (!bad && files != wants) print files + 0 " of the " wants " files of the tree" > "/dev/stderr"
        exit (bad || left != 0 || files != wants)
      }' "$5" "$4.all" 2>> "$4.err"; then
    cat "$4.err" >&2
    fail "$1" "$6: lang $2 $3 $3/ did not print the files of the tree, each once"
    return 1
  fi
}

# alike <tree> <dir> <a> <b> <form> <what>: the files under a are the files
# under b. Status 1 when they are not, a failure said for each file of the
# tree at dir whose two differ: its form, and what that does not do.
alike() {
  if diff -r "$3" "$4" > /dev/null 2>&1; then
    return 0
  fi
  al_failed="$failed"
  # Bound: the files of the two.
  for al_f in $({ (cd "$3" && find . -name '*.g') && (cd "$4" && find . -name '*.g'); } | sort -u); do
    al_f="${al_f#./}"
    if ! cmp -s "$3/$al_f" "$4/$al_f"; then
      diff "$3/$al_f" "$4/$al_f" >&2 || true
      fail "$1" "the $5 form of $2/$al_f $6"
    fi
  done
  [ "$failed" != "$al_failed" ] || fail "$1" "$3 and $4 differ in what is no file of $2"
  return 1
}

# checks_alike <tree> <dir> <copy>: the copy checks as the tree does
checks_alike() {
  "$lang" check "$2" > "$OUT/$1.tree" 2>&1 || echo "status $?" >> "$OUT/$1.tree"
  "$lang" check "$3" > "$OUT/$1.tree.full" 2>&1 || echo "status $?" >> "$OUT/$1.tree.full"
  if ! cmp -s "$OUT/$1.tree" "$OUT/$1.tree.full"; then
    diff "$OUT/$1.tree" "$OUT/$1.tree.full" >&2 || true
    fail "$1" "the tree in its full form does not check as the tree does"
  else
    passed=$((passed + 1))
  fi
}

# full_tree <dir>: the tree's copy in its full form reads back as itself,
# shortens to the tree's canonical form, which reads back as the copy, and
# checks as the tree does; the first that fails is the one said.
full_tree() {
  name="${1##*/}"
  copy="$OUT/full/$name"
  back="$OUT/back/$name"
  # The directories the compiler reads (lang/dir.c): a link's too, and none
  # whose name begins with ".". Bound: one turn a directory.
  for d in $(cd "$1" && find -L . -name '.?*' -prune -o -type d -print); do
    mkdir -p "$copy/$d" "$back/full/$d" "$back/short/$d" "$back/canon/$d" "$back/again/$d"
  done
  # The files the compiler reads, which each of the five texts is to hold.
  # What find could not read is not in the list, and the text that has it
  # is refused: find's own status ends nothing.
  list="$back/files"
  (cd "$1" && find -L . -name '.?*' -prune -o -name '*.g' ! -name '*.binary.g' -print) > "$list" || true
  files_of "$name" full "$1" "$copy" "$list" "the tree is not rendered in full" &&
    files_of "$name" full "$copy" "$back/full" "$list" "the tree in its full form does not read back" &&
    alike "$name" "$1" "$copy" "$back/full" full "does not read back as itself" &&
    files_of "$name" fmt "$1" "$back/canon" "$list" "the tree is not rendered in short" &&
    files_of "$name" fmt "$copy" "$back/short" "$list" "the tree in its full form does not shorten" &&
    alike "$name" "$1" "$back/canon" "$back/short" full "does not shorten to the file's canonical form" &&
    files_of "$name" full "$back/canon" "$back/again" "$list" "the tree in its short form does not read back" &&
    alike "$name" "$1" "$copy" "$back/again" short "does not read back as the same definitions" &&
    checks_alike "$name" "$1" "$copy" || true
}
reads_back() {
  dirs=src
  for dir in lang/test/*/; do
    dir="${dir%/}"
    "$lang" fmt "$dir" > /dev/null 2>&1 || continue # a syntax error, a name defined twice
    dirs="$dirs $dir"
  done
  rm -rf "$OUT/full" "$OUT/back"
  # shellcheck disable=SC2086
  set -- $dirs
  say "both forms of $# trees read back, beside the other parts"
  spread full_tree "$@"
}
start reads_back reads_back
reads_back_pid=$!

# The two hashes (docs/source.md 3, acceptance 2): the expect files pin
# each hash; here is what they mean, one relation per line.
say "the two hashes"
hash_of() { # <dir> <name> <field>: field 1 is the text hash, 2 the code hash
  "$lang" hash "lang/test/$1" "$2" 2> /dev/null | cut -d ' ' -f "$3"
}
text_of() { hash_of "$1" "$2" 1; }
code_of() { hash_of "$1" "$2" 2; }
same() { # <what> <a> <b>
  if [ -z "$2" ] || [ "$2" != "$3" ]; then
    fail hashes "$1: expected one hash, got '$2' and '$3'"
  else
    passed=$((passed + 1))
  fi
}
differ() { # <what> <a> <b>
  if [ -z "$2" ] || [ -z "$3" ] || [ "$2" = "$3" ]; then
    fail hashes "$1: expected two hashes, got '$2' and '$3'"
  else
    passed=$((passed + 1))
  fi
}

# Namespace aliases expand before either hash is computed.
same "use: text" "$(text_of tree_use app.calc)" "$(text_of tree_use plain.calc)"
same "use: code" "$(code_of tree_use app.calc)" "$(code_of tree_use plain.calc)"

# A type renamed across the tree, with a field and a variant: every text
# that names them changes, no code hash does.
for n in app.main lib.area lib.Shape; do
  differ "renamed: text of $n" "$(text_of hash_rename_a $n)" "$(text_of hash_rename_b $n)"
  same "renamed: code of $n" "$(code_of hash_rename_a $n)" "$(code_of hash_rename_b $n)"
done
differ "renamed: text of the type" "$(text_of hash_rename_a lib.Point)" "$(text_of hash_rename_b lib.Vec)"
same "renamed: code of the type" "$(code_of hash_rename_a lib.Point)" "$(code_of hash_rename_b lib.Vec)"

# Two functions that differ only in the names of their locals have one
# code hash, also when a local has the name of a definition it hides; a
# function's own name is in its code hash.
differ "locals: text" "$(text_of hash_locals a.total)" "$(text_of hash_locals b.total)"
same "locals: code" "$(code_of hash_locals a.total)" "$(code_of hash_locals b.total)"
same "locals: a local named as a global" "$(code_of hash_locals a.total)" "$(code_of hash_locals c.total)"
# The two argument blocks reserve positions for it, but neither
# consumes a checked binding. The last local must still hash by position.
mkdir -p "$OUT/local-positions"
for name in a b; do
  awk -v name="$name" 'BEGIN {
    print "fn f -> opt opt int = {"
    for (i = 0; i < 4094; i++) print "  let _ = 0"
    print "  Some ({ Some ({ let " name " = 1; " name " }) })"
    print "}"
  }' > "$OUT/local-positions/$name.g"
done
same "locals: last binding in argument blocks" \
  "$("$lang" hash "$OUT/local-positions" a.f | cut -d ' ' -f 2)" \
  "$("$lang" hash "$OUT/local-positions" b.f | cut -d ' ' -f 2)"
differ "locals: the function's own name" "$(code_of hash_locals a.total)" "$(code_of hash_locals a.other)"
same "locals: a template has no code hash" - "$(code_of hash_locals fold)"

# In a type written as an expression a type word is the word whatever
# local has its name (docs/lang.md 2, "Types"), so that local's name is
# not in the code hash, and buffer and arr are two types.
same "type words: a local named buffer" "$(code_of hash_typewords a.f)" "$(code_of hash_typewords b.f)"
same "type words: a local named arr" "$(code_of hash_typewords c.f)" "$(code_of hash_typewords d.f)"
differ "type words: buffer and arr" "$(code_of hash_typewords a.f)" "$(code_of hash_typewords c.f)"

# Structure: field and variant names are erased, order and types are not;
# a cycle through link is hashed as a unit.
same "types: fields renamed" "$(code_of hash_types t.A)" "$(code_of hash_types t.B)"
differ "types: fields reordered" "$(code_of hash_types t.A)" "$(code_of hash_types t.C)"
same "types: variants renamed" "$(code_of hash_types t.E)" "$(code_of hash_types t.F)"
differ "types: a field's type" "$(code_of hash_types t.E)" "$(code_of hash_types t.G)"
same "types: a cycle of one and of two" "$(code_of hash_types t.N)" "$(code_of hash_types t.P)"
same "types: two members of a cycle" "$(code_of hash_types t.P)" "$(code_of hash_types t.Q)"
differ "types: a cycle of another field" "$(code_of hash_types t.N)" "$(code_of hash_types t.M)"
differ "types: A1 and A2" "$(code_of hash_types t.A1)" "$(code_of hash_types t.A2)"
differ "types: B1 and B2" "$(code_of hash_types t.B1)" "$(code_of hash_types t.B2)"
same "types: R1 and R2" "$(code_of hash_types t.R1)" "$(code_of hash_types t.R2)"
differ "types: a field read by name at two positions" "$(code_of hash_types p.get)" "$(code_of hash_types q.get)"
same "types: a template has no code hash" - "$(code_of hash_types t.first)"

# An instance of a generic type is to the code the rec of its fields with
# the arguments filled (docs/lang.md 6, "The two hashes"): the instance and
# the rec written out are one, two instances differ, and arguments of one
# structure, an int and a named int, make one. The generic type has none.
same "generic: an instance and the rec written out" "$(code_of hash_generic a.take)" "$(code_of hash_generic b.take)"
differ "generic: two instances" "$(code_of hash_generic a.take)" "$(code_of hash_generic c.take)"
same "generic: arguments of one structure" "$(code_of hash_generic a.take)" "$(code_of hash_generic d.take)"
same "generic: the type itself has no code hash" - "$(code_of hash_generic t.Bx)"
same "types: tagged variants renamed, tags respelled" "$(code_of hash_types t.T8)" "$(code_of hash_types t.T8n)"
differ "types: an enum's tag type" "$(code_of hash_types t.T8)" "$(code_of hash_types t.T16)"
differ "types: a tag's high half" "$(code_of hash_types t.T64)" "$(code_of hash_types t.T64h)"

# A changed function changes the code hash of every program that reaches
# it and of no other, and no text but its own.
differ "reach: code of one.main" "$(code_of hash_reach_a one.main)" "$(code_of hash_reach_b one.main)"
same "reach: code of two.main" "$(code_of hash_reach_a two.main)" "$(code_of hash_reach_b two.main)"
for n in one.main two.main; do
  same "reach: text of $n" "$(text_of hash_reach_a $n)" "$(text_of hash_reach_b $n)"
done
differ "reach: text of lib.f" "$(text_of hash_reach_a lib.f)" "$(text_of hash_reach_b lib.f)"

# A move to another namespace is a rename; a constant is its value; a
# global is its full name.
differ "moved: text" "$(text_of hash_move_a app.main)" "$(text_of hash_move_b app.main)"
same "moved: code" "$(code_of hash_move_a app.main)" "$(code_of hash_move_b app.main)"
same "moved: code of the function" "$(code_of hash_move_a lib.sum)" "$(code_of hash_move_b util.sum)"
same "constants: one value" "$(code_of hash_move_a k.K)" "$(code_of hash_move_a j.J)"
same "constants: their readers" "$(code_of hash_move_a k.size)" "$(code_of hash_move_a j.size)"
differ "globals: two full names" "$(code_of hash_move_a g1.count)" "$(code_of hash_move_a g2.count)"

# A named type is its structure to the code: a program written with
# scene.Msg and its twin written with arr byte have one code hash and emit
# one C, byte for byte; so does a rec that refers back to itself through a
# named type; and the named type's own code hash is its structure's, a
# node alone over arr byte's two bytes (lang/hash.c, put_type).
differ "named: text of app.main" "$(text_of hash_named_a app.main)" "$(text_of hash_named_b app.main)"
same "named: code of app.main" "$(code_of hash_named_a app.main)" "$(code_of hash_named_b app.main)"
same "named: code of app.Node" "$(code_of hash_named_a app.Node)" "$(code_of hash_named_b app.Node)"
same "named: program without input" "$(code_of hash_cap named.program)" "$(code_of hash_cap plain.program)"
same "named: a capability's kind" "$(code_of hash_cap named.get)" "$(code_of hash_cap plain.get)"
differ "named: another capability's kind" "$(code_of hash_cap named.get)" "$(code_of hash_cap any.get)"
same "named: code of scene.Msg" "$(code_of hash_named_a scene.Msg)" \
  "$(printf '\020\021\004' | shasum -a 256 | cut -d ' ' -f 1)"
"$lang" build lang/test/hash_named_a app.main > "$OUT/hash_named_a.c" 2>&1 || true
"$lang" build lang/test/hash_named_b app.main > "$OUT/hash_named_b.c" 2>&1 || true
if cmp -s "$OUT/hash_named_a.c" "$OUT/hash_named_b.c"; then
  passed=$((passed + 1))
else
  diff "$OUT/hash_named_a.c" "$OUT/hash_named_b.c" >&2 || true
  fail hashes "named: the C of app.main is not its twin's"
fi

# A construction written without its type's name is a construction of the
# type its parameter names (docs/lang.md 2, "Expressions and statements"),
# and the full form writes that name: a program written with the names and
# its twin written without them have one text hash and one code hash and
# emit one C, byte for byte.
same "bare: text of app.main" "$(text_of hash_bare_a app.main)" "$(text_of hash_bare_b app.main)"
same "bare: code of app.main" "$(code_of hash_bare_a app.main)" "$(code_of hash_bare_b app.main)"
"$lang" build lang/test/hash_bare_a app.main > "$OUT/hash_bare_a.c" 2>&1 || true
"$lang" build lang/test/hash_bare_b app.main > "$OUT/hash_bare_b.c" 2>&1 || true
if cmp -s "$OUT/hash_bare_a.c" "$OUT/hash_bare_b.c"; then
  passed=$((passed + 1))
else
  diff "$OUT/hash_bare_a.c" "$OUT/hash_bare_b.c" >&2 || true
  fail hashes "bare: the C of app.main is not its twin's"
fi

# A number with a unit is its folded value to the code (docs/lang.md 2,
# "Units"): a program written with units and its twin written with the
# numbers they fold to have one code hash and emit one C, byte for byte;
# the same text under a unit of another value, or of another type, is
# another code.
differ "units: text of app.main" "$(text_of hash_units_a app.main)" "$(text_of hash_units_b app.main)"
same "units: code of app.main" "$(code_of hash_units_a app.main)" "$(code_of hash_units_b app.main)"
same "units: code of app.wait" "$(code_of hash_units_a app.wait)" "$(code_of hash_units_b app.wait)"
differ "units: a unit's value" "$(code_of hash_units_a app.wait)" "$(code_of hash_units_a other.wait)"
differ "units: a unit's type" "$(code_of hash_units_a narrow.f)" "$(code_of hash_units_a wide.f)"
"$lang" build lang/test/hash_units_a app.main > "$OUT/hash_units_a.c" 2>&1 || true
"$lang" build lang/test/hash_units_b app.main > "$OUT/hash_units_b.c" 2>&1 || true
if cmp -s "$OUT/hash_units_a.c" "$OUT/hash_units_b.c"; then
  passed=$((passed + 1))
else
  diff "$OUT/hash_units_a.c" "$OUT/hash_units_b.c" >&2 || true
  fail hashes "units: the C of app.main is not its twin's"
fi

# prog f is the code hash of f's program (docs/source.md 11): what holds
# one changes with what the program reaches and keeps its text, and a
# program's own code hash is the same whether or not a prog names it.
differ "prog: code of the holder" "$(code_of hash_prog_a app.starter)" "$(code_of hash_prog_b app.starter)"
same "prog: text of the holder" "$(text_of hash_prog_a app.starter)" "$(text_of hash_prog_b app.starter)"
differ "prog: code of the program" "$(code_of hash_prog_a app.worker)" "$(code_of hash_prog_b app.worker)"
same "prog: a program a prog names or none" "$(code_of hash_prog_a app.worker)" "$(code_of hash_prog_a lib.worker)"

"$lang" build lang/test/hash_prog_a app.starter "$OUT/starter.deps" > "$OUT/starter.c"
same "prog: checked root" "$(code_of hash_prog_a app.starter)" "$(cut -d' ' -f1 "$OUT/starter.deps" | head -1)"
same "prog: one direct requirement per definition" \
  "prog $(code_of hash_prog_a app.worker) app.worker
prog $(code_of hash_prog_a app.main) app.main" "$(tail -n +2 "$OUT/starter.deps")"

mkdir -p "$OUT/requirements"
cp lang/test/hash_prog_a/*.g "$OUT/requirements/"
cat >> "$OUT/requirements/app.g" <<'EOF'

fn helper = { let _ = prog worker }
fn dynamic target prog int = {
  helper ()
  let _ = prog lib.worker
  let _ = spawn prog target 17
}
EOF
"$lang" build "$OUT/requirements" app.dynamic "$OUT/dynamic.deps" > /dev/null
same "prog: helper and alias share one edge, dynamic opener adds none" \
  "prog $(code_of hash_prog_a app.worker) app.worker" "$(tail -n +2 "$OUT/dynamic.deps")"

differ "prog: named mains in distinct namespaces" \
  "$(code_of hash_program_interface alpha.main)" "$(code_of hash_program_interface beta.main)"
differ "prog: named through a spawn in a block argument" \
  "$(code_of hash_program_interface alpha.launch)" "$(code_of hash_program_interface beta.launch)"
differ "prog: independent start checks nested program arguments" \
  "$(code_of hash_program_interface alpha.admit)" "$(code_of hash_program_interface beta.admit)"
differ "prog: nested program arguments" \
  "$(code_of hash_program_interface alpha.nested)" "$(code_of hash_program_interface beta.nested)"
# Direction belongs to the structural interface, parameter spelling does not.
boot_digest() { sed -n 's/.*SYS_PROGRAM_MAGIC, {{[^}]*},{\([^}]*\)}}.*/\1/p' "$1"; }
same "prog: equal reader interfaces" \
  "$(boot_digest "$OUT/hash_program_interface.2.c")" "$(boot_digest "$OUT/hash_program_interface.3.c")"
differ "prog: opposite directions" \
  "$(boot_digest "$OUT/hash_program_interface.2.c")" "$(boot_digest "$OUT/hash_program_interface.4.c")"
differ "cap prog: optional reader and writer entries" \
  "$(boot_digest "$OUT/hash_program_interface.5.c")" "$(boot_digest "$OUT/hash_program_interface.6.c")"
differ "cap prog: no argument and a byte array" \
  "$(boot_digest "$OUT/hash_program_interface.7.c")" "$(boot_digest "$OUT/hash_program_interface.8.c")"
# A shared index must be loaded once. Both its check and the subscript
# must use the captured value, even if another cell changes the index.
index_body=$(sed -n '/^static uint32_t f_index.*{$/,/^}/p' "$OUT/build_typed_map.c")
if [ "$(printf '%s\n' "$index_body" | grep -c 'g_slice_data')" != 1 ] ||
   [ "$(printf '%s\n' "$index_body" | grep -c '__ATOMIC_RELAXED')" != 2 ]; then
  fail typed_map "one load of the index and one of the selected field"
else
  passed=$((passed + 1))
fi
# Depth identifies the site. The last argument requests Bedrock for
# transferable pairs. Only the private field used by a coroutine stays direct.
placements=$(sed -nE 's/^.* = g_chan_new\(.*, ([0-9]+), [0-9]+, ([01])\);$/\1=\2/p' "$OUT/build_placement.c" | tr '\n' ' ')
if [ "$placements" != "1=0 2=1 0=1 3=1 4=1 5=1 6=1 " ]; then
  fail placement "unexpected Channel placements ($placements)"
else
  passed=$((passed + 1))
fi
# Which sends ride with the recv after them (lang/cco.c send_then): in
# main the channels named yes_ and no_, in each coroutine function its
# one send.
sends_in() { awk -v f="static void co_$2(struct g_co* co) {" 'index($0, f) == 1 {on = 1} on && /^}/ {on = 0} on' "$OUT/$1.c" | grep -oE 'g_send(_then)?\(fr->[a-z_0-9]*' | tr '\n' ' '; }
st_got="$(sends_in build_send_then main)| $(sends_in build_send_then echo)| $(sends_in build_send_then relay)| $(sends_in build_send_then binds)| $(sends_in build_send_then holds)"
st_want="g_send_then(fr->v_yes_a_2 g_send_then(fr->v_yes_b_2 g_send(fr->v_no_c_2 g_send(fr->v_no_d_2 g_send(fr->v_no_e_2 | g_send_then(fr->p1 | g_send(fr->p1 | g_send(fr->p1 | g_send(fr->p1 "
if [ "$st_got" != "$st_want" ]; then
  printf 'got:  %s\nwant: %s\n' "$st_got" "$st_want" >&2
  fail send_then "the sends that ride with the recv after them"
else
  passed=$((passed + 1))
fi
# A fresh Memory clone is moved with READ rights. A named gift can own a
# live mapping and must keep its original handle. A channel's sending
# handle goes as a typed message's does.
if ! grep -Eq '= g_sendraw\(.*[,] 1\);' "$OUT/build_bytes.c" ||
   ! grep -Eq '= g_sendraw\(.*[,] 0\);' "$OUT/build_bytes.c" ||
   ! grep -Eq '= g_sendraw\(.*[,] 2\);' "$OUT/build_bytes.c"; then
  fail sendraw "fresh clone, mapped gift and sending handle use distinct ownership"
else
  passed=$((passed + 1))
fi
if grep -q 'struct sys_program g_program' "$OUT/build_prog_pin.c" ||
   ! grep -q '= f_setup();' "$OUT/build_prog_pin.c"; then
  fail prog "whole-text initialization and named-root catalog identity"
else
  passed=$((passed + 1))
fi

# A constant of a rec is its type and its folded fields (docs/lang.md 2):
# its code hash changes with a field's value and with what the program a
# prog field names is, and not with how a value is written, where the
# constant is or what its rec and fields are called.
same "constant of a rec: folded" "$(code_of hash_const_rec_a app.APP)" "$(code_of hash_const_rec_a app.FOLD)"
differ "constant of a rec: a scalar field" "$(code_of hash_const_rec_a app.APP)" "$(code_of hash_const_rec_a app.TWO)"
differ "constant of a rec: a buffer field" "$(code_of hash_const_rec_a app.APP)" "$(code_of hash_const_rec_a app.NAME)"
differ "constant of a rec: the zero prog" "$(code_of hash_const_rec_a app.APP)" "$(code_of hash_const_rec_a app.ZERO)"
same "constant of a rec: moved" "$(code_of hash_const_rec_a app.APP)" "$(code_of hash_const_rec_a moved.APP)"
same "constant of a rec: its rec renamed" "$(code_of hash_const_rec_a app.APP)" "$(code_of hash_const_rec_a renamed.APP)"
differ "constant of a rec: its program's body" "$(code_of hash_const_rec_a app.APP)" "$(code_of hash_const_rec_b app.APP)"
same "constant of a rec: text with its program's body" "$(text_of hash_const_rec_a app.APP)" "$(text_of hash_const_rec_b app.APP)"

# An unformatted namespace main still enters the build. A global of the
# same name and a comment that mentions one do not.
mains_tree="$OUT/mains/src"
mkdir -p "$mains_tree/rsms"
printf 'fn\n main = exit 0\n' > "$mains_tree/rsms/pong.g"
printf '%s\n' '-- fn main = exit 0' '' 'global main int = 0' > "$mains_tree/rsms/library.g"
if [ "$("$lang" mains "$mains_tree")" = rsms.pong.main ]; then
  passed=$((passed + 1))
else
  fail mains "expected only rsms.pong.main"
fi

# The cursor (docs/lang.md 6): no cut of a definition of src/, at a token's
# end or middle or a line's end, is final, and each definition whole is
# complete; and the texts of lang/test/cursor.txt get their verdicts.
say "the cursor"
if "$lang" cursor src > "$OUT/cursor.out" 2>&1; then
  passed=$((passed + 1))
else
  fail cursor "$(tail -5 "$OUT/cursor.out")"
fi
# A definition that ends in a quoted word ends past its last token.
rm -rf "$OUT/cursor-tree"
mkdir -p "$OUT/cursor-tree"
printf 'fn f `use` int -> int = `use`\n\nfn g -> int = 1\n' > "$OUT/cursor-tree/a.g"
# A column-zero call to a function named scrub continues its caller's body.
printf 'fn scrub value str -> bool = value.len > 0\nfn call -> bool =\nscrub "yes"\n' > "$OUT/cursor-tree/call.g"
if "$lang" cursor "$OUT/cursor-tree" > "$OUT/cursor-tree.out" 2>&1; then
  passed=$((passed + 1))
else
  fail cursor "$(tail -3 "$OUT/cursor-tree.out")"
fi
tab=$(printf '\t')
while IFS="$tab" read -r want text; do
  case "$want" in '' | '#'*) continue ;; esac
  body=$(printf '%b' "$text"; printf x)
  body=${body%x}
  bytes=$(printf '%s' "$body" | wc -c | tr -d ' ')
  got=$({ printf '%s\n' "$bytes"; printf '%s' "$body"; } | "$lang" cursor | cut -d ' ' -f 1)
  if [ "$got" = "$want" ]; then
    passed=$((passed + 1))
  else
    fail cursor "'$text' is $got, not $want"
  fi
done < lang/test/cursor.txt
# The protocol: a text longer than a unit holds is refused and the next
# request is answered; a line that is no length and a newline ends the
# process with status 2.
oversized=$(((10240 + 2 * 2560) * 1024 + 1)) # EDIT_BYTES_MAX + 1
got=$({
  printf '8\nfn f = 1'
  printf '%s\n' "$oversized"
  head -c "$oversized" /dev/zero | tr '\0' x
  printf '8\nfn f = 1'
} | "$lang" cursor | tr '\n' ' ')
if [ "$got" = "complete refused complete " ]; then
  passed=$((passed + 1))
else
  fail cursor "an oversized text between two: '$got', not 'complete refused complete '"
fi
# refused comes before the text is read: with no text after the length, the
# answer is said and then the process ends, status 2. (That it is flushed at
# once, while stdin stays open, this does not show.)
st=0
got=$(printf '%s\n' "$oversized" | "$lang" cursor 2> /dev/null) || st=$?
if [ "$got" = refused ] && [ "$st" = 2 ]; then
  passed=$((passed + 1))
else
  fail cursor "an oversized length with no text said '$got', status $st, not refused and 2"
fi
for line in -1 ' 3' 99999999999999999999999; do
  st=0
  printf '%s\nfn f = 1' "$line" | "$lang" cursor > /dev/null 2>&1 || st=$?
  if [ "$st" = 2 ]; then
    passed=$((passed + 1))
  else
    fail cursor "the length line '$line' ended with status $st, not 2"
  fi
done

# The text hash is SHA-256 over 0x01 and the full form.
same "text: the full form" "$(text_of hash_full scene.draw)" \
  "$({ printf '\001'; "$lang" full lang/test/hash_full scene.draw; } | shasum -a 256 | cut -d ' ' -f 1)"

wait "$reads_back_pid" || true # collect says whether it ended early
collect reads_back

finish
