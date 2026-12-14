// Compressed disc images for RetroAchievements hashing: rcheevos reads discs through a file reader, and this one shows
// a CHD (PS1), a PBP (PS1 PSN-style EBOOT) or a CSO/CISO (PSP) as the plain disc image inside it: raw 2352-byte
// sectors for CDs, 2048-byte sectors for UMDs. rcheevos' own CD reader then finds the sector size and the files on the
// disc exactly as it does for a .bin or .iso. Any other file is read as it is.
//
// CHD hunks are decoded by libchdr from the PlayStation core (pcsx_rearmed_libretro exports chd_open, chd_read,
// chd_get_metadata and chd_close), so Texel carries no second copy of it. PBP and CSO blocks are raw deflate (zlib).

#include "TexelCheevos.h"

#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

enum disc_kind { DISC_PLAIN, DISC_CISO, DISC_PBP, DISC_CHD };

typedef struct texel_disc {
    FILE *file;
    enum disc_kind kind;
    uint64_t file_size;
    uint64_t length;    // bytes of the image as rcheevos sees it
    uint64_t position;
    uint32_t chunk_size; // bytes per decoded chunk
    int64_t cached_chunk;
    uint8_t *chunk;
    uint32_t chunk_length;
    uint8_t *scratch;    // compressed input, or a CHD hunk
    uint32_t scratch_size;

    // CISO: one index entry per block plus the end, offsets shifted left by `align`.
    uint32_t *ciso_index;
    uint32_t ciso_blocks;
    uint8_t ciso_align;

    // PBP: absolute start and stored size of each 16-sector block.
    uint64_t *pbp_offsets;
    uint32_t *pbp_sizes;
    uint32_t pbp_blocks;

    // CHD: track 1, `sector_bytes` of each 2448-byte frame, frames numbered from the start of the CHD.
    void *chd;
    uint32_t hunk_bytes;
    uint32_t frames_per_hunk;
    uint32_t first_frame;
    uint32_t sector_bytes;
    int64_t cached_hunk;
} texel_disc;

// MARK: - Little helpers

static uint32_t le32(const uint8_t *p) { return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24; }
static uint64_t le64(const uint8_t *p) { return (uint64_t)le32(p) | (uint64_t)le32(p + 4) << 32; }
static uint32_t be32(const uint8_t *p) { return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | (uint32_t)p[3]; }

static int read_at(FILE *file, uint64_t offset, void *buffer, size_t count) {
    if (fseeko(file, (off_t)offset, SEEK_SET) != 0) return 0;
    return fread(buffer, 1, count, file) == count;
}

/// Raw deflate (no zlib header), as popstation and CISO write it. Returns the bytes written.
static uint32_t inflate_raw(const uint8_t *input, uint32_t input_size, uint8_t *output, uint32_t output_size) {
    z_stream stream;
    memset(&stream, 0, sizeof(stream));
    if (inflateInit2(&stream, -MAX_WBITS) != Z_OK) return 0;
    stream.next_in = (Bytef *)input;
    stream.avail_in = input_size;
    stream.next_out = output;
    stream.avail_out = output_size;
    int status = inflate(&stream, Z_FINISH);
    uint32_t written = (uint32_t)stream.total_out;
    inflateEnd(&stream);
    return (status == Z_STREAM_END || status == Z_OK || status == Z_BUF_ERROR) ? written : 0;
}

// MARK: - libchdr, from the PlayStation core

typedef int (*chd_open_fn)(const char *, int, void *, void **);
typedef int (*chd_read_fn)(void *, uint32_t, void *);
typedef int (*chd_metadata_fn)(void *, uint32_t, uint32_t, void *, uint32_t, uint32_t *, uint32_t *, uint8_t *);
typedef void (*chd_close_fn)(void *);

static char *chd_library_path;
static struct { chd_open_fn open; chd_read_fn read; chd_metadata_fn metadata; chd_close_fn close; int loaded; } chd_api;

void texel_cheevos_set_chd_library(const char *path) {
    free(chd_library_path);
    chd_library_path = path ? strdup(path) : NULL;
}

static int load_chd_api(void) {
    if (chd_api.loaded) return chd_api.open != NULL;
    chd_api.loaded = 1;
    if (!chd_library_path) return 0;
    // Already loaded while a PS1 game runs; otherwise this maps the core without starting it.
    void *library = dlopen(chd_library_path, RTLD_NOW | RTLD_LOCAL);
    if (!library) return 0;
    chd_api.open = (chd_open_fn)dlsym(library, "chd_open");
    chd_api.read = (chd_read_fn)dlsym(library, "chd_read");
    chd_api.metadata = (chd_metadata_fn)dlsym(library, "chd_get_metadata");
    chd_api.close = (chd_close_fn)dlsym(library, "chd_close");
    if (!chd_api.open || !chd_api.read || !chd_api.metadata || !chd_api.close) {
        memset(&chd_api, 0, sizeof(chd_api));
        chd_api.loaded = 1;
        return 0;
    }
    return 1;
}

#define CHD_TAG(a, b, c, d) ((uint32_t)(a) << 24 | (uint32_t)(b) << 16 | (uint32_t)(c) << 8 | (uint32_t)(d))
#define CD_FRAME_BYTES 2448

/// Track 1's layout from the CD metadata ("TRACK:1 TYPE:MODE2_RAW SUBTYPE:NONE FRAMES:... PREGAP:... PGTYPE:...").
static int chd_first_track(texel_disc *disc, uint32_t *frames) {
    const uint32_t tags[] = { CHD_TAG('C', 'H', 'T', '2'), CHD_TAG('C', 'H', 'T', 'R') };
    char text[256];
    for (size_t t = 0; t < sizeof(tags) / sizeof(tags[0]); t++) {
        uint32_t length = 0, tag = 0;
        uint8_t flags = 0;
        memset(text, 0, sizeof(text));
        if (chd_api.metadata(disc->chd, tags[t], 0, text, sizeof(text) - 1, &length, &tag, &flags) != 0) continue;
        char type[32] = "", pgtype[32] = "", subtype[32] = "";
        int track = 0, count = 0, pregap = 0;
        if (sscanf(text, "TRACK:%d TYPE:%31s SUBTYPE:%31s FRAMES:%d PREGAP:%d PGTYPE:%31s", &track, type, subtype, &count, &pregap, pgtype) < 4)
            continue;
        if (track != 1 || count <= 0) return 0;
        // Cooked tracks keep only their user data in each frame.
        if (strcmp(type, "MODE1") == 0 || strcmp(type, "MODE2_FORM1") == 0) disc->sector_bytes = 2048;
        else if (strcmp(type, "MODE2") == 0 || strcmp(type, "MODE2_FORM_MIX") == 0) disc->sector_bytes = 2336;
        else if (strcmp(type, "MODE2_FORM2") == 0) disc->sector_bytes = 2324;
        else disc->sector_bytes = 2352;
        // A pregap stored as data ("V..." types) comes before the track's own first frame.
        disc->first_frame = (pgtype[0] == 'V' && pregap > 0) ? (uint32_t)pregap : 0;
        *frames = (uint32_t)count;
        return 1;
    }
    return 0;
}

static int open_chd(texel_disc *disc, const char *path, const uint8_t *header) {
    if (!load_chd_api()) return 0;
    uint32_t version = be32(header + 12);
    uint32_t hunk_bytes = version >= 5 ? be32(header + 56) : version == 4 ? be32(header + 44) : version == 3 ? be32(header + 76) : 0;
    if (hunk_bytes < CD_FRAME_BYTES || hunk_bytes % CD_FRAME_BYTES != 0 || hunk_bytes > (16u << 20)) return 0;
    if (chd_api.open(path, 1 /* CHD_OPEN_READ */, NULL, &disc->chd) != 0 || !disc->chd) return 0;
    uint32_t frames = 0;
    if (!chd_first_track(disc, &frames)) return 0;
    disc->hunk_bytes = hunk_bytes;
    disc->frames_per_hunk = hunk_bytes / CD_FRAME_BYTES;
    disc->scratch = malloc(hunk_bytes);
    disc->scratch_size = hunk_bytes;
    disc->cached_hunk = -1;
    disc->chunk_size = disc->sector_bytes;
    disc->length = (uint64_t)frames * disc->sector_bytes;
    disc->kind = DISC_CHD;
    return disc->scratch != NULL;
}

// MARK: - Opening

static int open_ciso(texel_disc *disc, const uint8_t *header) {
    uint32_t header_size = le32(header + 4);
    uint64_t total = le64(header + 8);
    uint32_t block = le32(header + 16);
    uint8_t version = header[20], align = header[21];
    uint64_t start = header_size >= 24 ? header_size : 24;
    if (version > 1 || align > 31 || total == 0 || block < 2048 || block > (16u << 20) || (block & (block - 1))) return 0;
    uint64_t blocks = (total + block - 1) / block;
    if (blocks > 0x10000000 || start + (blocks + 1) * 4 > disc->file_size) return 0;
    disc->ciso_index = malloc((size_t)(blocks + 1) * 4);
    if (!disc->ciso_index) return 0;
    uint8_t *raw = malloc((size_t)(blocks + 1) * 4);
    if (!raw || !read_at(disc->file, start, raw, (size_t)(blocks + 1) * 4)) { free(raw); return 0; }
    for (uint64_t i = 0; i <= blocks; i++) disc->ciso_index[i] = le32(raw + i * 4);
    free(raw);
    disc->ciso_blocks = (uint32_t)blocks;
    disc->ciso_align = align;
    disc->chunk_size = block;
    disc->length = total;
    disc->scratch_size = block + block / 8 + 1024;
    disc->scratch = malloc(disc->scratch_size);
    disc->kind = DISC_CISO;
    return disc->scratch != NULL;
}

#define PBP_BLOCK_BYTES (2352u * 16u)

static int open_pbp(texel_disc *disc, const uint8_t *header) {
    uint64_t image = le32(header + 36); // DATA.PSAR
    uint8_t signature[16];
    if (!read_at(disc->file, image, signature, sizeof(signature))) return 0;
    if (memcmp(signature, "PSTITLEIMG", 10) == 0) {
        // Several discs: hash the first, as the core boots it first.
        uint8_t first[4];
        if (!read_at(disc->file, image + 0x200, first, 4) || le32(first) == 0) return 0;
        image += le32(first);
        if (!read_at(disc->file, image, signature, sizeof(signature))) return 0;
    }
    if (memcmp(signature, "PSISOIMG00", 10) != 0) return 0; // a PSP game's EBOOT: hashed as a whole file
    const uint32_t capacity = (0x100000 - 0x4000) / 32;
    uint8_t *index = malloc((size_t)capacity * 32);
    disc->pbp_offsets = malloc(capacity * sizeof(uint64_t));
    disc->pbp_sizes = malloc(capacity * sizeof(uint32_t));
    if (!index || !disc->pbp_offsets || !disc->pbp_sizes) { free(index); return 0; }
    size_t available = disc->file_size > image + 0x4000 ? (size_t)(disc->file_size - image - 0x4000) : 0;
    size_t wanted = available < (size_t)capacity * 32 ? available - available % 32 : (size_t)capacity * 32;
    if (wanted == 0 || !read_at(disc->file, image + 0x4000, index, wanted)) { free(index); return 0; }
    uint32_t count = 0;
    for (; count < wanted / 32; count++) {
        uint32_t offset = le32(index + count * 32), size = le32(index + count * 32 + 4);
        if (size == 0) break;
        uint64_t start = image + 0x100000 + offset;
        if (size > PBP_BLOCK_BYTES + 1024 || start + size > disc->file_size) { free(index); return 0; }
        disc->pbp_offsets[count] = start;
        disc->pbp_sizes[count] = size;
    }
    free(index);
    if (count == 0) return 0;
    disc->pbp_blocks = count;
    disc->chunk_size = PBP_BLOCK_BYTES;
    disc->length = (uint64_t)count * PBP_BLOCK_BYTES;
    disc->scratch_size = PBP_BLOCK_BYTES + 1024;
    disc->scratch = malloc(disc->scratch_size);
    disc->kind = DISC_PBP;
    return disc->scratch != NULL;
}

static void free_disc(texel_disc *disc) {
    if (!disc) return;
    if (disc->chd && chd_api.close) chd_api.close(disc->chd);
    if (disc->file) fclose(disc->file);
    free(disc->chunk);
    free(disc->scratch);
    free(disc->ciso_index);
    free(disc->pbp_offsets);
    free(disc->pbp_sizes);
    free(disc);
}

static void *RC_CCONV disc_open(const char *path) {
    texel_disc *disc = calloc(1, sizeof(*disc));
    if (!disc) return NULL;
    disc->file = fopen(path, "rb");
    if (!disc->file) { free(disc); return NULL; }
    fseeko(disc->file, 0, SEEK_END);
    disc->file_size = (uint64_t)ftello(disc->file);
    disc->length = disc->file_size;
    disc->cached_chunk = -1;
    uint8_t header[128];
    memset(header, 0, sizeof(header));
    size_t header_bytes = disc->file_size < sizeof(header) ? (size_t)disc->file_size : sizeof(header);
    if (header_bytes >= 24 && read_at(disc->file, 0, header, header_bytes)) {
        int opened = 1;
        if (memcmp(header, "CISO", 4) == 0) opened = open_ciso(disc, header);
        else if (memcmp(header, "\0PBP", 4) == 0 && header_bytes >= 40) {
            opened = open_pbp(disc, header);
            if (!opened) {
                // Not a PS1 disc inside: rcheevos hashes the whole file (PSP EBOOTs).
                free(disc->pbp_offsets); disc->pbp_offsets = NULL;
                free(disc->pbp_sizes); disc->pbp_sizes = NULL;
                disc->kind = DISC_PLAIN;
                disc->length = disc->file_size;
                opened = 1;
            }
        }
        else if (memcmp(header, "MComprHD", 8) == 0) opened = open_chd(disc, path, header);
        if (!opened) { free_disc(disc); return NULL; }
    }
    if (disc->kind != DISC_PLAIN) {
        disc->chunk = malloc(disc->chunk_size);
        if (!disc->chunk) { free_disc(disc); return NULL; }
    }
    return disc;
}

// MARK: - Reading

/// Decodes chunk `number` into disc->chunk; returns its length, or 0.
static uint32_t load_chunk(texel_disc *disc, uint64_t number) {
    if ((int64_t)number == disc->cached_chunk) return disc->chunk_length;
    uint32_t length = 0;
    switch (disc->kind) {
    case DISC_CISO: {
        if (number >= disc->ciso_blocks) return 0;
        uint32_t entry = disc->ciso_index[number], next = disc->ciso_index[number + 1];
        uint64_t start = (uint64_t)(entry & 0x7fffffff) << disc->ciso_align;
        uint64_t end = (uint64_t)(next & 0x7fffffff) << disc->ciso_align;
        uint64_t remaining = disc->length - number * disc->chunk_size;
        uint32_t needed = remaining < disc->chunk_size ? (uint32_t)remaining : disc->chunk_size;
        if (end <= start || end > disc->file_size) return 0;
        uint64_t stored = end - start;
        if (entry & 0x80000000u) {
            if (stored < needed || !read_at(disc->file, start, disc->chunk, needed)) return 0;
            length = needed;
        } else {
            uint32_t input = stored < disc->scratch_size ? (uint32_t)stored : disc->scratch_size;
            if (!read_at(disc->file, start, disc->scratch, input)) return 0;
            length = inflate_raw(disc->scratch, input, disc->chunk, disc->chunk_size);
            if (length < needed) return 0;
            length = needed;
        }
        break;
    }
    case DISC_PBP: {
        if (number >= disc->pbp_blocks) return 0;
        uint32_t stored = disc->pbp_sizes[number];
        if (stored == PBP_BLOCK_BYTES) {
            if (!read_at(disc->file, disc->pbp_offsets[number], disc->chunk, PBP_BLOCK_BYTES)) return 0;
            length = PBP_BLOCK_BYTES;
        } else {
            if (stored > disc->scratch_size || !read_at(disc->file, disc->pbp_offsets[number], disc->scratch, stored)) return 0;
            length = inflate_raw(disc->scratch, stored, disc->chunk, PBP_BLOCK_BYTES);
            if (length == 0) return 0;
        }
        break;
    }
    case DISC_CHD: {
        uint64_t frame = number + disc->first_frame;
        uint64_t hunk = frame / disc->frames_per_hunk;
        if ((int64_t)hunk != disc->cached_hunk) {
            if (chd_api.read(disc->chd, (uint32_t)hunk, disc->scratch) != 0) return 0;
            disc->cached_hunk = (int64_t)hunk;
        }
        memcpy(disc->chunk, disc->scratch + (frame % disc->frames_per_hunk) * CD_FRAME_BYTES, disc->sector_bytes);
        length = disc->sector_bytes;
        break;
    }
    case DISC_PLAIN:
        return 0;
    }
    disc->cached_chunk = (int64_t)number;
    disc->chunk_length = length;
    return length;
}

static size_t RC_CCONV disc_read(void *handle, void *buffer, size_t requested) {
    texel_disc *disc = handle;
    if (!disc) return 0;
    if (disc->kind == DISC_PLAIN) {
        if (fseeko(disc->file, (off_t)disc->position, SEEK_SET) != 0) return 0;
        size_t got = fread(buffer, 1, requested, disc->file);
        disc->position += got;
        return got;
    }
    size_t done = 0;
    uint8_t *out = buffer;
    while (done < requested && disc->position < disc->length) {
        uint64_t number = disc->position / disc->chunk_size;
        uint32_t within = (uint32_t)(disc->position % disc->chunk_size);
        uint32_t length = load_chunk(disc, number);
        if (length <= within) break;
        size_t take = length - within;
        if (take > requested - done) take = requested - done;
        if (take > disc->length - disc->position) take = (size_t)(disc->length - disc->position);
        memcpy(out + done, disc->chunk + within, take);
        done += take;
        disc->position += take;
    }
    return done;
}

static void RC_CCONV disc_seek(void *handle, int64_t offset, int origin) {
    texel_disc *disc = handle;
    if (!disc) return;
    int64_t base = origin == SEEK_END ? (int64_t)disc->length : origin == SEEK_CUR ? (int64_t)disc->position : 0;
    int64_t target = base + offset;
    disc->position = target < 0 ? 0 : (uint64_t)target;
}

static int64_t RC_CCONV disc_tell(void *handle) {
    texel_disc *disc = handle;
    return disc ? (int64_t)disc->position : 0;
}

static void RC_CCONV disc_close(void *handle) { free_disc(handle); }

void texel_cheevos_use_disc_reader(void) {
    rc_hash_filereader_t reader = { disc_open, disc_seek, disc_tell, disc_read, disc_close };
    rc_hash_init_custom_filereader(&reader);
}

// MARK: - For tests

void *texel_cheevos_disc_open(const char *path) { return disc_open(path); }
size_t texel_cheevos_disc_read(void *disc, uint64_t offset, void *buffer, size_t count) {
    disc_seek(disc, (int64_t)offset, SEEK_SET);
    return disc_read(disc, buffer, count);
}
uint64_t texel_cheevos_disc_length(void *disc) { return disc ? ((texel_disc *)disc)->length : 0; }
void texel_cheevos_disc_close(void *disc) { disc_close(disc); }
