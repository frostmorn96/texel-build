// The C half of RetroAchievements (rcheevos, Cores/TexelCheevos.xcframework): the one rc_client, the running core's
// memory as RetroAchievements addresses (rc_libretro), and the per-frame call. RetroAchievements.swift does the rest:
// the account, the server requests, events and the interface.
#ifndef TEXEL_CHEEVOS_H
#define TEXEL_CHEEVOS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#include <rcheevos/rc_client.h>
#include <rcheevos/rc_consoles.h>
#include <rcheevos/rc_hash.h>
#include <rcheevos/rc_api_runtime.h>
#include <rcheevos/rc_api_user.h>
#include <rcheevos/rc_error.h>

/// The shared client, created by the first call with Texel's memory reader and the Swift side's server call (later
/// calls return it and ignore the argument). It starts in softcore.
rc_client_t *texel_cheevos_client(rc_client_server_call_t server_call);

/// RETRO_ENVIRONMENT_SET_MEMORY_MAPS: keeps a copy of the core's map (a `struct retro_memory_map *`) for the next
/// `texel_cheevos_attach_core`. Called from the environment callback while the game loads.
void texel_cheevos_set_memory_map(const void *map);

/// The core's own memory accessors (retro_get_memory_data/size) and the RetroAchievements console id. The memory
/// regions are built from the map, or from RETRO_MEMORY_SYSTEM_RAM and SAVE_RAM without one, on first read.
void texel_cheevos_attach_core(void *(*get_data)(unsigned id), size_t (*get_size)(unsigned id), uint32_t console_id);
/// Forgets the core's memory and the saved map. Call with the core stopped, before it is unloaded.
void texel_cheevos_detach_core(void);

/// While false (no account, or no game loading or loaded), the per-frame calls return at once.
void texel_cheevos_set_active(bool active);
bool texel_cheevos_is_active(void);

/// Set while the running game is in hardcore mode, so the session refuses loading states and rewinding from any
/// thread.
void texel_cheevos_set_hardcore(bool hardcore);
bool texel_cheevos_hardcore(void);

/// Once per emulated frame, on the emulation thread, between frames.
void texel_cheevos_do_frame(void);
/// About once a second while the game is paused.
void texel_cheevos_idle(void);
/// After the core was reset.
void texel_cheevos_reset(void);

/// Total bytes of the console's memory reachable through RetroAchievements addresses (0 before the first read).
uint32_t texel_cheevos_memory_size(void);
/// Reads emulated memory at a RetroAchievements address; returns the bytes read.
uint32_t texel_cheevos_read(uint32_t address, uint8_t *buffer, uint32_t count);

/// RetroAchievements' hash of a game file for a console; returns non-zero on success. Discs (.cue, .bin, .iso) are read
/// with rcheevos' own CD reader.
int texel_cheevos_hash_file(char hash[33], uint32_t console_id, const char *path);

/// Where libchdr comes from for hashing .chd discs: the PlayStation core's binary (pcsx_rearmed_libretro exports it).
/// Set before the first hash.
void texel_cheevos_set_chd_library(const char *path);
/// Installs the file reader that shows .chd, PS1 .pbp and .cso/.ciso images to rcheevos as the disc inside
/// (TexelCheevosDiscs.c). Called once before hashing.
void texel_cheevos_use_disc_reader(void);

/// The same reader, for tests: the decoded image's bytes and length.
void *texel_cheevos_disc_open(const char *path);
size_t texel_cheevos_disc_read(void *disc, uint64_t offset, void *buffer, size_t count);
uint64_t texel_cheevos_disc_length(void *disc);
void texel_cheevos_disc_close(void *disc);

/// The first core option whose current value rcheevos doesn't allow in hardcore mode (rc_libretro's list for the core's
/// libretro library name), or NULL. `current_value` returns an option's value, or NULL for an option the core lacks.
const char *texel_cheevos_disallowed_setting(const char *library_name, const char *(*current_value)(const char *key));
/// Whether rcheevos allows this core for this console at all (rc_libretro_is_system_allowed).
bool texel_cheevos_system_allowed(const char *library_name, uint32_t console_id);

#endif
