#!/usr/bin/env python3
"""One disposable Graviton parent for Nitro Sandboxes, with its end built in.

python3 host/firecracker/parent.py up   --profile P --region R --subnet S [--minutes 90] [--type m8g.xlarge] [--ap ADDRESS]
python3 host/firecracker/parent.py down --profile P --region R
python3 host/firecracker/parent.py left --profile P --region R

`up` refuses to run while anything tagged by an earlier one exists, so there
is never a second parent. The machine powers itself off --minutes after its
first boot, across reboots and with this Mac gone, and powering off terminates
it and deletes its disk. That holds once the machine has booted far enough to
arm its timer. Until `up` has seen the timer, `up` is what ends the machine: it
takes everything down when it fails or is stopped. Killed with SIGKILL, or
with this Mac cut off, in those first minutes, it cannot: run `down`.

`down` ends the machine now, removes the key and the security group and then
runs `left`, which exits 0 only when nothing is left in that region of that
account.

The parent has no IAM role. Only this Mac's address reaches its SSH port. With
--ap, one access point reaches TCP 443 too (docs/hosting.md).
"""
import argparse
import ipaddress
import json
from pathlib import Path
import signal
import subprocess
import sys
import time
import urllib.request

NAME = "garden-hosted-trial"  # of the key and the group, and the tag on everything
STATE = Path(__file__).resolve().parents[2] / "_build/firecracker/parent"
AMI = "resolve:ssm:/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-6.18-arm64"
MINUTES_MAX = 240
CLEANUP_SECONDS = 600  # to try again to end a machine
PARENT_MIB = 2048  # of the machine's RAM that --pool leaves the parent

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
systemctl enable --now garden-deadline.service || {{ shutdown -P now; exit 1; }}
grubby --update-kernel=ALL --args="nitro_enclaves.mempool={pool}M"
touch /var/lib/garden-ready
reboot
"""


class Failure(Exception):
    pass


class Stopped(Exception):
    pass


def say(text):
    """The terminal may be gone, which must not stop a cleanup."""
    try:
        print(text, file=sys.stderr, flush=True)
    except OSError:
        pass


class Aws:
    def __init__(self, args):
        self.base = ["aws", "--profile", args.profile, "--region", args.region, "--output", "json",
                     "--cli-connect-timeout", "10", "--cli-read-timeout", "30"]

    def __call__(self, *words):
        done = subprocess.run([*self.base, *words], capture_output=True, text=True)
        if done.returncode:
            raise Failure(f"aws {' '.join(words[:2])}: {done.stderr.strip()}")
        return json.loads(done.stdout) if done.stdout.strip() else {}

    def insist(self, *words, seconds=60):
        """Again until it works: the network may be away, and EC2 may not know
        yet of what it just made or ended."""
        deadline, told = time.monotonic() + seconds, False
        while True:
            try:
                return self(*words)
            except Failure as error:
                if time.monotonic() > deadline:
                    raise
                if not told and seconds >= CLEANUP_SECONDS:
                    say(f"{error}\nTrying again for up to {seconds} s.")
                    told = True
                time.sleep(3)

    def left(self, seconds=0):
        """Everything this script can have made that still exists. Each
        question is asked again for so many seconds."""
        def list_all(what, tag):
            return self.insist("ec2", f"describe-{what}", "--filters", tag, seconds=seconds)

        tag = f"Name=tag:Name,Values={NAME}"
        found = []
        for reservation in list_all("instances", tag)["Reservations"]:
            found += [("instance", i["InstanceId"]) for i in reservation["Instances"]
                      if i["State"]["Name"] != "terminated"]
        group = f"Name=group-name,Values={NAME}"
        found += [("volume", v["VolumeId"]) for v in list_all("volumes", tag)["Volumes"]]
        found += [("interface", n["NetworkInterfaceId"])
                  for n in list_all("network-interfaces", group)["NetworkInterfaces"]]
        found += [("group", g["GroupId"]) for g in list_all("security-groups", group)["SecurityGroups"]]
        found += [("key", k["KeyPairId"])
                  for k in list_all("key-pairs", f"Name=key-name,Values={NAME}")["KeyPairs"]]
        return found


def up(aws, args):
    if not 10 <= args.minutes <= MINUTES_MAX:
        raise Failure(f"--minutes is 10 to {MINUTES_MAX}")
    if not args.subnet:
        raise Failure("up needs --subnet, one with a route to the internet")
    if found := aws.left():
        raise Failure(f"an earlier parent is not gone: {found}. Run down first.")
    kind = aws("ec2", "describe-instance-types", "--instance-types", args.type)["InstanceTypes"][0]
    if args.pool > kind["MemoryInfo"]["SizeInMiB"] - PARENT_MIB:
        raise Failure(f"--pool {args.pool} leaves an {args.type} less than {PARENT_MIB} MiB")
    vpc = aws("ec2", "describe-subnets", "--subnet-ids", args.subnet)["Subnets"][0]["VpcId"]
    STATE.mkdir(parents=True, exist_ok=True)
    key = STATE / "key"
    for old in (key, key.with_suffix(".pub"), STATE / "known_hosts", STATE / "parent.json"):
        old.unlink(missing_ok=True)
    subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", NAME, "-f", key], check=True)
    mine = urllib.request.urlopen("https://checkip.amazonaws.com", timeout=20).read().decode().strip()
    tags = f"Tags=[{{Key=Name,Value={NAME}}},{{Key=Project,Value=Garden}}]"
    # A second `up` at the same moment fails here, on the key's name, and must
    # not take down what the first one makes.
    aws("ec2", "import-key-pair", "--key-name", NAME, "--public-key-material", f"fileb://{key}.pub",
        "--tag-specifications", f"ResourceType=key-pair,{tags}")
    launching, instance = False, None
    try:
        group = aws("ec2", "create-security-group", "--group-name", NAME, "--description",
                    "SSH to the disposable Garden parent", "--vpc-id", vpc, "--tag-specifications",
                    f"ResourceType=security-group,{tags}")["GroupId"]
        aws("ec2", "authorize-security-group-ingress", "--group-id", group, "--protocol", "tcp", "--port", "22",
            "--cidr", f"{mine}/32")
        if args.ap:
            aws("ec2", "authorize-security-group-ingress", "--group-id", group, "--protocol", "tcp", "--port", "443",
                "--cidr", f"{args.ap}/32")
        launching = True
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
        ssh = ["ssh", "-i", str(key), "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes",
               "-o", f"UserKnownHostsFile={STATE}/known_hosts", "-o", "StrictHostKeyChecking=accept-new",
               "-o", "ConnectTimeout=5", "-o", "ServerAliveInterval=5", f"ec2-user@{about['PublicIpAddress']}"]
        timer = see_timer(ssh)
        ready = time.time()
    except BaseException as error:
        # Nothing stops this part but SIGKILL.
        try:
            ignore_stops()
        except Stopped:
            pass  # it came just now, and the rest are ignored
        say(f"up: {error or type(error).__name__}. Taking everything down.")
        try:
            down(aws, args, instance, launching)
        except Failure as failure:
            raise Failure(f"{failure}\n{instance or 'A machine'} MAY STILL RUN. Run down until it finds nothing.") from None
        raise
    record = {"instance": instance, "type": args.type, "region": args.region, "launched": launched, "ready": ready,
              "minutes": args.minutes, "ssh": ssh}
    (STATE / "parent.json").write_text(json.dumps(record, indent=1) + "\n")
    print(json.dumps(record))
    print(timer)


def see_timer(ssh):
    """Do not leave a machine running that has not shown its own end."""
    check = ("test -e /var/lib/garden-ready && grep -q nitro_enclaves.mempool /proc/cmdline"
             " && test -e /run/systemd/shutdown/scheduled && cat /run/systemd/shutdown/scheduled")
    deadline = time.monotonic() + 420
    error = ""
    while time.monotonic() < deadline:
        try:
            seen = subprocess.run([*ssh, check], capture_output=True, text=True, timeout=30)
            if seen.returncode == 0:
                return seen.stdout.strip()
            error = seen.stderr.strip()
        except subprocess.TimeoutExpired:
            error = "ssh hung"
        time.sleep(5)
    raise Failure(f"the parent never showed its shutdown timer: {error}")


def down(aws, args, instance=None, launching=False):
    machines = {instance} if instance else set()
    # A machine whose launch was cut short may take a moment to be listed. One
    # that is known is ended before anything else is asked.
    deadline = time.monotonic() + (60 if launching else 0)
    while not machines:
        machines = {name for kind, name in aws.left(CLEANUP_SECONDS) if kind == "instance"}
        if time.monotonic() >= deadline:
            break
        time.sleep(5)
    if machines:
        say(f"ending {' '.join(machines)}")
        aws.insist("ec2", "terminate-instances", "--instance-ids", *machines, seconds=CLEANUP_SECONDS)
        deadline = time.monotonic() + 420
        while True:
            told = aws.insist("ec2", "describe-instances", "--instance-ids", *machines, seconds=CLEANUP_SECONDS)
            states = [i["State"]["Name"] for each in told["Reservations"] for i in each["Instances"]]
            if all(state == "terminated" for state in states):
                break
            if time.monotonic() > deadline:
                raise Failure(f"STILL THERE: {machines} {states}. Run down again.")
            time.sleep(5)
    for kind, name in aws.left(CLEANUP_SECONDS):
        if kind == "key":
            aws.insist("ec2", "delete-key-pair", "--key-pair-id", name)
        elif kind == "group":
            aws.insist("ec2", "delete-security-group", "--group-id", name)
    left(aws, args)


def left(aws, args):
    for _ in range(12):  # a deleted volume stays listed for a moment
        found = aws.left(60)
        if not found:
            say(f"nothing left in {args.region} for {args.profile}")
            return
        time.sleep(5)
    raise Failure(f"STILL THERE: {found}. Run down again.")


STOPS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)


def ignore_stops():
    for each in STOPS:
        signal.signal(each, signal.SIG_IGN)


def stop(number, _frame):
    ignore_stops()  # a second one must not end the cleanup that this one starts
    raise Stopped(f"stopped by {signal.Signals(number).name}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("op", choices=("up", "down", "left"))
    parser.add_argument("--profile", required=True)
    parser.add_argument("--region", required=True)
    parser.add_argument("--subnet", help="for up: the public subnet to launch in")
    parser.add_argument("--ap", type=ipaddress.IPv4Address, help="for up: the access point, as the parent sees it")
    parser.add_argument("--type", default="m8g.xlarge")
    parser.add_argument("--minutes", type=int, default=90, help="until the machine ends itself")
    parser.add_argument("--pool", type=int, default=12288, help="MiB of the parent reserved for sandboxes")
    args = parser.parse_args()
    for each in STOPS:
        signal.signal(each, stop)
    try:
        {"up": up, "down": down, "left": left}[args.op](Aws(args), args)
    except (Failure, Stopped) as error:
        say(error)
        sys.exit(1)


if __name__ == "__main__":
    main()
