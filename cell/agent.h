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
#define AGENT_CELLS                                                                                \
    5 /* no payload: INSTANCE_INSPECT of the cells, every page (docs/m6.md 6): a CELL per slot, in \
       */
      /* the order of the indices, then DONE with the count */
#define AGENT_CAPS 6 /* a uint32_t, the cell: a CAP per capability of it, then DONE */
#define AGENT_TREE \
    7 /* no payload: the compositor's tree (docs/m6.md 6), a TREE_HEADER, a NODE per */
      /* record, then DONE with the count; SYS_E_INVALID with no compositor, */
      /* SYS_E_FULL when three reads found the compositor writing it */
#define AGENT_HALT   8 /* no payload: the gateway answers DONE and the run ends */
#define AGENT_SPACES 9 /* no payload: a SPACE per space in the store, every page, then DONE */
/* The binary cache (docs/source.md 9, cell/init.h), each asked of init. */
#define AGENT_PUSH 10 /* a piece of a binary, a struct agent_push and the piece's bytes, the */
                      /* pieces in order from offset 0: DONE with AGENT_PUSH_MORE for a piece */
                      /* that is not the last; for the last a BINARY with the binary's hash */
                      /* and size, then DONE, 0 stored, 1 held already. Or DONE with */
                      /* SYS_E_INVALID for a piece out of order, INIT_E_TOOBIG, SYS_E_FULL */
/* A struct agent_start, optionally with zero hash and a source_request
 * (BUILD, LINK, optionally BUILD_PINNED) appended. The gateway links and starts in one turn.
 * SOURCE_OUT with the linked hash, STARTED on success, optional SOURCE_ERR,
 * then DONE with the cell's index or the negative start error. SOURCE_ERR
 * after STARTED says that the program could not be saved whole, and without
 * STARTED why the start failed. */
#define AGENT_START       11
#define AGENT_START_WATCH 64 /* reserve one COMPLETED after STARTED and DONE */
#define AGENT_FORGET      39 /* runner only: agent_target, relinquish a wait without stopping */
#define AGENT_PIN         12 /* a struct agent_pin: DONE */
#define AGENT_UNPIN       13 /* the name, 1 to INIT_PIN_NAME_MAX bytes, no NUL: DONE */
#define AGENT_BINARIES    14 /* no payload: a BINARY per entry, a PINNED per pin, then DONE with */
                             /* the count of binaries */
#define AGENT_COLLECT 15     /* no payload: DONE with the count of entries deleted */
/* The boot space (docs/store.md, "The boot space"), each asked of init. */
#define AGENT_STAGE 16    /* a struct agent_stage: a ROOT, the trial slot as staged, then */
                          /* DONE, 0, or INIT_E_NOBINARY, INIT_E_TOOBIG, SYS_E_INVALID */
#define AGENT_ACTIVATE 17 /* a root's hash, 32 bytes: DONE 0, and the run restarts, which */
                          /* may end it before the DONE goes out; or INIT_E_NOBINARY */
/* A trailing uint32_t INIT_ACTIVATE_ACK requests DONE on commit. The requesting client
 * reads DONE and sends an empty ACTIVATE on the same connection to request restart. */
#define AGENT_GOOD 18 /* no payload: DONE, 0, or SYS_E_INVALID when the run was not */
                      /* booted from current, or SYS_E_BUSY after committing a replacement */
#define AGENT_ROOTS \
    19 /* no payload: a ROOT per slot, INSTALLATION, then DONE with the slot count */
/* Capture one frame from the Display or the compositor picture (docs/m6.md 6).
 * SHOT_TAKEN describes it, then PIXELS records carry consecutive whole rows
 * from top to bottom, each at most AGENT_RECORD_MAX. DONE counts the rows. */
#define AGENT_SHOT 20 /* a struct agent_rect, zeros for the whole display. Zero rows before */
                      /* presentation, SYS_E_INVALID for an invalid rectangle or picture,  */
                      /* SYS_E_FULL past AGENT_SHOT_PIXELS_MAX, SYS_E_BUSY while writing   */
                      /* or if a stale picture does not yet contain the rectangle.         */
/* The source graph (docs/source.md 6), asked of the source cell. */
#define AGENT_SOURCE 22 /* a struct source_request and its text's bytes (cell/source.h): */
                        /* SOURCE_OUT, _ERR, _FILE and _BASE records as the operation says */
                        /* them, then DONE with its status, 0, 1, 2 or 3 (lang/graph.h); */
                        /* SYS_E_INVALID for a request that is not one, or no source cell; */
                        /* SYS_E_CLOSED when the source cell ended during the request */
/* Home's threads (docs/home.md 3), asked of the home: the gateway sends the
 * record to the root's home on their Channel unchanged and relays the
 * home's answer, THREAD, THREAD_MESSAGE, THREAD_FILE and THREAD_TEST
 * records, then its DONE (src/sys/gateway/home.g). An ERROR of AGENT_E_NOHOME when there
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
                                   /* number after the last one sent, or -1 for a */
                                   /* project's conversation where agents are not allowed */
#define AGENT_THREAD_SAY 25        /* a struct agent_thread_say, then the text: a message added */
                                   /* to the thread, DONE with its sequence number */
#define AGENT_THREAD_SET 26        /* a struct agent_thread_set, then the text: the thread's name */
                                   /* or summary, the agent, a thread's activity, DONE 0 */
#define AGENT_THREAD_FILES \
    40 /* a struct agent_thread_files, the path, a SAVE's bytes: the files of the branch a */
       /* project's conversation belongs to. THREAD_FILE records, then DONE with a count or a */
       /* size, SYS_E_INVALID or AGENT_FILES_* */
/* A struct agent_thread_tests, the program's name, a REVIEW's message: tests
 * of that branch. THREAD_TEST records, then DONE with a run's number or a
 * count, SYS_E_INVALID, AGENT_FILES_* or AGENT_TESTS_*. */
#define AGENT_THREAD_TESTS 41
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

/* G root source hash (32 bytes). On a live system append the SHA-256 of
 * installation identity, that hash, current and trial headers. Trial ROOT then DONE. */
#define AGENT_STAGE_SOURCE 35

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

/* Operator only. Trial binding and review digest (INIT_CHOOSE).
 * DONE 0 after commit. No restart or receipt. */
#define AGENT_CHOOSE 37

/* Home Channel only: propose one commit (32 bytes) for local review.
 * INSTALLATION reports the store identity (16 bytes) and the proposed
 * commit, zero when absent. Neither grants permission to stage or choose. */
#define AGENT_PROPOSE      38
#define AGENT_INSTALLATION 128

#define AGENT_LOG 36 /* agent_target, exact incarnation: LOG_DATA snapshot then DONE */

/* From the gateway. */
#define AGENT_LOG_DATA    127 /* sys_log_header then chronological sys_log_chunks, may be split */
#define AGENT_PONG        101 /* the ping's 8 bytes */
#define AGENT_CELL        102 /* a struct sys_inspect_cell */
#define AGENT_CAP         103 /* a struct sys_inspect_cap */
#define AGENT_TREE_HEADER 104 /* std.scene.host.TreeHeader */
#define AGENT_NODE        105 /* std.scene.store.TreeNode */
#define AGENT_COMPLETED   129 /* struct agent_completed, only to the watching connection */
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
/* A struct agent_thread_file, then a LIST's name or a READ's bytes. */
#define AGENT_THREAD_FILE 130
/* A struct agent_thread_test, the program's name, paths and its text. */
#define AGENT_THREAD_TEST 131

/* What the gateway tells the home unasked, between the answers to its
 * requests and never inside one (src/sys/gateway/home.g): a record
 * the home never asks for and never answers, so that it asks again for
 * what it shows. An event finds no room when what the home was sent
 * before is not all taken: it is owed and sent once it is, and two of a
 * kind owed are one. The port never gets them. */
#define AGENT_CELLS_CHANGED  121 /* no payload: Home's live CELLS scan may be stale */
#define AGENT_SOURCE_CHANGED 122 /* a struct agent_source_changed: a source operation from */
                                 /* the port wrote the graph and ended with status 0 or 3 */
#define AGENT_STARTED       126  /* struct agent_target: START returned this exact cell */
#define AGENT_SHARE_CHANGED 125  /* no payload: re-read the active source sharing status */
/* The gateway sends an empty WAITING while Home holds a service turn.
 * vzrun reports waiting behind Home or another client to the affected
 * client as a u32 of milliseconds waited on the Mac. */
#define AGENT_WAITING 200

/* The ref or the session a source operation wrote: a MERGE's ref, an
 * OPEN's new session, the session of the rest (cell/source.h); empty for
 * a COMMIT, which writes the ref its session was on, and when two owed
 * named two, for "read again what you show". */
struct agent_source_changed {
    char where[72]; /* NUL-terminated, a name of 1 to 64 bytes, or empty */
};

/* The same 4 Mi pixels at either depth, including a 2560 by 1600 display. */
#define AGENT_SHOT_PIXELS_MAX 0x400000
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
    uint32_t format; /* AGENT_SHOT_* pixel format */
    uint32_t reserved;
};

struct agent_start {
    uint8_t  hash[32];
    uint32_t flags;                /* cell and service flags accepted by INIT_START */
    uint32_t ram_mib;              /* its slot's share of memory in MiB, for the cell and */
                                   /* the cells spawned under it, their RAM, their Memory */
                                   /* objects and their capability tables; 0 for */
                                   /* init's, a half of the machine (apps/init.c, */
                                   /* START_SHARE_PART) */
    char label[SYS_BOOT_PATH_MAX]; /* the cell's name, its heap's and default store's */
                                   /* too; NUL-terminated, no '#' */
};

struct agent_pin {
    uint8_t hash[32];
    char    name[248]; /* 1 to 240 bytes, NUL-terminated */
};

/* A PUSH's piece: a binary longer than a record holds comes in several,
 * each a record of AGENT_RECORD_MAX bytes at most. */
struct agent_push {
    uint64_t total;  /* the binary's bytes, the same in every piece of it */
    uint64_t offset; /* of this piece's first byte: 0 begins a binary */
};
#define AGENT_PUSH_MORE 2 /* a PUSH's DONE for a piece taken that is not the binary's last */

struct agent_binary {
    uint8_t  hash[32];
    uint64_t size;  /* the binary's bytes */
    uint32_t pins;  /* pins naming it; 0 in a PUSH's answer */
    uint32_t cells; /* cells running that init started from it; 0 in a PUSH's answer */
};

struct agent_stage {
    uint8_t bedrock[32];             /* the Bedrock binary's hash */
    uint8_t init[32];                /* init's binary's hash */
    char    line[SYS_BOOT_LINE_MAX]; /* the root's line (cell/init.h), NUL-terminated */
};

/* A slot of the boot space without its binaries. */
struct agent_root {
    uint32_t             slot;   /* SYS_BOOT_SLOT_* */
    uint32_t             booted; /* 1: holds the running build */
    struct sys_boot_slot header; /* as the slot holds it */
};

struct agent_completed {
    struct agent_target target;
    struct sys_ended    end;
};
_Static_assert(sizeof(struct agent_completed) == 32, "one watched launch result");

struct agent_done {
    uint32_t type;     /* the request's */
    uint32_t reserved; /* 0 */
    int64_t  result;   /* Bedrock's result of the operation the request became, 0 when none */
};

struct agent_error {
    struct agent_header request; /* the header as it came */
    uint32_t            reason;  /* AGENT_E_* */
    uint32_t            reserved;
};

#define AGENT_E_TYPE 1 /* a type the gateway does not know */
#define AGENT_E_SIZE 2 /* a payload longer than AGENT_RECORD_MAX, or not the type's size */
#define AGENT_E_HOME 3 /* a request the gateway serves the agent port and not a home */
                       /* (src/sys/gateway/home.g); the port never gets it */

/* A thread request the gateway cannot relay (src/sys/gateway/home.g). */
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
    uint32_t waiting;  /* the person's messages after the last of an agent's or the */
                       /* person's Stop: no agent has answered them yet */
    char name[64];
    char summary[256];
    char ref[64];      /* the source graph's ref it names (docs/source.md); empty for the */
                       /* conversation of a project's branch, which is in no source graph */
    char session[64];  /* the session its work goes into before a commit, which Home reads */
                       /* while it is open: "thread-<n>-work"; empty for main and stable */
    char origin[64];   /* the ref it was started from, which its ref is branched from: */
                       /* "main" or "stable"; empty for main and stable themselves; for a */
                       /* project's branch the first 63 bytes of its name */
    uint32_t provider; /* AGENT_PROVIDER_*: who the person chose to answer here */
};
#define AGENT_PROVIDER_CLAUDE  0
#define AGENT_PROVIDER_CODEX   1
#define AGENT_THREAD_BRANCH    1 /* main or stable */
#define AGENT_THREAD_OPEN      2
#define AGENT_THREAD_LANDED    3 /* merged into main */
#define AGENT_THREAD_DISCARDED 4

/* Who wrote a message. */
#define AGENT_WHO_PERSON 1 /* the person, in Home's composer */
#define AGENT_WHO_AGENT  2 /* an agent, through THREAD_SAY */
#define AGENT_WHO_NOTE   3 /* a note of Home's, or one an agent adds through THREAD_SAY */
#define AGENT_WHO_CARD   4 /* an action card: an action an agent asks the person to allow */
#define AGENT_WHO_STOP   5 /* the person stopped the agent's turn here: nobody takes it up again */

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
 * and either empty for none: no agent answers, or it stopped; or why a
 * provider cannot answer, 1 to 127 bytes, empty when it can. */
struct agent_thread_set {
    uint32_t thread; /* for _PROVIDER an AGENT_PROVIDER_* */
    uint32_t which;  /* AGENT_THREAD_NAME, _SUMMARY, _AGENT, _ACTIVITY or _PROVIDER */
};
#define AGENT_THREAD_NAME     1
#define AGENT_THREAD_SUMMARY  2
#define AGENT_THREAD_AGENT    3
#define AGENT_THREAD_ACTIVITY 4
#define AGENT_THREAD_PROVIDER 5

/* Files of a project's branch, for an agent that answers its conversation
 * (docs/home.md, "Several versions of one project"). The request names the
 * thread alone. Home finds the branch, and serves the request only while
 * the person lets agents edit that branch, which it checks each time.
 *
 * A SAVE sends the file in order, a request a piece, all with the same
 * fields but offset. Each piece before the last is answered with DONE and
 * the bytes held so far, and changes nothing. The last one saves the whole
 * file, if it still is at the revision that a READ gave. An offset of 0
 * starts over. Nothing but the digest tells two saves of a file apart.
 *
 * A LIST or a READ whose digest is one that REVISION gave is of exactly that
 * revision, whatever was saved since. The branch must show it or have grown
 * from it. Any other is MISSING, since a name can be guessed.
 *
 * BEGIN, PACK and PUBLISH make a new project from a directory. No conversation
 * has it yet, so thread is 0 and the path begins with the project's name. BEGIN
 * takes only a project without files, and makes it when the name is free. Each
 * PACK brings one entry of the directory's top, sent as a SAVE is: the path
 * names it, and the bytes are a struct source_file each with its path under
 * it, in order, or one with no path when the entry is a file. PUBLISH shows
 * all of it on Main at once. Until then nobody sees any of it. BEGIN is answered
 * with a THREAD_FILE whose revision names this import. PACK and PUBLISH carry
 * it, and are in CONFLICT once another BEGIN came.
 *
 * STANDARD reads a G file as `lang fmt` writes it, and saves nothing. Source
 * says what that is, from all G files of the revision, so it takes the
 * permission for tests, but no run. It is refused as a test is, with
 * AGENT_TESTS_DENIED, _STALE and _BUSY. The gateway keeps Home's requests back
 * while Home owes an answer, so the first STANDARD begins the work and is
 * answered WORKING. The same one again has the form once it is there. An answer
 * of UNREADABLE comes after one or more THREAD_FILE with what is wrong. */
struct agent_thread_files {
    uint32_t thread;
    uint32_t op;          /* AGENT_FILES_* */
    int64_t  offset;      /* SAVE: this piece's first byte. 0 otherwise */
    int64_t  size;        /* SAVE: the whole file's, at most AGENT_THREAD_FILE_MAX. PACK: all its
                             bytes, at most AGENT_THREAD_PACK_MAX. 0 otherwise */
    uint8_t revision[24]; /* SAVE: the revision it replaces, zeros for a new file. PACK and
                             PUBLISH: what BEGIN gave. 0 otherwise */
    uint8_t digest[32];   /* SAVE and PACK: the SHA-256 of all size bytes. LIST and READ: a
                             revision, or 0 for what the branch shows now. STANDARD: the
                             revision that the branch is at. 0 otherwise */
    uint32_t path_size;   /* path bytes that follow, at most AGENT_THREAD_PATH_MAX */
    uint32_t reserved;    /* 0 */
};
#define AGENT_FILES_LIST                                                    \
    1 /* a folder, or the branch with no path: a THREAD_FILE for each entry \
       */
#define AGENT_FILES_READ     2 /* a file, in one or more THREAD_FILE, all of one revision */
#define AGENT_FILES_SAVE     3 /* a THREAD_FILE with the new revision after the last piece */
#define AGENT_FILES_REVISION 4 /* a THREAD_FILE whose 32 bytes name all that the branch shows */
#define AGENT_FILES_BEGIN    5 /* a THREAD_FILE whose revision names the import */
#define AGENT_FILES_PACK     6
#define AGENT_FILES_PUBLISH  7 /* a THREAD_FILE as REVISION's, of Main */
#define AGENT_FILES_STANDARD 8 /* as READ, with no file's revision */

struct agent_thread_file {
    uint8_t  revision[24]; /* READ and SAVE: the file's. BEGIN: the import's. A LIST gives none */
    int64_t  size;         /* the whole file's */
    uint32_t folder;       /* 1 for a folder, 2 for a file that has entries under it too */
    uint32_t reserved;     /* 0 */
};

#define AGENT_THREAD_PATH_MAX  512
#define AGENT_THREAD_PIECE_MAX 3072      /* with a path, what one message of Home's holds */
#define AGENT_THREAD_FILE_MAX  0x400000  /* Garden's longest text is 3.0 MB */
#define AGENT_THREAD_PACK_MAX  0x1000000 /* one save of a project (std.fs.pack) */
#define AGENT_FILES_ENTRIES    1024      /* of one LIST */

/* A DONE's result when the request was refused. */
#define AGENT_FILES_DENIED   (-301) /* the person does not let agents edit this branch */
#define AGENT_FILES_CLOSED   (-302) /* the branch was closed */
#define AGENT_FILES_MISSING  (-303)
#define AGENT_FILES_CONFLICT (-304) /* the file is no longer at that revision */
#define AGENT_FILES_EXISTS   (-305) /* a new file's name is taken */
#define AGENT_FILES_APART    (-306) /* people saved this file, or this branch, while apart */
#define AGENT_FILES_KIND     (-307) /* a folder for a file, or a file for a folder */
#define AGENT_FILES_LARGE    (-308) /* a longer file, or more entries, than these limits */
#define AGENT_FILES_FULL     (-309) /* the project has no room */
#define AGENT_FILES_BUSY                                                    \
    (-310) /* the project does something else, or another save came between \
            */
#define AGENT_FILES_OFFLINE \
    (-311) /* no answer from the project. A last piece may have been saved */
#define AGENT_FILES_NAME       (-312) /* a new file that Source would refuse the project for */
#define AGENT_FILES_WORKING    (-313) /* STANDARD: not there yet, so ask again */
#define AGENT_FILES_UNREADABLE (-314) /* STANDARD: Source could not read the files */
#define AGENT_FILES_STOPPED    (-315) /* the person stopped this turn and has not written since */

/* Tests of a project's branch (docs/home.md, "Agents in a project's branch").
 * Home serves these only while the person lets agents run tests on the
 * branch, which is a permission of its own beside editing. A RUN names one
 * program and the revision the branch is at. Home builds and runs exactly
 * those files, without a window, and answers at once with the run's number. */
struct agent_thread_tests {
    uint32_t thread;
    uint32_t op;           /* AGENT_TESTS_* below */
    uint32_t run;          /* RESULTS: one, or 0 for the branch, all and the request. STOP: it. */
                           /* REVIEW: the one that goes with the request, or 0 for the last */
    uint32_t name_size;    /* RUN: the program's name that follows, at most AGENT_TEST_NAME_MAX */
    uint8_t  revision[32]; /* RUN and REVIEW: the branch's revision. 0 otherwise */
};
#define AGENT_TESTS_RESULTS 1
#define AGENT_TESTS_RUN     2
#define AGENT_TESTS_STOP    3
#define AGENT_TESTS_REVIEW  4 /* ask the person to review a revision that was tested here */

struct agent_thread_test {
    uint32_t run;          /* its number, or 0 for the branch itself */
    uint32_t state;        /* AGENT_TEST_*, 0 for the branch */
    int64_t  code;         /* EXITED: the exit code. The branch: how many runs are left */
    uint8_t  revision[32]; /* what was run, or what the branch is at */
    uint8_t  input[32];    /* SHA-256 of the files that were built, zeros before that */
    uint8_t  base[32];     /* the revision that it and Main share, zeros before that */
    uint32_t flags;        /* AGENT_TEST_PASSED and the rest */
    uint32_t name_size;    /* of the program's name. The paths follow it, and then the text: */
                           /* what the program printed, what is wrong with the source, or */
                           /* why there is no result */
    uint32_t unformatted;  /* how many G files `lang fmt` would change. No verdict depends on it */
    uint32_t paths_size;   /* of their paths in the project, a line each, as many as fit */
};
#define AGENT_TEST_BUILDING 1
#define AGENT_TEST_RUNNING  2
#define AGENT_TEST_EXITED   3
#define AGENT_TEST_FAULTED  4
#define AGENT_TEST_STOPPED  5
#define AGENT_TEST_REJECTED 6 /* it did not build */
#define AGENT_TEST_UNKNOWN  7 /* it was started, and its result is lost */
#define AGENT_TEST_REFUSED  8 /* it was not started */
#define AGENT_TEST_REVIEW   9 /* no run: the person was asked to review revision. run tested it, */
                              /* and the text is the message */

#define AGENT_TEST_PASSED 1 /* exit code 0, and nothing it printed differs from what its source */
                            /* says. Without CHECKED its source says nothing about that */
#define AGENT_TEST_CUT \
    2 /* the text has only the end of what was printed, or the start of what is wrong */
#define AGENT_TEST_LATE    4 /* stopped because its time was up */
#define AGENT_TEST_CHECKED 8 /* all it printed was compared with what its source says */

#define AGENT_TEST_NAME_MAX      128
#define AGENT_TEST_MESSAGE_MAX   1024
#define AGENT_TEST_MESSAGE_LINES 12 /* and no other character that breaks a line or turns it */
#define AGENT_TEST_OUTPUT_MAX    2048
#define AGENT_TEST_PATHS_MAX     512

#define AGENT_TESTS_DENIED   (-321) /* the person does not let agents run tests here */
#define AGENT_TESTS_STALE    (-322) /* the branch is no longer at that revision */
#define AGENT_TESTS_SPENT    (-323) /* no runs are left until the person allows more */
#define AGENT_TESTS_BUSY     (-324) /* Home runs another test. It runs one at a time */
#define AGENT_TESTS_UNTESTED (-325) /* no such test of that revision ended here */
#define AGENT_TESTS_MERGED   (-326) /* Main has that revision, so there is nothing to review */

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
_Static_assert(sizeof(struct agent_push) == 16, "a PUSH's piece begins with 16 bytes");
_Static_assert(sizeof(struct agent_binary) == 48, "a BINARY is 48 bytes");
_Static_assert(sizeof(struct agent_stage) == 1088, "a STAGE is 1,088 bytes");
_Static_assert(sizeof(struct agent_root) == 1288, "a ROOT is 1,288 bytes");
_Static_assert(sizeof(struct agent_shot) == 56, "a SHOT_TAKEN is 56 bytes");
_Static_assert(sizeof(struct agent_thread) == 532, "a THREAD is 532 bytes");
_Static_assert(sizeof(struct agent_thread_read) == 16, "a THREAD_READ is 16 bytes");
_Static_assert(
    sizeof(struct agent_thread_message) == 48, "a THREAD_MESSAGE is 48 bytes and its text");
_Static_assert(sizeof(struct agent_thread_say) == 40, "a THREAD_SAY is 40 bytes and its text");
_Static_assert(sizeof(struct agent_thread_set) == 8, "a THREAD_SET is 8 bytes and its text");
_Static_assert(AGENT_THREAD_TEXT_MAX == 3944, "a thread's text is at most 3,944 bytes");
_Static_assert(sizeof(struct agent_thread_files) == 88, "a THREAD_FILES is 88 bytes and its path");
_Static_assert(sizeof(struct agent_thread_file) == 40, "a THREAD_FILE is 40 bytes and its bytes");
_Static_assert(
    sizeof(struct agent_header) + sizeof(struct agent_thread_files) + AGENT_THREAD_PATH_MAX
            + AGENT_THREAD_PIECE_MAX
        <= SYS_MSG_MAX,
    "a THREAD_FILES is one message of the home's Channel");
_Static_assert(sizeof(struct agent_thread_tests) == 48, "a THREAD_TESTS is 48 bytes and its texts");
_Static_assert(sizeof(struct agent_thread_test) == 128, "a THREAD_TEST is 128 bytes and its texts");
_Static_assert(sizeof(struct agent_source_changed) == 72, "a SOURCE_CHANGED is 72 bytes");
_Static_assert(
    sizeof(struct agent_thread_say) <= sizeof(struct agent_thread_message)
        && sizeof(struct agent_thread_set) <= sizeof(struct agent_thread_message),
    "a SAY's and a SET's text fit a message where a THREAD_MESSAGE's does");

#endif /* CELL_AGENT_H */
