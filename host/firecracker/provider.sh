#!/bin/sh
# Run the service on this parent for one access point (docs/hosting.md#reaching-it-from-an-access-point).
#
# As root, in the unpacked bundle:  provider.sh CONFIG AP_KEY.pub AP_ADDRESS
#
# CONFIG names the user garden-ap as "ap". Only that user can connect to the
# service's socket, and all it can do here is forward a connection to one: an
# sshd of its own takes one key from one address and starts no program. The
# configuration of the parent's own sshd is left as it is.
set -eu
[ $# = 3 ] || { sed -n 2,9p "$0"; exit 2; }
config=$(realpath "$1") key=$(realpath "$2") address=$3
cd "$(dirname "$0")"
sha256sum --quiet -c SHA256SUMS
here=$(pwd) etc=/etc/garden-host
case $address in *[!0-9.]*|'') echo "provider.sh: $address is no IPv4 address" >&2; exit 2;; esac

id garden-ap >/dev/null 2>&1 || useradd --system --no-create-home --home-dir / --shell /usr/sbin/nologin garden-ap
usermod -p '*' garden-ap # no password, and not locked, which sshd would refuse
install -d -m 0755 $etc
install -m 0600 "$config" $etc/config
{ printf 'restrict,port-forwarding '; cat "$key"; } > $etc/ap.keys
chmod 0644 $etc/ap.keys
cat > $etc/sshd_config <<EOF
Port 443
PidFile none
HostKey /etc/ssh/ssh_host_ed25519_key
AllowUsers garden-ap@$address
AuthorizedKeysFile $etc/ap.keys
AuthenticationMethods publickey
UsePAM no
# The one thing this key may open. sshd holds socket paths to PermitOpen as
# well, and with AllowTcpForwarding no it would refuse them all.
AllowTcpForwarding local
PermitOpen [/run/garden-host/ap.sock]:*
PermitListen none
AllowStreamLocalForwarding local
AllowAgentForwarding no
X11Forwarding no
PermitTunnel no
PermitTTY no
PermitUserRC no
MaxSessions 0
ForceCommand /usr/sbin/nologin
# An account that signs out while the AP cannot be reached is admitted here
# until this notices, 20 seconds later.
ClientAliveInterval 5
ClientAliveCountMax 3
EOF
cat > /etc/systemd/system/garden-host-sshd.service <<EOF
[Unit]
Description=The access point's way to garden-host
StartLimitIntervalSec=0
[Service]
RuntimeDirectory=sshd
RuntimeDirectoryPreserve=yes
ExecStart=$(command -v sshd || echo /usr/sbin/sshd) -D -e -f $etc/sshd_config
Restart=always
RestartSec=1
[Install]
WantedBy=multi-user.target
EOF
cat > /etc/systemd/system/garden-host.service <<EOF
[Unit]
Description=playbit.host/1, Garden workers for accounts
StartLimitIntervalSec=0
[Service]
RuntimeDirectory=garden-host
RuntimeDirectoryMode=0711
ExecStart=/usr/bin/python3 $here/service.py /var/lib/garden-host $etc/config /run/garden-host/ap.sock
Restart=always
RestartSec=1
[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable garden-host garden-host-sshd
systemctl restart garden-host garden-host-sshd
# What the AP has to know this machine by. An sshd that cannot have its port is
# active for a moment too, so the port itself has to answer with the key.
key=$(cut -d ' ' -f 1,2 /etc/ssh/ssh_host_ed25519_key.pub)
for i in 1 2 3 4 5 6 7 8 9 10; do
    if [ "$(stat -c %U /run/garden-host/ap.sock 2>/dev/null)" = garden-ap ] && systemctl is-active --quiet garden-host \
        && [ "$(ssh-keyscan -T 2 -p 443 -t ed25519 127.0.0.1 2>/dev/null | cut -d ' ' -f 2,3)" = "$key" ]; then
        echo "$key"
        exit 0
    fi
    sleep 1
done
echo "provider.sh: the service does not run, its socket is not garden-ap's (\"ap\" in CONFIG), or port 443 is not its sshd's:" >&2
journalctl -u garden-host -u garden-host-sshd -n 12 --no-pager -o cat >&2
exit 1
