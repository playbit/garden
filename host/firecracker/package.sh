#!/bin/sh
# Collect what a Linux parent needs to boot Garden with Firecracker, in
# _build/firecracker/bundle. Run through `gmake firecracker`.
#
#   Image          Garden's kernel for a Nitro Sandbox (linux/build.sh)
#   hello.cpio     Bedrock, the cell launcher and the G Hello
#   service.cpio   Bedrock, the launcher, init and the gateway a CLI talks to
#   root.cpio      Bedrock and the launcher. The store has the system to boot.
#   compiler.cpio  the compiler image tools/native-build.py feeds
#   run.py         the runner, and agentport.py, its agent stream, and boots.py
#   garden         what the Mac's garden runs here over ssh
#   service.py     playbit.host/1, with hosting.py and ledger.py
#   provider.sh    installs it for an access point on another machine
#   SHA256SUMS     of all the above
#
# No key, store, desktop, test corpus or path of this checkout goes in.
set -eu
cd "$(dirname "$0")/../.."
B=_build/firecracker
OUT=$B/bundle
rm -rf "$OUT"
mkdir -p "$OUT"

python3 tools/native-build.py --tree src --out "$B/programs" tests.hello.main tests.ping.main tests.cell_stop.main tests.counter.main sys.gateway.main

cat > "$B/root.list" <<END
dir /dev 0755 0 0
nod /dev/console 0600 0 0 c 5 1
dir /proc 0755 0 0
file /cell _build/cell-launcher 0755 0 0
file /init _build/bedrock 0755 0 0
END
{ cat "$B/root.list"; echo "file /hello $B/programs/tests.hello.main.bin 0644 0 0"; } > "$B/hello.list"
{
  cat "$B/root.list"
  echo "file /gateway $B/programs/sys.gateway.main.bin 0644 0 0"
  echo "file /start _build/apps/init.bin 0644 0 0"
} > "$B/service.list"
for name in root hello service; do
  _build/linux/gen_init_cpio -t 0 "$B/$name.list" > "$OUT/$name.cpio"
done
cp _build/linux-firecracker/Image "$OUT/Image"
cp _build/native/seed/image.cpio "$OUT/compiler.cpio"
(cd host/firecracker && cp run.py agentport.py boots.py garden hosting.py ledger.py service.py provider.sh "../../$OUT/")
(cd "$OUT" && shasum -a 256 Image *.cpio *.py *.sh garden > SHA256SUMS && cat SHA256SUMS)
