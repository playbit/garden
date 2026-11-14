/* sv/boot.h: the boot space and the restart (docs/store.md, "The boot
 * space"; docs/source.md 9). A line with images is a test run and never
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
void boot_start(const char** envp, const char* self);
int  boot_again(void);
/* The boot space's index in the store, created with SYS_BOOT_SLOTS blocks
 * when the store has none. Terminates sv when the store has no room. */
uint32_t boot_space_index(void);
/* Whether id is the boot space's: SPACE_OPEN refuses it, since whoever
 * writes the boot space chooses the sv that runs as PID 1; init has it
 * from sv's WORDS message, the replicator, which watches every space,
 * opens it with READ alone, and no other cell has it. */
int boot_space_is(const uint64_t id[2]);
/* Then: a word that means nothing on the line sv got ends sv with a
 * message, never a silent no-op: with no image first=, a role word, fork=,
 * snapshot=, refuse= and discard=; with images system= and slot=. */
void boot_words_check(int images);
/* A boot with no image, first of all: this sv's hash, of the file it was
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
/* The chosen slot's init image in a new Memory object, READ for whoever
 * gets it: the object, its bytes at *size. */
uint32_t boot_root_init(uint64_t* size);
/* "the root <hash> in slot <name>", for sv's lines, after the choice. */
void boot_root_say(void);
/* Whether the end of init restarts the run: a boot from current that
 * system= did not choose, good holding another root to fall back to
 * when the slot was chosen. With no root in good a restart would reach
 * nothing else. */
int boot_root_restarts(void);
/* Whether the booted slot's line has a word that begins gpu=: a root
 * that names a GPU cell, for which sv opens the GPU port and makes the
 * ring, which vzrun maps for the VM's life, so that a run that made it
 * powers off where it would restart (docs/m7.md 4). The one look sv
 * takes at the line; init parses it. */
int boot_root_gpu(void);
/* The run is over and the store flushed: sv executes its own file with no
 * image and the environment less the words of a test run, on the default
 * scheduling policy, and the next life boots the boot space. Powers off
 * with a message when the execve fails. */
_Noreturn void boot_restart(void);

#endif /* SV_BOOT_H */
