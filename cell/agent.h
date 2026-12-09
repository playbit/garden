/* cell/agent.h: the records on the agent port (docs/m6.md 2 and 3): what
 * the Mac's `garden` sends the gateway cell and what the gateway answers.
 * Both ends are ours; host/macos/cli mirrors this file in Swift as vzrun
 * mirrors virtio. A record is a header and size payload bytes. The port is
 * a byte stream, so a record may arrive in pieces, which the gateway
 * reassembles, and a reply is written whole, in order. */
#ifndef CELL_AGENT_H
#define CELL_AGENT_H

#include <stdint.h>

#include "cell/sys.h"

/* The longest record either way: a binary, and the gateway's buffer. A
 * longer one is an ERROR and its payload is skipped. */
#define AGENT_RECORD_MAX 0x100000

struct agent_header {
    uint32_t type; /* AGENT_* */
    uint32_t size; /* payload bytes that follow */
};

/* From the agent. */
#define AGENT_PING  1 /* 8 bytes the agent chose; a PONG carries them back */
#define AGENT_INPUT 2 /* 1 to SYS_INPUT_WRITE_MAX struct sys_input, time_ns 0: INPUT_WRITE of */
                      /* them, answered with DONE carrying its result (docs/m6.md 4) */
#define AGENT_STOP 4  /* a uint32_t, the cell, or a struct agent_target: CELL_STOP of it, */
                      /* answered with DONE */
#define AGENT_CELLS \
    5 /* no payload: INSPECT of the cells, every page (docs/m6.md 6): a CELL per slot, in */
      /* the order of the indices, then DONE with the count */
#define AGENT_CAPS 6 /* a uint32_t, the cell: a CAP per capability of it, then DONE */
#define AGENT_TREE \
    7 /* no payload: the compositor's tree (docs/m6.md 6), a TREE_HEADER, a NODE per */
      /* record, then DONE with the count; SYS_E_INVALID with no compositor, */
      /* SYS_E_FULL when three reads found the compositor writing it */
#define AGENT_HALT   8 /* no payload: the gateway answers DONE and the run ends */
#define AGENT_SPACES 9 /* no payload: a SPACE per space in the store, every page, then DONE */
/* The binary cache (docs/source.md 9, cell/init.h), each asked of init. */
#define AGENT_PUSH 10 /* the binary's bytes: a BINARY with its hash and size, then DONE, */
                      /* 0 stored, 1 held already, or INIT_E_TOOBIG, SYS_E_FULL */
#define AGENT_START \
    11 /* a struct agent_start: STARTED on success, optional SOURCE_ERR on failure, then DONE */
       /* with the cell's index or the negative start error */
#define AGENT_PIN      12 /* a struct agent_pin: DONE */
#define AGENT_UNPIN    13 /* the name, 1 to INIT_PIN_NAME_MAX bytes, no NUL: DONE */
#define AGENT_BINARIES 14 /* no payload: a BINARY per entry, a PINNED per pin, then DONE with */
                          /* the count of binaries */
#define AGENT_COLLECT 15  /* no payload: DONE with the count of entries deleted */
/* The boot space (docs/store.md, "The boot space"), each asked of init. */
#define AGENT_STAGE 16    /* a struct agent_stage: a ROOT, the trial slot as staged, then */
                          /* DONE, 0, or INIT_E_NOBINARY, INIT_E_TOOBIG, SYS_E_INVALID */
#define AGENT_ACTIVATE 17 /* a root's hash, 32 bytes: DONE 0, and the run restarts, which */
                          /* may end it before the DONE goes out; or INIT_E_NOBINARY */
#define AGENT_GOOD 18     /* no payload: DONE, 0, or SYS_E_INVALID when the run was not */
                          /* booted from current */
#define AGENT_ROOTS 19    /* no payload: a ROOT per slot, then DONE with their count */
/* The display's pixels (docs/m6.md 6). A shot is taken whole, in one
 * INSPECT, or from the picture the compositor keeps in the tree object
 * when it draws on a window's surface (cell/scene.h, "The picture"), and
 * kept by the gateway until the next SHOT, whichever connection asks;
 * its rows are asked for after, a record at a time, so that what the
 * port holds waiting stays one record for an agent that reads each DONE
 * before it asks again, as garden does. One that asks and does not read
 * fills the port's buffer, which ends the gateway, as with any reply
 * (apps/gateway.c, flush). */
#define AGENT_SHOT 20 /* a struct agent_rect, zeros for the whole display: the rectangle of */
                      /* the picture, or of the frame presented last, taken and kept: a    */
                      /* SHOT_TAKEN, then DONE with its rows, 0 when nothing was presented  */
                      /* yet; SYS_E_INVALID for a rectangle not within the display or a     */
                      /* picture that is not cell/scene.h's, SYS_E_FULL for a rectangle of  */
                      /* more than AGENT_SHOT_MAX bytes, SYS_E_BUSY for a picture that was  */
                      /* being written, or that does not hold the rectangle and is behind   */
                      /* the tree: ask again                                                */
#define AGENT_ROWS 21 /* a struct agent_rows: those rows of the shot kept, as one PIXELS,   */
                      /* then DONE with their count; SYS_E_INVALID for rows the shot has    */
                      /* not, SYS_E_FULL for more than a record holds. One shot is kept:   */
                      /* vzrun's port, which many clients speak through, answers a ROWS     */
                      /* itself with SYS_E_BUSY when another client's SHOT has replaced    */
                      /* the asker's (host/macos/agentport.swift): take the shot again     */
/* The source graph (docs/source.md 6), asked of the source cell. */
#define AGENT_SOURCE 22 /* a struct source_request and its text's bytes (cell/source.h): */
                        /* SOURCE_OUT, _ERR, _FILE and _BASE records as the operation says */
                        /* them, then DONE with its status, 0, 1, 2 or 3 (lang/graph.h); */
                        /* SYS_E_INVALID for a request that is not one, or no source cell; */
                        /* SYS_E_CLOSED when the source cell ended during the request */
/* Home's threads (docs/home.md 3), asked of the home: the gateway sends the
 * record to the root's home on their Channel unchanged and relays the
 * home's answer, THREAD and THREAD_MESSAGE records, then the home's DONE
 * (apps/gateway.c, "The threads"). An ERROR of AGENT_E_NOHOME when there
 * is no home, or the home ended before its DONE. A home answers a request
 * it cannot, an index that is no thread's say, with DONE SYS_E_INVALID.
 * The port waits for a thread request's DONE or ERROR before it sends
 * another record: bytes from the port while the home has not answered
 * give the request up, with no answer to it, so that a home that does not
 * answer cannot hold the port. An answer is at most
 * AGENT_THREAD_ANSWER_MAX records before its DONE, and for a THREAD_READ
 * at most the max it asked for, a record the gateway drops for its type
 * or size counted with the rest: a home that sends more is cut off with an
 * ERROR of AGENT_E_NOHOME, so that one that sends without end cannot hold
 * the port's client either. A reader of more messages reads on from the
 * sequence number its DONE gave. */
#define AGENT_THREAD_ANSWER_MAX 4096
#define AGENT_THREADS           23 /* no payload: a THREAD per thread, in the order of their */
                                   /* numbers, then DONE with the count */
#define AGENT_THREAD_READ 24       /* a struct agent_thread_read: a THREAD_MESSAGE per message */
                                   /* from first, max at most, then DONE with the sequence */
                                   /* number after the last one sent */
#define AGENT_THREAD_SAY 25        /* a struct agent_thread_say, then the text: a message added */
                                   /* to the thread, DONE with its sequence number */
#define AGENT_THREAD_SET 26        /* a struct agent_thread_set, then the text: the thread's name */
                                   /* or summary, the agent, a thread's activity, DONE 0 */
/* Home's Run (docs/home.md 7): a program of the source graph built on the
 * Mac, which has the compiler, and started as the compositor's client. The
 * home asks the gateway with RUN; the gateway passes it to the port, unasked,
 * as RUN_ASKED with an id, and answers the home at once; the Mac's agent
 * service (host/macos/cli/agent.swift) builds, pushes and starts the program
 * through the port as any agent does, and says what became of it with RAN,
 * which the gateway tells the home, unasked, as RUN_OUTCOME. On the Mac,
 * vzrun's bridge (host/macos/agentport.swift) gives RUN_ASKED to the client
 * that said RUNNER, and with none answers it itself with a RAN of
 * AGENT_RAN_NOSERVICE, and with AGENT_RAN_FAILED when the runner leaves
 * before it answered. One run is out at a time: the gateway refuses a RUN
 * while the one before has had no RAN. */
#define AGENT_RUN 27 /* from the home: a struct agent_run, its id 0: DONE with the id the */
                     /* gateway gave it, SYS_E_INVALID with no agent port, or SYS_E_FULL */
                     /* while the run given before has had no RAN: one is out at a time; */
                     /* from the port, an ERROR of AGENT_E_TYPE */
#define AGENT_RAN                                                                   \
    28 /* from the port: a struct agent_ran, then its text, 0 to AGENT_RAN_TEXT_MAX \
        */
       /* bytes: told to the home, DONE 0; from the home, an ERROR of AGENT_E_HOME */
#define AGENT_RUNNER                                                            \
    29 /* no payload, from a client of vzrun's bridge, which answers it and the \
        */
       /* gateway never sees it: RUN_ASKED goes to this connection from now on; */
       /* DONE 0, or SYS_E_BUSY while another connection is the runner */
/* Pausing a cell (cell/sys.h, "Pausing a cell"), asked of init as STOP is, from
 * the port and from the home. */
#define AGENT_PAUSE 30  /* a uint32_t, the cell, or a struct agent_target: INIT_PAUSE of it */
                        /* (cell/init.h), answered with DONE: 0 paused, 1 paused already,  */
                        /* INIT_E_ROLE for a role of the root or init, SYS_E_INVALID for a */
                        /* slot not running or a cell not of the target's incarnation      */
#define AGENT_RESUME 31 /* the same: INIT_RESUME of it, DONE the same, 1 when it was not */
                        /* paused */

/* Operator port only. The payload is an inactive data label, 1..SYS_BOOT_PATH_MAX-1 bytes. */
#define AGENT_RETIRE 32

/* Operator port only. One provisioning message to AP on an apsetup=1 boot. */
#define AGENT_AP_SETUP 33
/* A test AP receives this envelope intact, followed by its private command bytes. */
#define AGENT_AP_OPAQUE 255
/* Select the boot's public AP profile before depositing an enrollment key.
 * The payload is the setup record without enrollment. AP receives an empty probe.
 * A different selected profile requires restarting the instance. */
#define AGENT_AP_SELECT  34
#define AGENT_AP_RESTART (-200)

/* A file of the Mac's into the instance's filesystem, sys.fs on a line or
 * root with fs= (docs/m6.md 3, "Files"): the port's alone, a home's refused
 * as any record it may not send (apps/gateway.c, home_may). One put at a
 * time: an OPEN, the file's bytes in order as WRITEs, then a CLOSE. The
 * gateway writes through a session of its own on the filesystem's root
 * (cell/sys.h, SYS_BOOT_FS), which an OPEN attaches and the put's end
 * drops; a refused request ends the put, its draft discarded, and so does
 * an OPEN while a put is open. A DONE's result is 0, a std.fs Status above
 * 0 (src/std/fs.g: 2 Invalid, 4 Full, 9 Occupied...) or a negative
 * SYS_E_*: SYS_E_INVALID with no fs= or no put open, SYS_E_CLOSED when
 * sys.fs ended in the request. */
#define AGENT_FS_OPEN 35       /* the path, 1 to AGENT_FS_PATH_MAX bytes: a new file there, */
                               /* WRITE|EXCLUSIVE, its missing directories made: DONE */
#define AGENT_FS_WRITE 36      /* 1 to AGENT_RECORD_MAX bytes, the file's next: DONE */
#define AGENT_FS_CLOSE 37      /* no payload: the file sealed SYNC|TIMELESS, both its times zero, */
                               /* so that its Blob ID depends on its bytes alone: FS_SEALED, */
                               /* then DONE; sys.fs hashes the whole file first */
#define AGENT_FS_PATH_MAX 2048 /* std.fs.PART: a path in one of std.fs's frames */

/* The cell a STOP, a PAUSE or a RESUME acts on as a record showed it: its
 * index and its incarnation, the CELL's (struct sys_inspect_cell), so that
 * a cell that started in the slot since is refused, SYS_E_INVALID. The
 * payload of a uint32_t alone is the slot, whichever cell runs there: what
 * a person at a shell names. */
struct agent_target {
    uint32_t cell;
    uint32_t reserved;    /* 0 */
    uint64_t incarnation; /* 0 for any, as the uint32_t's */
};

/* From the gateway. */
#define AGENT_PONG        101 /* the ping's 8 bytes */
#define AGENT_CELL        102 /* a struct sys_inspect_cell */
#define AGENT_CAP         103 /* a struct sys_inspect_cap */
#define AGENT_TREE_HEADER 104 /* a struct scene_tree_header (cell/scene.h) */
#define AGENT_NODE        105 /* a struct scene_tree_node */
#define AGENT_EXITED      106 /* a struct agent_exited, unasked: a cell ended (docs/m6.md 5) */
#define AGENT_DONE        107 /* a struct agent_done: a request is done */
#define AGENT_ERROR       108 /* a struct agent_error: a request was not taken */
#define AGENT_SPACE       109 /* a struct sys_inspect_space */
#define AGENT_BINARY      110 /* a struct agent_binary */
#define AGENT_PINNED      111 /* a struct agent_pin */
#define AGENT_ROOT        112 /* a struct agent_root */
#define AGENT_SHOT_TAKEN  113 /* a struct agent_shot */
#define AGENT_PIXELS      114 /* tightly packed rows in the pixel format of SHOT_TAKEN */
#define AGENT_SOURCE_OUT  115 /* bytes a source operation said as its output */
#define AGENT_SOURCE_ERR  116 /* bytes it said as what is wrong: diagnostics, refusals */
#define AGENT_SOURCE_FILE 117 /* an export's file: a struct source_file, the path, the bytes; */
                              /* a file longer than a record holds comes in several, in order */
/* Mirror base commit (32 bytes). Build-source exports append the immutable tree (32 bytes). */
#define AGENT_SOURCE_BASE 118

/* Home's threads, from the home through the gateway. */
#define AGENT_THREAD         119 /* a struct agent_thread */
#define AGENT_THREAD_MESSAGE 120 /* a struct agent_thread_message, then its text */

/* What the gateway tells the home unasked, between the answers to its
 * requests and never inside one (apps/gateway.c, "The home"): a record
 * the home never asks for and never answers, so that it asks again for
 * what it shows. An event finds no room when what the home was sent
 * before is not all taken: it is owed and sent once it is, and two of a
 * kind owed are one. The port never gets them. */
#define AGENT_CELLS_CHANGED 121  /* no payload: a cell started, paused or resumed through */
                                 /* the gateway, or one that init started ended (its */
                                 /* EXITED): ask for the cells */
#define AGENT_SOURCE_CHANGED 122 /* a struct agent_source_changed: a source operation from */
                                 /* the port wrote the graph and ended with status 0 or 3 */
#define AGENT_STARTED       126  /* struct agent_target: START returned this exact cell */
#define AGENT_SHARE_CHANGED 125  /* no payload: re-read the active source sharing status */
#define AGENT_RUN_OUTCOME   124  /* a RAN as the port sent it, struct agent_ran and its text: */
                                 /* what became of the run of that id; one owed at most, the */
                                 /* latest */

/* What an FS_CLOSE published, before its DONE. */
#define AGENT_FS_SEALED 127 /* a struct agent_fs_sealed */

struct agent_fs_sealed {
    int64_t file;           /* its File ID */
    uint8_t blob[32];       /* its Blob ID: the SHA-256 of the descriptor */
    uint8_t descriptor[64]; /* GRDNBLB1, the length, created 0, modified 0, the payload's */
                            /* SHA-256 (docs/store.md, "descriptor v1") */
};
_Static_assert(sizeof(struct agent_fs_sealed) == 104, "an FS_SEALED is 104 bytes");

/* What the gateway sends the port unasked beside EXITED: a RUN of the
 * home's, its id set (above, AGENT_RUN). */
#define AGENT_RUN_ASKED 123 /* a struct agent_run */

/* Not the gateway's: vzrun's own record to a client of its agent port
 * whose request waits for its turn behind another client's, a u32 of the
 * milliseconds waited, sent each second (host/macos/agentport.swift,
 * which defines it for the Mac's side, as host/macos/cli/port.swift does
 * for a client). It is named here so that no record of the gateway's is
 * ever given its number. */
#define AGENT_WAITING 200

/* A run: the program as lang names it, "tests.clicker.main", and where,
 * a ref or a session of the source graph, each NUL-terminated. */
struct agent_run {
    uint32_t id; /* the gateway's, from 1; 0 in the home's RUN */
    uint32_t reserved;
    char     program[128];
    char     where[72];
};

/* What became of a run, its text after it. */
struct agent_ran {
    uint32_t id;       /* the RUN_ASKED's */
    uint32_t status;   /* AGENT_RAN_* */
    uint32_t cell;     /* the cell started, for AGENT_RAN_STARTED */
    uint32_t reserved; /* 0 */
};
#define AGENT_RAN_STARTED 0 /* the cell runs; the text is the start's line */
#define AGENT_RAN_FAILED \
    1 /* the text is why: the build's lines, or the push's or the start's refusal */
#define AGENT_RAN_NOSERVICE 2 /* no agent service on the Mac runs programs: vzrun's answer */

/* A RAN's text at most: what one message to the home holds beside the
 * record's header and the struct. */
#define AGENT_RAN_TEXT_MAX \
    (SYS_MSG_MAX - (uint32_t)sizeof(struct agent_header) - (uint32_t)sizeof(struct agent_ran))

/* The ref or the session a source operation wrote: a MERGE's ref, an
 * OPEN's new session, the session of the rest (cell/source.h); empty for
 * a COMMIT, which writes the ref its session was on, and when two owed
 * named two, for "read again what you show". */
struct agent_source_changed {
    char where[72]; /* NUL-terminated, a name of 1 to 64 bytes, or empty */
};

/* The same 4 Mi pixels at either depth, including a 2560 by 1600 display. */
#define AGENT_SHOT_PIXELS_MAX 0x400000
#define AGENT_SHOT_MAX        (8 * AGENT_SHOT_PIXELS_MAX)
#define AGENT_SHOT_XRGB8888   1
#define AGENT_SHOT_RGBA16F    2 /* associated alpha, linear extended Display P3 */

struct agent_rect {
    uint16_t x, y, w, h; /* in the display's pixels */
};

struct agent_shot {
    struct sys_inspect_display display; /* its mode, and the frame the shot is of */
    struct agent_rect          rect;    /* the rectangle taken: the request's, or the display */
    uint64_t latest; /* the frame the desktop is at: the tree's, 0 while it is written, for */
                     /* a picture, which is behind while that is later, and is of an */
                     /* effect's frame since while it is earlier; for the Display's */
                     /* frame, that frame */
    uint32_t format; /* AGENT_SHOT_* pixel format, also used by ROWS */
    uint32_t reserved;
};

struct agent_rows {
    uint32_t first; /* from the shot's top */
    uint32_t rows;
};

struct agent_start {
    uint8_t  hash[32];
    uint32_t flags;                /* cell and service flags accepted by INIT_START */
    uint32_t ram_mib;              /* its slot's share of memory in MiB, for the cell and */
                                   /* the cells spawned under it, their RAM, their Memory */
                                   /* objects and their capability tables; 0 for the */
                                   /* default, an eighth of the machine (cell/sys.h, */
                                   /* struct sys_cell_start) */
    char label[SYS_BOOT_PATH_MAX]; /* the cell's name, its heap's and default store's */
                                   /* too; NUL-terminated, no '#' */
};

struct agent_pin {
    uint8_t hash[32];
    char    name[248]; /* 1 to 240 bytes, NUL-terminated */
};

struct agent_binary {
    uint8_t  hash[32];
    uint64_t size;  /* the binary's bytes */
    uint32_t pins;  /* pins naming it; 0 in a PUSH's answer */
    uint32_t cells; /* cells running that init started from it; 0 in a PUSH's answer */
};

struct agent_stage {
    uint8_t sv[32];                  /* the sv binary's hash */
    uint8_t init[32];                /* init's binary's hash */
    char    line[SYS_BOOT_LINE_MAX]; /* the root's line (cell/init.h), NUL-terminated */
};

/* A slot of the boot space without its binaries. */
struct agent_root {
    uint32_t             slot;   /* SYS_BOOT_SLOT_* */
    uint32_t             booted; /* 1: this run was booted from it */
    struct sys_boot_slot header; /* as the slot holds it */
};

struct agent_exited {
    uint32_t cell;
    uint32_t flags; /* AGENT_EXITED_* */
    int64_t  code;  /* its exit code, or SYS_EXIT_STOPPED, SYS_EXIT_FAULTED */
    char     name[SYS_BOOT_PATH_MAX];
    uint64_t incarnation; /* full for a cell init started, zero for a spawned cell */
};
_Static_assert(sizeof(struct agent_exited) == 256, "one agent exit record");
#define AGENT_EXITED_FAULT 1 /* a fault record ended it; code is SYS_EXIT_FAULTED */
#define AGENT_EXITED_START 2 /* it ended in its start, before it rang STARTED */

struct agent_done {
    uint32_t type;     /* the request's */
    uint32_t reserved; /* 0 */
    int64_t  result;   /* sv's result of the operation the request became, 0 when none */
};

struct agent_error {
    struct agent_header request; /* the header as it came */
    uint32_t            reason;  /* AGENT_E_* */
    uint32_t            reserved;
};

#define AGENT_E_TYPE 1 /* a type the gateway does not know */
#define AGENT_E_SIZE 2 /* a payload longer than AGENT_RECORD_MAX, or not the type's size */
#define AGENT_E_HOME 3 /* a request the gateway serves the agent port and not a home */
                       /* (apps/gateway.c, "The home"); the port never gets it */

/* A thread request the gateway cannot relay (apps/gateway.c, "The threads"). */
#define AGENT_E_NOHOME 4 /* no home on a Channel to answer it, or the home ended, or it */
                         /* asked more than the gateway holds, before its DONE */
/* vzrun's, never the gateway's: the request's answer did not come in the
 * time the bridge gives a turn (host/macos/agentport.swift), and it was
 * given up; the request's header has its type and size 0. */
#define AGENT_E_LATE 5
/* vzrun's: the guest closed its stream before the request's final reply.
 * The header carries the request type and size 0, as for AGENT_E_LATE. */
#define AGENT_E_CLOSED 6

/* A thread of Home's (docs/home.md 3): its number is its index in Home's
 * table, 0 main and 1 stable, which are branches and not conversations.
 * Its texts are NUL-terminated in their fields. */
struct agent_thread {
    uint32_t number;
    uint32_t state;    /* AGENT_THREAD_* */
    uint32_t messages; /* its messages' count */
    uint32_t waiting;  /* the person's messages after the last of an agent's: no agent */
                       /* has answered them yet */
    char name[64];
    char summary[256];
    char ref[64];     /* the source graph's ref it names (docs/source.md) */
    char session[64]; /* the session its work goes into before a commit, which Home reads */
                      /* while it is open: "thread-<n>-work"; empty for main and stable */
    char origin[64];  /* the ref it was started from, which its ref is branched from: */
                      /* "main" or "stable"; empty for main and stable themselves */
};
#define AGENT_THREAD_BRANCH    1 /* main or stable */
#define AGENT_THREAD_OPEN      2
#define AGENT_THREAD_LANDED    3 /* merged into main */
#define AGENT_THREAD_DISCARDED 4

/* Who wrote a message. */
#define AGENT_WHO_PERSON 1 /* the person, in Home's composer */
#define AGENT_WHO_AGENT  2 /* an agent, through THREAD_SAY */
#define AGENT_WHO_NOTE   3 /* a note of Home's, or one an agent adds through THREAD_SAY */
#define AGENT_WHO_CARD   4 /* an action card: an action an agent asks the person to allow */

struct agent_thread_read {
    uint32_t thread;
    uint32_t first;    /* the sequence number of the first message wanted, from 0 */
    uint32_t max;      /* how many at most */
    uint32_t reserved; /* 0 */
};

/* A message, its text after it: 1 to AGENT_THREAD_TEXT_MAX bytes. */
struct agent_thread_message {
    uint32_t thread;
    uint32_t sequence;   /* its place in the thread, from 0 */
    uint32_t who;        /* AGENT_WHO_* */
    uint32_t reserved;   /* 0 */
    char     author[32]; /* NUL-terminated: the agent's or the person's name */
};

/* A message to add, its text after it, 1 to AGENT_THREAD_TEXT_MAX bytes: who
 * is AGENT_WHO_AGENT or AGENT_WHO_NOTE, which the home checks. */
struct agent_thread_say {
    uint32_t thread;
    uint32_t who;
    char     author[32]; /* NUL-terminated, 1 to 31 bytes: "Claude" */
};

/* A thread's name, 1 to 63 bytes, or its summary, 1 to 255, after it; or
 * the agents' state, which Home shows and does not keep (docs/home.md 3):
 * the agent that answers the instance's threads, 1 to 31 bytes, its
 * thread 0, or what the agent is doing in a thread now, 1 to 127 bytes,
 * and either empty for none: no agent answers, or it stopped. */
struct agent_thread_set {
    uint32_t thread;
    uint32_t which; /* AGENT_THREAD_NAME, _SUMMARY, _AGENT or _ACTIVITY */
};
#define AGENT_THREAD_NAME     1
#define AGENT_THREAD_SUMMARY  2
#define AGENT_THREAD_AGENT    3
#define AGENT_THREAD_ACTIVITY 4

/* A text of a thread, whichever way it goes, at most what one message of
 * the home's Channel holds beside a THREAD_MESSAGE's header and fields,
 * the largest of the three records that carry one: the home sends a
 * record a message (src/std/gateway.g, THREAD_TEXT_MAX). */
#define AGENT_THREAD_TEXT_MAX                            \
    (SYS_MSG_MAX - (uint32_t)sizeof(struct agent_header) \
     - (uint32_t)sizeof(struct agent_thread_message))

_Static_assert(sizeof(struct agent_start) == 272, "a START is 272 bytes");
_Static_assert(
    sizeof(struct agent_target) == 16, "a STOP's, a PAUSE's and a RESUME's target is 16 bytes");
_Static_assert(sizeof(struct agent_pin) == 280, "a pin is 280 bytes");
_Static_assert(sizeof(struct agent_binary) == 48, "a BINARY is 48 bytes");
_Static_assert(sizeof(struct agent_stage) == 1088, "a STAGE is 1,088 bytes");
_Static_assert(sizeof(struct agent_root) == 1288, "a ROOT is 1,288 bytes");
_Static_assert(sizeof(struct agent_shot) == 56, "a SHOT_TAKEN is 56 bytes");
_Static_assert(sizeof(struct agent_thread) == 528, "a THREAD is 528 bytes");
_Static_assert(sizeof(struct agent_thread_read) == 16, "a THREAD_READ is 16 bytes");
_Static_assert(
    sizeof(struct agent_thread_message) == 48, "a THREAD_MESSAGE is 48 bytes and its text");
_Static_assert(sizeof(struct agent_thread_say) == 40, "a THREAD_SAY is 40 bytes and its text");
_Static_assert(sizeof(struct agent_thread_set) == 8, "a THREAD_SET is 8 bytes and its text");
_Static_assert(AGENT_THREAD_TEXT_MAX == 3944, "a thread's text is at most 3,944 bytes");
_Static_assert(sizeof(struct agent_source_changed) == 72, "a SOURCE_CHANGED is 72 bytes");
_Static_assert(sizeof(struct agent_run) == 208, "a RUN is 208 bytes");
_Static_assert(sizeof(struct agent_ran) == 16, "a RAN is 16 bytes and its text");
_Static_assert(AGENT_RAN_TEXT_MAX == 3976, "a RAN's text is at most 3,976 bytes");
_Static_assert(
    sizeof(struct agent_thread_say) <= sizeof(struct agent_thread_message)
        && sizeof(struct agent_thread_set) <= sizeof(struct agent_thread_message),
    "a SAY's and a SET's text fit a message where a THREAD_MESSAGE's does");

#endif /* CELL_AGENT_H */
