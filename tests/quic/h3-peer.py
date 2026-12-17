"""A second QUIC stack serves immutable objects to Garden's ordinary HTTP/3 reader."""
import argparse
import asyncio
import fcntl
import hashlib
import ipaddress
import re
import struct
import subprocess
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

from aioquic.asyncio import QuicConnectionProtocol, serve
from aioquic.h3.connection import ErrorCode, H3Connection
from aioquic.h3.events import HeadersReceived
from aioquic.quic.configuration import QuicConfiguration
from aioquic.quic.events import ProtocolNegotiated, StreamDataReceived
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.x509.oid import NameOID


def certificate(name, issuer=None):
    key = ec.generate_private_key(ec.SECP256R1())
    subject = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, name)])
    now = datetime.now(timezone.utc)
    cert = (x509.CertificateBuilder().subject_name(subject)
            .issuer_name(issuer[0].subject if issuer else subject)
            .public_key(key.public_key()).serial_number(x509.random_serial_number())
            .not_valid_before(now - timedelta(minutes=5)).not_valid_after(now + timedelta(days=1))
            .add_extension(x509.BasicConstraints(ca=issuer is None, path_length=None), critical=True))
    if issuer:
        cert = cert.add_extension(x509.SubjectAlternativeName([x509.DNSName(name)]), critical=False)
    return cert.sign(issuer[1] if issuer else key, hashes.SHA256()), key


def path_for(data):
    digest = hashlib.sha256(data).digest()
    n = int.from_bytes(digest, "big")
    name = b""
    while n:
        n, digit = divmod(n, 58)
        name = b"123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"[digit:digit + 1] + name
    return b"/" + b"1" * (len(digest) - len(digest.lstrip(b"\0"))) + name


PAYLOAD = bytes(range(256)) * 128
DESCRIPTOR = b"GRDNBLB1" + struct.pack("<QQQ", len(PAYLOAD), 0, 0) + hashlib.sha256(PAYLOAD).digest()
OBJECTS = {path_for(data): data for data in (DESCRIPTOR, PAYLOAD)}


class Origin(QuicConnectionProtocol):
    def __init__(self, *args, early=False, **kwargs):
        super().__init__(*args, **kwargs)
        self.early = early

    def quic_event_received(self, event):
        if isinstance(event, ProtocolNegotiated):
            self.http = H3Connection(self._quic)
        if not hasattr(self, "http"):
            return
        messages = self.http.handle_event(event)
        if self.early and isinstance(event, StreamDataReceived) and event.stream_id % 4 == 0:
            # The caller forwarded only the HEADERS frame prefix and is waiting
            # for STOP before it writes the field section.
            assert not event.end_stream and not messages
            self.early = False
            self.http.send_headers(event.stream_id, [(b":status", b"200")])
            self.http.send_data(event.stream_id, DESCRIPTOR, end_stream=True)
            self.http.terminate_request(event.stream_id)
            return
        for msg in messages:
            if not isinstance(msg, HeadersReceived):
                continue
            headers = dict(msg.headers)
            data = OBJECTS.get(headers[b":path"])
            if headers[b":method"] != b"GET" or data is None:
                self.http.send_headers(msg.stream_id, [(b":status", b"404")], end_stream=True)
                continue
            self.http.send_headers(msg.stream_id, [(b":status", b"200"), (b"content-length", str(len(data)).encode())])
            if msg.stream_id == 4:
                assert data is PAYLOAD and self.updated
                self.http.send_goaway()
                self.transmit()
                self.response = asyncio.create_task(self.finish_last(msg.stream_id))
            elif data is DESCRIPTOR:
                self.http.send_data(msg.stream_id, data, end_stream=True)
                self.transmit()
                self.response = asyncio.create_task(self.close_after_descriptor())
            else:
                self.http.send_data(msg.stream_id, data[:1024], end_stream=False)
                self.transmit()
                self.response = asyncio.create_task(self.finish_payload(msg.stream_id))

    async def finish_last(self, stream):
        # GOAWAY accepts stream 4 and refuses any subsequent request.
        await self.ping()
        self.http.send_data(stream, PAYLOAD, end_stream=True)
        self.transmit()

    async def close_after_descriptor(self):
        # The response has reached the guest before the connection closes.
        # The caller holds back request FIN until the provider observes CLOSE.
        await self.ping()
        self.close(error_code=ErrorCode.H3_NO_ERROR)

    async def finish_payload(self, stream):
        # Require a peer round trip between the two writes and again under the
        # new keys before releasing FIN. No wall-clock guess about guest speed.
        await self.ping()
        self.request_key_update()
        await self.ping()
        self.updated = True
        self.http.send_data(stream, PAYLOAD[1024:], end_stream=True)
        self.transmit()


def client(work, host, port, ca):
    tree = work / "src"
    tree.mkdir()
    for name in ("prelude.g", "std.g", "std"):
        (tree / name).symlink_to((Path("src") / name).resolve())
    (tree / "h3_client.g").symlink_to(Path("tests/quic/h3_client.g").resolve())
    def array(name, data):
        return f"  var {name} = arr {len(data)} byte\n" + "".join(
            f"  {name}[{i}] = {b}\n" for i, b in enumerate(data))
    (tree / "fixture.g").write_text(
        "fn main startup wchan std.quic.Request = {\n" + array("ip", host.packed) + array("ca", ca.public_bytes(serialization.Encoding.DER)) +
        array("id", hashlib.sha256(DESCRIPTOR).digest()) +
        f'  h3_client.run startup ip "https://garden.test:{port}" ca id\n}}\n')
    subprocess.run(["gmake", "--no-print-directory", "quic-h3-client", f"QUIC_TEST_DIR={work}"], check=True)


async def check(host, mac):
    root = certificate("Garden H3 test root")
    conf = QuicConfiguration(is_client=False, alpn_protocols=["h3"], supported_versions=[1])
    conf.certificate, conf.private_key = certificate("garden.test", root)
    # First fetch exercises an early response; subsequent fetches use the path.
    cases = iter([True])
    def protocol(*args, **kwargs):
        return Origin(*args, early=next(cases, False), **kwargs)

    server = await serve(str(host), 0, configuration=conf, create_protocol=protocol)
    try:
        port = server._transport.get_extra_info("sockname")[1]
        with tempfile.TemporaryDirectory(dir="_build", prefix="quic-h3-") as directory:
            work = Path(directory).resolve().relative_to(Path.cwd())
            client(work, host, port, root[0])
            cmd = ["./run.sh", "incognito=1", "quic=0", "quic_client=1", "mac=" + mac,
                   "_build/apps/quicprovider.g.bin", str(work / "caller.bin")]
            with (work / "guest.log").open("wb") as log:
                guest = await asyncio.create_subprocess_exec(*cmd, stdout=log, stderr=subprocess.STDOUT)
                try:
                    status = await asyncio.wait_for(guest.wait(), timeout=45)
                finally:
                    if guest.returncode is None:
                        guest.kill()
                        await guest.wait()
            console = (work / "guest.log").read_text()
            init = re.search(r"^bedrock: cell (\d+) is init:", console, re.M)
            markers = ["bedrock: all cells exited", "h3_client: verified second GET on the same connection", "h3_client: verified response after STOP during HEADERS write",
                       "h3_client: verified queued response after CLOSE before request FIN", "quicprovider.g.bin,", "h3_client: descriptor and payload verified through FIN",
                       *(f"bedrock: cell {i}: exit 0:" for i in (0, 1, init[1] if init else "missing"))]
            if status or any(marker not in console for marker in markers):
                raise RuntimeError(f"HTTP/3 guest failed\n{console}")
            timings = re.findall(r"h3_client: completion (\d+) us", console)
            if len(timings) != 3:
                raise RuntimeError(f"missing HTTP/3 completion measurements\n{console}")
            print("aioquic: verified response after STOP during HEADERS write, descriptor after CLOSE before request FIN, two GETs across a key update and retirement on GOAWAY")
            print("aioquic: body FIN through critical-stream drain and local close (us):", ", ".join(timings))
    finally:
        server.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--host", required=True, type=ipaddress.IPv4Address)
    parser.add_argument("--mac", help="locally administered unicast MAC for a parallel VM")
    args = parser.parse_args()
    default = b"\x02" + hashlib.sha256(b"Garden HTTP/3 VM\0" + bytes(Path.cwd())).digest()[:5]
    mac = args.mac or default.hex(":")
    if not re.fullmatch(r"(?:[0-9a-fA-F]{2}:){5}[0-9a-fA-F]{2}", mac) or int(mac[:2], 16) & 3 != 2:
        parser.error("expected a locally administered unicast MAC")
    with Path(f"_build/quic-h3-{mac.lower()}.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            parser.error(f"HTTP/3 fixture MAC {mac} is in use")
        asyncio.run(check(args.host, mac))
