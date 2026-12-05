/* Signed update wire format and admission primitives. Link Security and
 * CoreFoundation. Use PUVerifyUpdate for persistent client admission, then
 * verify both assets before using them. pum_parse only checks the wire schema.
 * Sequenced manifests append sequence, then optional expires (UTC Unix
 * seconds) and retire (sorted comma-separated SHA-256 key fingerprints).
 * Wire integers are canonical decimal; sizes are positive uint64, version parts
 * are uint32. Digests are exactly 64 lowercase hex characters. */
#ifndef PUB_UPDATE_MANIFEST_H
#define PUB_UPDATE_MANIFEST_H
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <CommonCrypto/CommonDigest.h>
#include <inttypes.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include "pub_update_keys.h"

#define PUM_MANIFEST_MAX 4096
#define PUM_SIGNATURE_MAX 80
#define PUM_VERSION_MAX 43
#define PUM_RETIRE_MAX 32
#define PUM_RETIRE_WIRE_MAX (65 * PUM_RETIRE_MAX)

typedef struct {
    char name[128];
    uint64_t bytes;
    char sha256[65];
} PUMAsset;
typedef struct {
    unsigned count;
    char ids[PUM_RETIRE_MAX][65];
} PUMRetired;
typedef struct {
    char repo[128], product[16], version[PUM_VERSION_MAX + 1], tag[PUM_VERSION_MAX + 2];
    PUMAsset dmg, checksum;
    uint64_t sequence, expires;
    PUMRetired retired;
} PUMManifest;
typedef struct {
    uint64_t sequence;
    PUMRetired retired;
} PUMTrust;

static inline int pum_decimal(const char *s, uint64_t maximum, uint64_t *out) {
    if (!s || !*s || (s[0] == '0' && s[1])) return 0;
    uint64_t value = 0;
    for (; *s; ++s) {
        if (*s < '0' || *s > '9') return 0;
        unsigned digit = (unsigned)(*s - '0');
        if (value > (maximum - digit) / 10) return 0;
        value = value * 10 + digit;
    }
    *out = value;
    return 1;
}

static inline int pum_version_parts(const char *s, uint32_t out[4]) {
    if (!s || !out) return 0;
    memset(out, 0, 4 * sizeof *out);
    unsigned count = 0;
    while (*s) {
        char part[11];
        size_t n = 0;
        while (*s && *s != '.') {
            if (n == sizeof part - 1) return 0;
            part[n++] = *s++;
        }
        part[n] = 0;
        uint64_t value;
        if (count == 4 || !pum_decimal(part, UINT32_MAX, &value)) return 0;
        out[count++] = (uint32_t)value;
        if (*s == '.' && !*++s) return 0;
    }
    return count >= 2;
}

/* An invalid version is not an ordering result. Missing parts compare as zero. */
static inline int pum_compare_versions(const char *a, const char *b, int *order) {
    uint32_t x[4], y[4];
    if (!order || !pum_version_parts(a, x) || !pum_version_parts(b, y)) return 0;
    *order = 0;
    for (unsigned i = 0; i < 4; ++i) {
        if (x[i] != y[i]) { *order = x[i] < y[i] ? -1 : 1; break; }
    }
    return 1;
}

static inline int pum_copy(char *out, size_t cap, const char *s) {
    size_t n = strlen(s);
    if (n >= cap) return 0;
    memcpy(out, s, n + 1);
    return 1;
}

static inline int pum_hex(const char *s) {
    if (!s || strlen(s) != 64) return 0;
    for (unsigned i = 0; i < 64; ++i)
        if (!((s[i] >= '0' && s[i] <= '9') || (s[i] >= 'a' && s[i] <= 'f'))) return 0;
    return 1;
}

/* Retirements use SHA-256 of the raw 65-byte X9.63 public point. Store
 * fingerprints rather than slots so changing a pin slot cannot revive a key. */
static inline void pum_key_id(const uint8_t *pin, char out[65]) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(pin, 65, digest);
    for (unsigned i = 0; i < sizeof digest; ++i) snprintf(out + i * 2, 3, "%02x", digest[i]);
}

static inline int pum_retire_parse(char *text, PUMRetired *out) {
    char *next;
    do {
        next = strchr(text, ',');
        if (next) *next++ = 0;
        unsigned index = out->count;
        if (index == PUM_RETIRE_MAX || !pum_hex(text) ||
            (index && strcmp(out->ids[index - 1], text) >= 0)) return 0;
        memcpy(out->ids[index], text, 65);
        ++out->count;
        text = next;
    } while (text);
    return 1;
}

static inline int pum_retire_format(const PUMRetired *list, char out[PUM_RETIRE_WIRE_MAX]) {
    if (list->count > PUM_RETIRE_MAX) return 0;
    for (unsigned i = 0; i < list->count; ++i) {
        if (list->ids[i][64] || !pum_hex(list->ids[i]) ||
            (i && strcmp(list->ids[i - 1], list->ids[i]) >= 0)) return 0;
        memcpy(out + 65 * i, list->ids[i], 64);
        out[65 * i + 64] = ',';
    }
    out[list->count ? 65 * list->count - 1 : 0] = 0;
    return 1;
}

static inline unsigned pum_lines(const void *raw, size_t length, char *buffer,
                                 char **lines, unsigned cap) {
    if (!raw || !length || ((const char *)raw)[length - 1] != '\n') return 0;
    memcpy(buffer, raw, length);
    unsigned count = 0;
    char *start = buffer;
    for (size_t i = 0; i < length; ++i) {
        if (buffer[i] == '\n') {
            if (count == cap) return 0;
            buffer[i] = 0;
            lines[count++] = start;
            start = buffer + i + 1;
        } else if ((unsigned char)buffer[i] < 32 || (unsigned char)buffer[i] > 126) return 0;
    }
    return count;
}

static inline int pum_parse_asset(char *s, const char *expected, PUMAsset *out) {
    char *size = strchr(s, '|');
    if (!size) return 0;
    *size++ = 0;
    char *hash = strchr(size, '|');
    if (!hash) return 0;
    *hash++ = 0;
    return !strcmp(s, expected) && pum_copy(out->name, sizeof out->name, s) &&
        pum_decimal(size, UINT64_MAX, &out->bytes) && out->bytes > 0 &&
        pum_hex(hash) && pum_copy(out->sha256, sizeof out->sha256, hash);
}

/* Bind all three expectations to trusted caller constants / the requested tag.
 * Recognized products: mw and carbon, with their fixed repository and asset names.
 * On failure out is cleared, so a previous successful parse cannot survive. */
static inline int pum_parse(const void *raw, size_t length, const char *repo,
                            const char *product, const char *tag, PUMManifest *out) {
    if (!out) return 0;
    memset(out, 0, sizeof *out);
    if (length > PUM_MANIFEST_MAX || !repo || !product || !tag) return 0;
    char buffer[PUM_MANIFEST_MAX], *lines[10];
    unsigned count = pum_lines(raw, length, buffer, lines, 10);
    if (count < 7 || strcmp(lines[0], "NFS-UPDATE-1")) return 0;
    static const char *const prefixes[6] = {"repo=", "product=", "version=", "tag=", "dmg=", "checksum="};
    for (unsigned i = 0; i < 6; ++i) {
        size_t n = strlen(prefixes[i]);
        if (strncmp(lines[i + 1], prefixes[i], n)) return 0;
        lines[i + 1] += n;
    }
    if (strcmp(lines[1], repo) || strcmp(lines[2], product) || strcmp(lines[4], tag)) return 0;
    const char *fixed_repo, *asset_prefix;
    if (!strcmp(product, "mw")) {
        fixed_repo = "elforeign/nfs-most-wanted-mac"; asset_prefix = "NFS-Most-Wanted-Native-Setup";
    } else if (!strcmp(product, "carbon")) {
        fixed_repo = "elforeign/nfs-carbon-mac"; asset_prefix = "NFS-Carbon-Native-Setup";
    } else return 0;
    uint32_t parts[4];
    if (strcmp(repo, fixed_repo) || !pum_version_parts(lines[3], parts) ||
        lines[4][0] != 'v' || strcmp(lines[4] + 1, lines[3])) return 0;
    PUMManifest parsed = {0};
    char dmg[128], checksum[128];
    int n = snprintf(dmg, sizeof dmg, "%s-v%s.dmg", asset_prefix, lines[3]);
    if (n < 0 || (size_t)n >= sizeof dmg) return 0;
    n = snprintf(checksum, sizeof checksum, "%s.sha256", dmg);
    if (n < 0 || (size_t)n >= sizeof checksum) return 0;
    if (!pum_copy(parsed.repo, sizeof parsed.repo, lines[1]) ||
        !pum_copy(parsed.product, sizeof parsed.product, lines[2]) ||
        !pum_copy(parsed.version, sizeof parsed.version, lines[3]) ||
        !pum_copy(parsed.tag, sizeof parsed.tag, lines[4]) ||
        !pum_parse_asset(lines[5], dmg, &parsed.dmg) ||
        !pum_parse_asset(lines[6], checksum, &parsed.checksum)) return 0;
    unsigned next = 7;
    if (next < count) {
        if (strncmp(lines[next], "sequence=", 9) ||
            !pum_decimal(lines[next] + 9, UINT64_MAX, &parsed.sequence) ||
            !parsed.sequence) return 0;
        ++next;
    }
    if (next < count && !strncmp(lines[next], "expires=", 8)) {
        if (!pum_decimal(lines[next++] + 8, UINT64_MAX, &parsed.expires) || !parsed.expires) return 0;
    }
    if (next < count && !strncmp(lines[next], "retire=", 7)) {
        if (!pum_retire_parse(lines[next++] + 7, &parsed.retired)) return 0;
    }
    if (next != count) return 0;
    *out = parsed;
    return 1;
}

/* Writes exactly the signed wire bytes; length excludes the convenience NUL.
 * cap includes that NUL. Invalid structs and insufficient capacity fail closed. */
static inline int pum_serialize(const PUMManifest *m, char *out, size_t cap, size_t *length) {
    if (length) *length = 0;
    if (!m || !out || !cap || !length) return 0;
    out[0] = 0;
#define PUM_TERMINATED(field) (memchr(m->field, 0, sizeof m->field) != NULL)
    if (!PUM_TERMINATED(repo) || !PUM_TERMINATED(product) || !PUM_TERMINATED(version) ||
        !PUM_TERMINATED(tag) || !PUM_TERMINATED(dmg.name) || !PUM_TERMINATED(dmg.sha256) ||
        !PUM_TERMINATED(checksum.name) || !PUM_TERMINATED(checksum.sha256)) return 0;
#undef PUM_TERMINATED
    char wire[PUM_MANIFEST_MAX + 1], retired[PUM_RETIRE_WIRE_MAX];
    if ((!m->sequence && (m->expires || m->retired.count)) ||
        !pum_retire_format(&m->retired, retired)) return 0;
    int n = snprintf(wire, sizeof wire,
        "NFS-UPDATE-1\nrepo=%s\nproduct=%s\nversion=%s\ntag=%s\ndmg=%s|%" PRIu64 "|%s\nchecksum=%s|%" PRIu64 "|%s\n",
        m->repo, m->product, m->version, m->tag, m->dmg.name, m->dmg.bytes, m->dmg.sha256,
        m->checksum.name, m->checksum.bytes, m->checksum.sha256);
    if (n < 0 || (size_t)n >= sizeof wire) return 0;
    char sequence[32] = "", expires[32] = "";
    if (m->sequence) snprintf(sequence, sizeof sequence, "sequence=%" PRIu64 "\n", m->sequence);
    if (m->expires) snprintf(expires, sizeof expires, "expires=%" PRIu64 "\n", m->expires);
    int extra = snprintf(wire + n, sizeof wire - (size_t)n, "%s%s%s%s%s", sequence, expires,
        m->retired.count ? "retire=" : "", retired, m->retired.count ? "\n" : "");
    if (extra < 0 || (size_t)extra >= sizeof wire - (size_t)n) return 0;
    n += extra;
    PUMManifest checked;
    if ((size_t)n >= cap ||
        !pum_parse(wire, (size_t)n, m->repo, m->product, m->tag, &checked)) return 0;
    memcpy(out, wire, (size_t)n + 1); *length = (size_t)n;
    return 1;
}

/* X9.63 uncompressed P-256 public points. Skip unset/invalid slots; a signature
 * must verify under an actual pinned key. Test fixtures may supply scratch keys. */
static inline const uint8_t *pum_signing_pin(const void *raw, size_t length,
        const void *signature, size_t signature_length, const uint8_t *const *pins, size_t pin_count) {
    if (!raw || !length || length > PUM_MANIFEST_MAX || !signature || !signature_length ||
        signature_length > PUM_SIGNATURE_MAX || !pins || !pin_count) return 0;
    CFDataRef message = CFDataCreate(NULL, raw, (CFIndex)length);
    CFDataRef sig = CFDataCreate(NULL, signature, (CFIndex)signature_length);
    if (!message || !sig) {
        if (message) CFRelease(message);
        if (sig) CFRelease(sig);
        return 0;
    }
    const void *keys[] = {kSecAttrKeyType, kSecAttrKeyClass};
    const void *values[] = {kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClassPublic};
    CFDictionaryRef attrs = CFDictionaryCreate(NULL, keys, values, 2,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    const uint8_t *signer = NULL;
    for (size_t i = 0; attrs && i < pin_count && !signer; ++i) {
        if (!pins[i] || pins[i][0] != 0x04) continue;  /* includes both all-zero unset pins */
        CFDataRef point = CFDataCreate(NULL, pins[i], 65);
        CFErrorRef error = NULL;
        SecKeyRef key = point ? SecKeyCreateWithData(point, attrs, &error) : NULL;
        if (error) { CFRelease(error); error = NULL; }
        if (key) {
            int valid;
            valid = SecKeyVerifySignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256,
                                          message, sig, &error);
            if (valid) signer = pins[i];
            if (error) CFRelease(error);
            CFRelease(key);
        }
        if (point) CFRelease(point);
    }
    if (attrs) CFRelease(attrs);
    CFRelease(sig); CFRelease(message);
    return signer;
}

static inline int pum_verify_signature(const void *raw, size_t length,
                                        const void *signature, size_t signature_length) {
    return pum_signing_pin(raw, length, signature, signature_length, PUM_PINS, 2) != NULL;
}

static inline const char *pum_authenticate(const void *raw, size_t length, const void *signature,
        size_t signature_length, const char *repo, const char *product, const char *tag,
        PUMManifest *parsed, const uint8_t *const *pins, size_t pin_count, char signer[65]) {
    const uint8_t *pin;
    if (!pum_parse(raw, length, repo, product, tag, parsed) ||
        !(pin = pum_signing_pin(raw, length, signature, signature_length, pins, pin_count)))
        return "Release publisher signature or manifest is invalid.";
    pum_key_id(pin, signer);
    return NULL;
}

static inline int pum_retired(const PUMRetired *list, const char *signer) {
    for (unsigned i = 0; i < list->count; ++i)
        if (!strcmp(list->ids[i], signer)) return 1;
    return 0;
}

/* Apply the signed policy only after authentication. Update both parts of the
 * state together, and leave them untouched on every refusal. */
static inline const char *pum_accept(const PUMManifest *proof, const char *signer,
                                     PUMTrust *state, uint64_t now) {
    if (pum_retired(&state->retired, signer)) return "The release signing key has been retired.";
    if (proof->sequence < state->sequence) return "Update replay: the release sequence is older than one already verified.";
    if (proof->expires && now >= proof->expires) return "The signed update manifest has expired.";
    if (pum_retired(&proof->retired, signer)) return "A release signing key cannot retire its own key.";
    PUMRetired combined = {0};
    const PUMRetired *old = &state->retired, *new = &proof->retired;
    unsigned i = 0, j = 0;
    while (i < old->count || j < new->count) {
        if (combined.count == PUM_RETIRE_MAX) return "Too many retired release signing keys.";
        int order = i == old->count ? 1 : j == new->count ? -1 : strcmp(old->ids[i], new->ids[j]);
        const char *id = order <= 0 ? old->ids[i] : new->ids[j];
        memcpy(combined.ids[combined.count++], id, 65);
        if (order <= 0) ++i;
        if (order >= 0) ++j;
    }
    *state = (PUMTrust){.sequence = proof->sequence, .retired = combined};
    return NULL;
}

static inline uint64_t pum_now(void) {
    time_t now = time(NULL);
    return now < 0 ? UINT64_MAX : (uint64_t)now;
}

static inline const char *pum_admit_with_pins(const void *raw, size_t length, const void *signature, size_t signature_length,
        const char *repo, const char *product, const char *tag, PUMManifest *out,
        const uint8_t *const *pins, size_t pin_count, PUMTrust *state, uint64_t now) {
    if (!out || !state) return "Invalid update verification arguments.";
    memset(out, 0, sizeof *out);
    PUMManifest parsed;
    char signer[65];
    const char *error = pum_authenticate(raw, length, signature, signature_length, repo, product, tag,
                                        &parsed, pins, pin_count, signer);
    if (!error) error = pum_accept(&parsed, signer, state, now);
    if (!error) *out = parsed;
    return error;
}

static inline int pum_verify_with_pins(const void *raw, size_t length, const void *signature, size_t signature_length,
        const char *repo, const char *product, const char *tag, PUMManifest *out,
        const uint8_t *const *pins, size_t pin_count) {
    PUMTrust fresh = {0};
    return !pum_admit_with_pins(raw, length, signature, signature_length, repo, product, tag,
                                out, pins, pin_count, &fresh, pum_now());
}

static inline int pum_verify(const void *raw, size_t length, const void *signature, size_t signature_length,
                             const char *repo, const char *product, const char *tag, PUMManifest *out) {
    return pum_verify_with_pins(raw, length, signature, signature_length,
                               repo, product, tag, out, PUM_PINS, 2);
}

/* Also usable with a streaming downloader's independently computed size/hash. */
static inline int pum_asset_matches(const PUMAsset *asset, uint64_t size, const char *sha256) {
    return asset && asset->bytes == size && pum_hex(sha256) &&
        memchr(asset->sha256, 0, sizeof asset->sha256) && !strcmp(asset->sha256, sha256);
}

static inline int pum_verify_file(const PUMAsset *asset, const char *path) {
    if (!asset || !path) return 0;
    FILE *file = fopen(path, "rb");
    if (!file) return 0;
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
    uint64_t size = 0;
    unsigned char buffer[65536], digest[CC_SHA256_DIGEST_LENGTH];
    size_t count;
    int valid = 1;
    while ((count = fread(buffer, 1, sizeof buffer, file))) {
        if (count > UINT64_MAX - size) { valid = 0; break; }
        size += count;
        if (size > asset->bytes) { valid = 0; break; }
        CC_SHA256_Update(&ctx, buffer, (CC_LONG)count);
    }
    if (ferror(file)) valid = 0;
    if (fclose(file)) valid = 0;
    if (!valid) return 0;
    CC_SHA256_Final(digest, &ctx);
    char hex[65];
    for (unsigned i = 0; i < sizeof digest; ++i) snprintf(hex + i * 2, 3, "%02x", digest[i]);
    return pum_asset_matches(asset, size, hex);
}
#endif
