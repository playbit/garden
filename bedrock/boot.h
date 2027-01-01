/* bedrock/boot.h: the boot space and the restart (docs/store.md, "The boot
 * space"; docs/source.md 9). A line with binaries is a test run and never
 * boots the boot space; a line with none boots a root out of it: the slot
 * chosen, checked, its attempts counted, its Bedrock executed when it is not
 * this one, its init and its line handed to bedrock/main.c. Everything here
 * runs with Bedrock's lock held and terminates Bedrock, powering off, when it
 * cannot do what it says. */
#ifndef BEDROCK_BOOT_H
#define BEDROCK_BOOT_H

#include <stdbool.h>
#include <stdint.h>

struct sys_manifest;

/* At Bedrock's start as PID 1: the environment and the file Bedrock was executed
 * from (AT_EXECFN), kept for the restart. Whether this life is one an
 * earlier life executed (restart=1 or restart=menu): the mounts are made already. */
/* A verified installation: cachekey=, which only the runner that checked
 * the image adds, and the image's manifest. The word says where the key
 * comes from. saved is the one the runner or an installed Pi's store keeps,
 * new is for a store that lasts one boot or a disposable card. Bedrock never
 * replaces a saved key by a new one: under it every kept build would be
 * refused. */
extern struct sys_manifest boot_manifest;
int                        boot_installed(void);
void                       boot_manifest_check(void);
bool                       boot_installation_key(uint8_t key[32]);
void                       boot_start(const char** envp, const char* self);
int                        boot_again(void);
/* Enroll the operator's program binaries after Memory and the share are ready. */
void     boot_programs_load(uint32_t roots, int with_init);
uint32_t boot_selection(uint32_t root, uint32_t memory, uint64_t size);
/* The shared desktop container has two header pages before the v7 volume. */
#define BOOT_DESKTOP_BYTES 8192
int      boot_desktop_requested(void);
void     boot_desktop_open(void* device);
uint32_t boot_desktop_flags(void);
/* The boot space's index in the store, created with SYS_BOOT_SLOTS blocks
 * when the store has none. Terminates Bedrock when the store has no room. */
uint32_t boot_space_index(void);
/* Whether id is the boot space's: SPACE_OPEN refuses it, since whoever
 * writes the boot space chooses the Bedrock binary that runs as PID 1; init has it
 * from Bedrock's WORDS message, the replicator, which inspects visible Spaces,
 * opens it with READ alone, and no other cell has it. */
int boot_space_is(const uint64_t id[2]);
/* A separate private selector is reserved by boot_space_is too. */
void boot_foundation_check(uint64_t argc, const char** argv);
void boot_foundation(void);
void boot_confirm_foundation(void);
/* Then: a word that means nothing on the line Bedrock got ends Bedrock with a
 * message, never a silent no-op: with no binary first=, a role word, fork=,
 * snapshot=, refuse= and discard=; with binaries system= and slot=. */
void boot_words_check(int binaries);
/* A boot with no binary, first of all: this Bedrock's hash, of the file it was
 * executed from, printed as the life's first line (hwcap: AT_HWCAP, for
 * the SHA-256 instructions). */
void boot_self(uint64_t hwcap);
/* Then, the store open and no cell made: the slot chosen (slot=, system=
 * or current, falling to good after SYS_BOOT_ATTEMPTS_MAX attempts when
 * good holds a root) and
 * checked, current's attempt counted and committed while its root is not
 * the one good holds, and the slot's Bedrock
 * executed when it is not this one; powers off with a message when there
 * is no root to boot. On return the slot is this Bedrock's to boot. */
/* A physical return uses the same confirmed owner as system=previous. */
void boot_root_choose(void);
/* The slot booted, SYS_BOOT_SLOT_*, or -1 for a test run. */
int64_t boot_root_slot(void);
int     boot_root_source(void);
/* The chosen slot's init binary in a new Memory object, READ for whoever
 * gets it: the object, its bytes at *size. */
uint32_t boot_root_init(uint64_t* size);
/* "the root <hash> in slot <name>", for Bedrock's lines, after the choice. */
void boot_root_say(void);
/* Whether the end of init restarts the run: a boot from current that
 * system= did not choose, good holding another root to fall back to
 * when the slot was chosen. With no root in good a restart would reach
 * nothing else. */
int      boot_root_restarts(void);
uint32_t boot_root_flags(int installed_panel);
/* Check a role prefix on a word boundary before granting the selected root
 * its GPU ring or UDP port. Init parses and validates the whole line. */
int boot_root_role(const char* word, uint32_t len);
/* The run is over and the store flushed: Bedrock executes its own file with no
 * binary and the environment less the words of a test run, on the default
 * scheduling policy, and the next life boots the boot space. Powers off
 * with a message when the execve fails. */
_Noreturn void boot_restart(bool menu);

#endif /* BEDROCK_BOOT_H */
