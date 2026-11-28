/* sv/boot.h: the boot space and the restart (docs/store.md, "The boot
 * space"; docs/source.md 9). A line with binaries is a test run and never
 * boots the boot space; a line with none boots a root out of it: the slot
 * chosen, checked, its attempts counted, its sv executed when it is not
 * this one, its init and its line handed to sv/main.c. Everything here
 * runs with sv's lock held and terminates sv, powering off, when it
 * cannot do what it says. */
#ifndef SV_BOOT_H
#define SV_BOOT_H

#include <stdint.h>

/* At sv's start as PID 1: the environment and the file sv was executed
 * from (AT_EXECFN), kept for the restart. Whether this life is one an
 * earlier life executed (restart=1): the mounts are made already. */
/* Manifest inside the verified initramfs, enabled by the runner's boot word. */
extern uint8_t build_grants[3][32]; /* sv, init, source */
int            boot_build_port(void);
void           boot_build_check(void);
void           boot_start(const char** envp, const char* self);
int            boot_again(void);
/* Enroll the operator's program binaries after Memory and the share are ready. */
void boot_programs_load(void);
/* The boot space's index in the store, created with SYS_BOOT_SLOTS blocks
 * when the store has none. Terminates sv when the store has no room. */
uint32_t boot_space_index(void);
int      boot_allows_private(void); /* current and good can reopen the first private-space write */
/* Whether id is the boot space's: SPACE_OPEN refuses it, since whoever
 * writes the boot space chooses the sv that runs as PID 1; init has it
 * from sv's WORDS message, the replicator, which watches every space,
 * opens it with READ alone, and no other cell has it. */
int boot_space_is(const uint64_t id[2]);
/* Then: a word that means nothing on the line sv got ends sv with a
 * message, never a silent no-op: with no binary first=, a role word, fork=,
 * snapshot=, refuse= and discard=; with binaries system= and slot=. */
void boot_words_check(int binaries);
/* A boot with no binary, first of all: this sv's hash, of the file it was
 * executed from, printed as the life's first line (hwcap: AT_HWCAP, for
 * the SHA-256 instructions). */
void boot_self(uint64_t hwcap);
/* Then, the store open and no cell made: the slot chosen (slot=, system=
 * or current, falling to good after SYS_BOOT_ATTEMPTS_MAX attempts when
 * good holds a root) and
 * checked, current's attempt counted and committed while its root is not
 * the one good holds, and the slot's sv
 * executed when it is not this one; powers off with a message when there
 * is no root to boot. On return the slot is this sv's to boot. */
void boot_root_choose(void);
/* The slot booted, SYS_BOOT_SLOT_*, or -1 for a test run. */
int64_t boot_root_slot(void);
/* The chosen slot's init binary in a new Memory object, READ for whoever
 * gets it: the object, its bytes at *size. */
uint32_t boot_root_init(uint64_t* size);
/* "the root <hash> in slot <name>", for sv's lines, after the choice. */
void boot_root_say(void);
/* Whether the end of init restarts the run: a boot from current that
 * system= did not choose, good holding another root to fall back to
 * when the slot was chosen. With no root in good a restart would reach
 * nothing else. */
int boot_root_restarts(void);
/* Check a role prefix on a word boundary before granting the selected root
 * its GPU ring or UDP port. Init parses and validates the whole line. */
int boot_root_role(const char* word, uint32_t len);
/* The run is over and the store flushed: sv executes its own file with no
 * binary and the environment less the words of a test run, on the default
 * scheduling policy, and the next life boots the boot space. Powers off
 * with a message when the execve fails. */
_Noreturn void boot_restart(void);

#endif /* SV_BOOT_H */
