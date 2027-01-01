"""The records of playbit.host/1 (docs/hosting.md), little endian.

A record is cell/agent.h's: u32 type, u32 size, then size bytes. The client
sends one request and reads its answer up to DONE before the next. Text is
padded with NUL. Times are wall clock milliseconds since 1970.
"""
import struct

ACQUIRE, LIST, INSPECT, RELEASE, LAUNCH, OUTCOME, CONNECT = range(1, 8)
ALLOCATION, LAUNCHED, OUTPUT, DONE = 101, 102, 103, 104

# What the client sends, by type.
REQUESTS = {
    ACQUIRE: struct.Struct("<16s16s16sII"),   # request, size, system, seconds, 0
    LIST: struct.Struct("<"),
    INSPECT: struct.Struct("<16s"),           # allocation
    RELEASE: struct.Struct("<16s"),           # allocation
    LAUNCH: struct.Struct("<16s16s16s272s"),  # allocation, boot, request, struct agent_start
    OUTCOME: struct.Struct("<16s16s"),        # allocation, request
    CONNECT: struct.Struct("<16s16sII"),      # allocation, boot, AGENT or PEER, 0
}
AGENT, PEER = 1, 2  # the port CONNECT asks for

# id, boot, request, size, system, state, reason, vCPUs, STOPS_IDLE or 0, bytes of RAM,
# created, ready, deadline, ended, vCPU-milliseconds, byte-seconds
ALLOCATION_RECORD = struct.Struct("<16s16s16s16s16sIIIIQQQQQQQ")
# allocation, boot, request, state, evidence, cell, 0, incarnation, code, flags, accepted, ended
LAUNCHED_RECORD = struct.Struct("<16s16s16sIIIIQqQQQ")
DONE_RECORD = struct.Struct("<Ii")  # the request's type and its result

# An allocation's state, and why it stopped serving.
BOOTING, READY, STOPPING, ENDED = 1, 2, 3, 4
RELEASED, EXPIRED, FAILED, GUEST, LOST, IDLE = 1, 2, 3, 4, 5, 6
STOPS_IDLE = 1  # it stops by itself some time after its last work

# A launch's state. WAITING and NEVER were not sent to the guest.
WAITING, PENDING, COMPLETED, REFUSED, UNKNOWN, NEVER = 1, 2, 3, 4, 5, 6
WATCHED, INSPECTED = 1, 2  # what the end is known from

# A DONE's result. All but OK mean that this request had no effect.
OK, E_MALFORMED, E_NONE, E_CHANGED, E_BUSY, E_LIMIT, E_REFUSED, E_STALE, E_ENDED, E_SPENT, E_BOOTING = range(11)


def record(kind, payload=b""):
    return struct.pack("<II", kind, len(payload)) + payload


def text(field):
    return field.rstrip(b"\0").decode("ascii", "replace")
