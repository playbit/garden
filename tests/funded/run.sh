#!/bin/sh
# After gmake, run the G starter as first in a disposable Garden.
set -eu
. ./_build/app.env
dir=_build/tests/funded
mkdir -p "$dir"
$APP_CC -c tests/funded/boot.c -o "$dir/boot.o"
$APP_LD -Wl,--wrap=cell_event_next $APP_OBJS _build/obj/tests/funded.g.o "$dir/boot.o" -o "$dir/start.elf"
$APP_OBJCOPY -O binary "$dir/start.elf" "$dir/start.bin"
counter=_build/tests/funded_counter.g.bin
./run.sh incognito=1 first=2 prog="$counter" _build/tests/funded_parent.g.bin "$counter" \
    "$dir/start.bin" > "$dir/console" 2>&1 || {
    cat "$dir/console"
    exit 1
}
cat "$dir/console"
grep -q '^funded starts passed' "$dir/console"
grep -Eq 'cell [0-9]+: exit 0:' "$dir/console"
