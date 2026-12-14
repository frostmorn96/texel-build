#include "TexelCheevos.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#include <rcheevos/rc_libretro.h>

static rc_client_t *client;
static atomic_bool active;
static atomic_bool hardcore_mode;

// The running core's memory. Written on the main thread while no frame runs (attach, detach) and read on the emulation
// thread, between frames, under the session's core lock.
static struct retro_memory_map memory_map;
static struct retro_memory_descriptor *memory_descriptors;
static bool has_memory_map;
static void *(*core_get_data)(unsigned);
static size_t (*core_get_size)(unsigned);
static uint32_t core_console;
static rc_libretro_memory_regions_t regions;
static bool regions_ready;
/// Frames until the next try at finding the core's memory, for cores that only expose it once running.
static int retry_countdown;

static uint32_t RC_CCONV read_memory(uint32_t address, uint8_t *buffer, uint32_t count, rc_client_t *unused) {
    (void)unused;
    if (!regions_ready) return 0;
    return rc_libretro_memory_read(&regions, address, buffer, count);
}

static void prepare_hashing(void) {
    static bool prepared;
    if (prepared) return;
    prepared = true;
    // Discs are read with rcheevos' CD reader (.cue/.bin/.iso) through Texel's file reader, which also opens .chd,
    // PS1 .pbp and .cso/.ciso images (TexelCheevosDiscs.c).
    rc_hash_init_default_cdreader();
    texel_cheevos_use_disc_reader();
}

rc_client_t *texel_cheevos_client(rc_client_server_call_t server_call) {
    if (!client && server_call) {
        prepare_hashing();
        client = rc_client_create(read_memory, server_call);
        // Softcore until the player turns hardcore on (rc_client starts in hardcore).
        rc_client_set_hardcore_enabled(client, 0);
        // Memory is only read inside rc_client_do_frame and rc_client_idle, which run between frames on the emulation
        // thread. A finished game load then validates its addresses on the next frame, not on a network thread.
        rc_client_set_allow_background_memory_reads(client, 0);
    }
    return client;
}

void texel_cheevos_set_memory_map(const void *map) {
    const struct retro_memory_map *source = map;
    free(memory_descriptors);
    memory_descriptors = NULL;
    has_memory_map = false;
    if (!source || !source->descriptors || source->num_descriptors == 0) return;
    size_t bytes = sizeof(struct retro_memory_descriptor) * source->num_descriptors;
    memory_descriptors = malloc(bytes);
    if (!memory_descriptors) return;
    memcpy(memory_descriptors, source->descriptors, bytes);
    memory_map.descriptors = memory_descriptors;
    memory_map.num_descriptors = source->num_descriptors;
    has_memory_map = true;
}

static void RC_CCONV core_memory_info(uint32_t id, rc_libretro_core_memory_info_t *info) {
    info->data = core_get_data ? core_get_data(id) : NULL;
    info->size = info->data && core_get_size ? core_get_size(id) : 0;
}

static void prepare_regions(void) {
    if (regions_ready || !core_get_data) return;
    if (retry_countdown > 0) { retry_countdown--; return; }
    retry_countdown = 60;
    rc_libretro_memory_regions_t found;
    memset(&found, 0, sizeof(found));
    if (rc_libretro_memory_init(&found, has_memory_map ? &memory_map : NULL, core_memory_info, core_console) && found.total_size > 0) {
        regions = found;
        regions_ready = true;
    } else {
        rc_libretro_memory_destroy(&found);
    }
}

void texel_cheevos_attach_core(void *(*get_data)(unsigned), size_t (*get_size)(unsigned), uint32_t console_id) {
    rc_libretro_memory_destroy(&regions);
    memset(&regions, 0, sizeof(regions));
    regions_ready = false;
    retry_countdown = 0;
    core_get_data = get_data;
    core_get_size = get_size;
    core_console = console_id;
    prepare_regions();
}

void texel_cheevos_detach_core(void) {
    atomic_store(&active, false);
    rc_libretro_memory_destroy(&regions);
    memset(&regions, 0, sizeof(regions));
    regions_ready = false;
    core_get_data = NULL;
    core_get_size = NULL;
    free(memory_descriptors);
    memory_descriptors = NULL;
    has_memory_map = false;
}

void texel_cheevos_set_active(bool value) { atomic_store(&active, value); }
void texel_cheevos_set_hardcore(bool value) { atomic_store(&hardcore_mode, value); }
bool texel_cheevos_hardcore(void) { return atomic_load(&hardcore_mode); }
bool texel_cheevos_is_active(void) { return atomic_load(&active); }

void texel_cheevos_do_frame(void) {
    if (!atomic_load_explicit(&active, memory_order_relaxed) || !client) return;
    prepare_regions();
    rc_client_do_frame(client);
}

void texel_cheevos_idle(void) {
    if (!atomic_load(&active) || !client) return;
    rc_client_idle(client);
}

void texel_cheevos_reset(void) {
    if (!atomic_load(&active) || !client) return;
    rc_client_reset(client);
}

uint32_t texel_cheevos_memory_size(void) {
    if (!regions_ready) {
        retry_countdown = 0;
        prepare_regions();
    }
    return regions_ready ? (uint32_t)regions.total_size : 0;
}

uint32_t texel_cheevos_read(uint32_t address, uint8_t *buffer, uint32_t count) {
    return read_memory(address, buffer, count, NULL);
}

int texel_cheevos_hash_file(char hash[33], uint32_t console_id, const char *path) {
    prepare_hashing();
    return rc_hash_generate_from_file(hash, console_id, path);
}

const char *texel_cheevos_disallowed_setting(const char *library_name, const char *(*current_value)(const char *key)) {
    const rc_disallowed_setting_t *disallowed = rc_libretro_get_disallowed_settings(library_name);
    if (!disallowed || !current_value) return NULL;
    for (const rc_disallowed_setting_t *entry = disallowed; entry->setting; entry++) {
        const char *value = current_value(entry->setting);
        if (value && !rc_libretro_is_setting_allowed(disallowed, entry->setting, value)) return entry->setting;
    }
    return NULL;
}

bool texel_cheevos_system_allowed(const char *library_name, uint32_t console_id) {
    return rc_libretro_is_system_allowed(library_name, console_id) != 0;
}
