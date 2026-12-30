#!/usr/bin/env python3
"""One disposable Graviton parent for Nitro Sandboxes, with its end built in.

python3 host/firecracker/parent.py up   --profile P --region R --subnet S [--minutes 90] [--type m8g.xlarge]
python3 host/firecracker/parent.py down --profile P --region R
python3 host/firecracker/parent.py left --profile P --region R

`up` refuses to run while anything tagged by an earlier one exists, so there
is never a second parent. The machine powers itself off --minutes after its
launch, across reboots and with this Mac gone, and powering off terminates it
and deletes its disk. `down` does that now, removes the key and the security
group and then runs `left`, which exits 0 only when nothing is left.

The parent has no IAM role. Only this Mac's address reaches its SSH port.
"""
import argparse
import json
from pathlib import Path
import subprocess
import sys
import time
import urllib.request

NAME = "garden-hosted-trial"  # of the key and the group, and the tag on everything
STATE = Path(__file__).resolve().parents[2] / "_build/firecracker/parent"
AMI = "resolve:ssm:/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-6.18-arm64"
MINUTES_MAX = 240

# Runs at each boot, since the memory pool needs one reboot. The deadline is
# an absolute time from the first boot. The timer is armed before anything
# that can fail.
USER_DATA = """#!/bin/bash
set -u
cat > /usr/local/sbin/garden-deadline <<'END'
#!/bin/bash
f=/var/lib/garden-deadline
[ -s $f ] || echo $(( $(date +%s) + {minutes} * 60 )) > $f
left=$(( ($(cat $f) - $(date +%s)) / 60 ))
[ $left -gt 0 ] || left=0
shutdown -P +$left
END
chmod 755 /usr/local/sbin/garden-deadline
cat > /etc/systemd/system/garden-deadline.service <<'END'
[Unit]
Description=Terminate this disposable parent
[Service]
Type=oneshot
ExecStart=/usr/local/sbin/garden-deadline
[Install]
WantedBy=multi-user.target
END
systemctl enable --now garden-deadline.service || shutdown -P +5
grubby --update-kernel=ALL --args="nitro_enclaves.mempool={pool}M"
touch /var/lib/garden-ready
reboot
"""


class Aws:
    def __init__(self, args):
        self.base = ["aws", "--profile", args.profile, "--region", args.region, "--output", "json"]

    def __call__(self, *words, may_fail=False):
        done = subprocess.run([*self.base, *words], capture_output=True, text=True)
        if done.returncode:
            if may_fail:
                return None
            sys.exit(f"aws {' '.join(words[:2])}: {done.stderr.strip()}")
        return json.loads(done.stdout) if done.stdout.strip() else {}

    def left(self):
        """Everything this script can have made that still exists."""
        tag = f"Name=tag:Name,Values={NAME}"
        found = []
        for reservation in self("ec2", "describe-instances", "--filters", tag)["Reservations"]:
            found += [("instance", i["InstanceId"]) for i in reservation["Instances"]
                      if i["State"]["Name"] != "terminated"]
        found += [("volume", v["VolumeId"]) for v in self("ec2", "describe-volumes", "--filters", tag)["Volumes"]]
        found += [("interface", n["NetworkInterfaceId"]) for n in
                  self("ec2", "describe-network-interfaces", "--filters", f"Name=group-name,Values={NAME}")["NetworkInterfaces"]]
        found += [("group", g["GroupId"]) for g in
                  self("ec2", "describe-security-groups", "--filters", f"Name=group-name,Values={NAME}")["SecurityGroups"]]
        found += [("key", k["KeyPairId"]) for k in
                  self("ec2", "describe-key-pairs", "--filters", f"Name=key-name,Values={NAME}")["KeyPairs"]]
        return found


def up(aws, args):
    if not 10 <= args.minutes <= MINUTES_MAX:
        sys.exit(f"--minutes is 10 to {MINUTES_MAX}")
    if aws.left():
        sys.exit(f"an earlier parent is not gone: {aws.left()}. Run down first.")
    if not args.subnet:
        sys.exit("up needs --subnet, one with a route to the internet")
    vpc = aws("ec2", "describe-subnets", "--subnet-ids", args.subnet)["Subnets"][0]["VpcId"]
    STATE.mkdir(parents=True, exist_ok=True)
    key = STATE / "key"
    for old in (key, key.with_suffix(".pub")):
        old.unlink(missing_ok=True)
    subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", NAME, "-f", key], check=True)
    mine = urllib.request.urlopen("https://checkip.amazonaws.com", timeout=20).read().decode().strip()
    tags = f"Tags=[{{Key=Name,Value={NAME}}},{{Key=Project,Value=Garden}}]"
    try:
        aws("ec2", "import-key-pair", "--key-name", NAME, "--public-key-material", f"fileb://{key}.pub",
            "--tag-specifications", f"ResourceType=key-pair,{tags}")
        group = aws("ec2", "create-security-group", "--group-name", NAME, "--description",
                    "SSH to the disposable Garden parent", "--vpc-id", vpc, "--tag-specifications",
                    f"ResourceType=security-group,{tags}")["GroupId"]
        aws("ec2", "authorize-security-group-ingress", "--group-id", group, "--protocol", "tcp", "--port", "22",
            "--cidr", f"{mine}/32")
        made = aws("ec2", "run-instances", "--image-id", AMI, "--instance-type", args.type, "--count", "1",
                   "--key-name", NAME, "--network-interfaces",
                   f"DeviceIndex=0,SubnetId={args.subnet},Groups={group},AssociatePublicIpAddress=true,DeleteOnTermination=true",
                   "--enclave-options", "Enabled=true",
                   "--instance-initiated-shutdown-behavior", "terminate",
                   "--metadata-options", "HttpTokens=required,HttpPutResponseHopLimit=1",
                   "--block-device-mappings",
                   "DeviceName=/dev/xvda,Ebs={VolumeSize=16,VolumeType=gp3,DeleteOnTermination=true}",
                   "--user-data", USER_DATA.format(minutes=args.minutes, pool=args.pool),
                   "--tag-specifications", f"ResourceType=instance,{tags}", f"ResourceType=volume,{tags}",
                   f"ResourceType=network-interface,{tags}")
        instance = made["Instances"][0]["InstanceId"]
        launched = time.time()
        aws("ec2", "wait", "instance-running", "--instance-ids", instance)
        about = aws("ec2", "describe-instances", "--instance-ids", instance)["Reservations"][0]["Instances"][0]
        address = about["PublicIpAddress"]
        ssh = ["ssh", "-i", str(key), "-o", f"UserKnownHostsFile={STATE}/known_hosts", "-o",
               "StrictHostKeyChecking=accept-new", "-o", "ConnectTimeout=5", f"ec2-user@{address}"]
        (STATE / "known_hosts").unlink(missing_ok=True)
        # Do not leave a machine running that has not shown its own end.
        check = ("test -e /var/lib/garden-ready && grep -q nitro_enclaves.mempool /proc/cmdline"
                 " && test -e /run/systemd/shutdown/scheduled && cat /run/systemd/shutdown/scheduled")
        deadline = time.monotonic() + 420
        while True:
            seen = subprocess.run([*ssh, check], capture_output=True, text=True)
            if seen.returncode == 0:
                break
            if time.monotonic() > deadline:
                sys.exit(f"the parent never showed its shutdown timer: {seen.stderr}")
            time.sleep(5)
    except BaseException:
        print("up failed, taking everything down", file=sys.stderr)
        down(aws, args)
        raise
    record = {"instance": instance, "type": args.type, "launched": launched, "minutes": args.minutes, "ssh": ssh}
    (STATE / "parent.json").write_text(json.dumps(record, indent=1) + "\n")
    print(json.dumps(record))
    print(seen.stdout.strip())


def down(aws, _args):
    machines = [name for kind, name in aws.left() if kind == "instance"]
    if machines:
        aws("ec2", "terminate-instances", "--instance-ids", *machines)
        aws("ec2", "wait", "instance-terminated", "--instance-ids", *machines)
    for kind, name in aws.left():
        if kind == "key":
            aws("ec2", "delete-key-pair", "--key-pair-id", name)
        elif kind == "group":
            aws("ec2", "delete-security-group", "--group-id", name)
    left(aws, _args)


def left(aws, _args):
    for _ in range(12):  # a deleted volume stays listed for a moment
        found = aws.left()
        if not found:
            print("nothing left")
            return
        time.sleep(5)
    sys.exit(f"STILL THERE: {found}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("op", choices=("up", "down", "left"))
    parser.add_argument("--profile", required=True)
    parser.add_argument("--region", required=True)
    parser.add_argument("--subnet", help="for up: the public subnet to launch in")
    parser.add_argument("--type", default="m8g.xlarge")
    parser.add_argument("--minutes", type=int, default=90, help="until the machine ends itself")
    parser.add_argument("--pool", type=int, default=12288, help="MiB of the parent reserved for sandboxes")
    args = parser.parse_args()
    {"up": up, "down": down, "left": left}[args.op](Aws(args), args)


if __name__ == "__main__":
    main()
