#import <Foundation/Foundation.h>
#include <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "world_choice.h"
#include "roots.h"

static char instance[33];
static int identity_loaded, identity_present, identity_valid;
static CarbonC3FogInputs c3_fog;
static int c3_fog_ready;

const CarbonC3FogInputs *world_choice_c3_fog(void) {
    return c3_fog_ready ? &c3_fog : NULL;
}

static void load_identity(void) {
    if (identity_loaded) return;
    identity_loaded = 1;
    @autoreleasepool {
        NSBundle *bundle = NSBundle.mainBundle;
        id token = [bundle objectForInfoDictionaryKey:@"NFSInstanceID"];
        id profile = [bundle objectForInfoDictionaryKey:@"NFSProfile"];
        identity_present = token != nil || profile != nil;
        if (![token isKindOfClass:NSString.class] ||
            ![profile isKindOfClass:NSString.class] || ![profile isEqual:@"Combined"]) return;
        const char *text = [token UTF8String];
        if (!text || strlen(text) != 32 || strspn(text, "0123456789abcdef") != 32) return;
        memcpy(instance, text, sizeof instance);
        identity_valid = 1;
    }
}

const char *world_choice_profile(void) {
    load_identity();
    return identity_valid ? "Combined" : NULL;
}

static int reject(const char *reason) {
    fprintf(stderr, "world choice: %s\n", reason);
    return -1;
}

// Do not accept duplicate/truncated identity fields or silently use another
// profile's manifest. Other roots remain the ordinary roots.h consumer's job.
static int read_choice(const char *path, char *root, char *token, char *profile) {
    int fd = path ? open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC) : -1;
    struct stat st;
    FILE *file = NULL;
    if (fd >= 0) {
        if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_size <= 65536)
            file = fdopen(fd, "r");
        if (!file) close(fd);
    }
    if (!file) return reject("Combined manifest missing or unreadable");
    char line[8192];
    unsigned seen = 0;
    int bad = 0;
    size_t bytes = 0;
    while (fgets(line, sizeof line, file)) {
        bytes += strlen(line);
        if (bytes > 65536 || (!strchr(line, '\n') && !feof(file))) { bad = 1; break; }
        if (line[0] == '#') continue;
        char *eq = strchr(line, '=');
        if (!eq) continue;
        *eq++ = 0;
        for (char *end = line + strlen(line); end > line && (end[-1] == ' ' || end[-1] == '\t'); ) *--end = 0;
        eq[strcspn(eq, "\r\n")] = 0;
        char *out = NULL;
        size_t size = 0;
        unsigned bit = 0;
        if (!strcmp(line, "combined_root")) { out = root; size = PATH_MAX; bit = 1; }
        if (!strcmp(line, "instance_id")) { out = token; size = 33; bit = 2; }
        if (!strcmp(line, "profile")) { out = profile; size = 32; bit = 4; }
        if (!out) continue;
        if ((seen & bit) || !*eq || strlen(eq) >= size) { bad = 1; break; }
        seen |= bit;
        strcpy(out, eq);
    }
    if (ferror(file)) bad = 1;
    fclose(file);
    if (bad) return reject("invalid Combined manifest");
    if (seen != 7 || !identity_valid || strcmp(token, instance) || strcmp(profile, "Combined"))
        return reject("Combined manifest instance/profile does not match this app");
    return 1;
}

static FILE *open_world_file(const char *root, const char *name) {
    char path[PATH_MAX];
    int n = snprintf(path, sizeof path, "%s/%s", root, name);
    if (n < 0 || n >= (int)sizeof path) return NULL;
    int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return NULL;
    struct stat st;
    FILE *file = NULL;
    if (!fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_size > 0)
        file = fdopen(fd, "rb");
    if (!file) close(fd);
    return file;
}

static int matches_digest(FILE *file, id expected) {
    if (![expected isKindOfClass:NSString.class] || [expected length] != 64) return 0;
    CC_SHA256_CTX sha;
    unsigned char buffer[64 * 1024], digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Init(&sha);
    size_t count;
    while ((count = fread(buffer, 1, sizeof buffer, file)) != 0)
        CC_SHA256_Update(&sha, buffer, (CC_LONG)count);
    if (ferror(file)) return 0;
    CC_SHA256_Final(digest, &sha);
    char hex[2 * sizeof digest + 1];
    for (size_t i = 0; i < sizeof digest; ++i) snprintf(hex + 2 * i, 3, "%02x", digest[i]);
    return [expected isEqualToString:@(hex)];
}

static int fog_values(id array, float *out, NSUInteger count) {
    if (![array isKindOfClass:NSArray.class] || [array count] != count) return 0;
    for (NSUInteger i = 0; i < count; ++i) {
        id value = array[i];
        if (![value isKindOfClass:NSNumber.class] ||
            CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return 0;
        out[i] = [value floatValue];
        if (!isfinite(out[i])) return 0;
    }
    return 1;
}

static int fog_range(float value, float low, float high) {
    return value >= low && value <= high;
}

static int read_c3_fog(id fog) {
    if (![fog isKindOfClass:NSDictionary.class]) return 0;
    id profiles = fog[@"profiles"];
    if (![profiles isKindOfClass:NSArray.class] || [profiles count] != C3_FOG_PROFILE_COUNT) return 0;
    CarbonC3FogInputs inputs;
    for (NSUInteger i = 0; i < C3_FOG_PROFILE_COUNT; ++i) {
        float v[11];
        if (!fog_values(profiles[i], v, 11)) return 0;
        CarbonC3FogProfile *p = &inputs.profiles[i];
        for (unsigned k = 0; k < 3; ++k) {
            p->haze[k] = v[k];
            p->sky[k] = v[k + 3];
            if (!fog_range(p->haze[k], 0, 1) || !fog_range(p->sky[k], 0, 1) ||
                p->haze[k] + p->sky[k] < 1e-6f) return 0;
        }
        if (!fog_range(v[6], 1e-4f, 1e4f) || !fog_range(v[7], 0, 100) ||
            !fog_range(v[8], 0, 100) || !fog_range(v[9], 0, 100) ||
            !fog_range(v[10], -1, 1)) return 0;
        p->distance_scale = v[6];
        p->haze_scale = v[7];
        p->sky_scale = v[8];
        p->scatter = v[9];
        p->falloff = v[10];
    }
    float optics[5];
    if (!fog_values(fog[@"optics"], optics, 5) ||
        !fog_range(optics[0], 1e-8f, optics[1]) || optics[1] > 1 ||
        !fog_range(optics[2], 0, 1) || optics[2] == 0 ||
        !fog_range(optics[3], 0, 1) || optics[3] == 0 ||
        !fog_range(optics[4], 1, 1e6f)) return 0;
    inputs.beta_min = optics[0];
    inputs.beta_max = optics[1];
    inputs.mie_phase = optics[2];
    inputs.rayleigh_phase = optics[3];
    inputs.distance_cap = optics[4];
    c3_fog = inputs;
    return 1;
}

// Original atlas overlays without calibration retain their crossing placement.
static CarbonMapRect map_rect = {1.089223904, -.145743989, 2.146260734, .911292841};

CarbonMapRect world_choice_map_rect(void) { return map_rect; }

static void read_map_rect(const char *root) {
    FILE *file = open_world_file(root, "calibration.json");
    if (!file) return;
    char bytes[64 * 1024];
    size_t n = fread(bytes, 1, sizeof bytes, file);
    int ok = feof(file) && !ferror(file);
    fclose(file);
    if (!ok) return;
    id atlas = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:bytes length:n]
                                            options:0 error:NULL];
    if (![atlas isKindOfClass:NSDictionary.class] || ![atlas[@"layout"] isEqual:@"shared"]) return;
    id shift = atlas[@"shift_physics_xz"];
    if (![shift isKindOfClass:NSArray.class] || [shift count] != 2 ||
        ![shift[0] isKindOfClass:NSNumber.class] || ![shift[1] isKindOfClass:NSNumber.class]) return;
    double x = [shift[0] doubleValue], z = [shift[1] doubleValue];
    // TrackInfo +AC/+B0/+B4 = 105/-4150/6300. Physics Z goes right, X goes down.
    const double side = 6659.33203125;
    double left = (-1224.889404296875 + z - 105) / 6300;
    double top = (1591.1448974609375 - side + x + 4150) / 6300;
    if (isfinite(left) && isfinite(top) && fabs(left) < 4 && fabs(top) < 4)
        map_rect = (CarbonMapRect){left, top, left + side/6300, top + side/6300};
}

static int prepared_world(const char *root, int combined) {
    @autoreleasepool {
        read_map_rect(root);
        FILE *marker = open_world_file(root, ".setup-combined.json");
        if (!marker) return combined ? reject("Combined preparation record missing or unreadable") : 0;
        char buffer[64 * 1024];
        size_t size = fread(buffer, 1, sizeof buffer, marker);
        int valid = feof(marker) && !ferror(marker);
        fclose(marker);
        if (!valid) return combined ? reject("invalid Combined preparation record") : 0;
        id record = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buffer length:size]
                                                    options:0 error:NULL];
        if (![record isKindOfClass:NSDictionary.class])
            return combined ? reject("invalid Combined preparation record") : 0;
        id fog = record[@"c3_fog"];
        if (!combined) {
            c3_fog_ready = read_c3_fog(fog);
            return 0;
        }
        id files = record[@"files"];
        if (![files isKindOfClass:NSDictionary.class]) return reject("invalid Combined preparation record");

        const char *names[] = {
            "TRACKS/L5RA.BUN", "TRACKS/STREAML5RA.BUN",
            "TRACKS/L5RA/MINI_MAP_CASINOTOWN_LOCKED.bin",
            "TRACKS/L5RA/MINI_MAP_CASINOTOWN_UNLOCKED.bin"
        };
        for (size_t i = 0; i < sizeof names / sizeof names[0]; ++i) {
            FILE *file = open_world_file(root, names[i]);
            int ok = file && matches_digest(file, files[@(names[i])]);
            if (file) fclose(file);
            if (!ok) {
                fprintf(stderr, "world choice: missing or mismatched prepared file %s\n", names[i]);
                return -1;
            }
        }
        // Older prepared worlds can still launch. Setup supplies fog when rebuilt.
        if (fog || record[@"schema"]) {
            if (!read_c3_fog(fog)) return reject("invalid Combined fog inputs");
            c3_fog_ready = 1;
        }
    }
    return 0;
}

int world_choice_check_profile(void) {
    load_identity();
    if (!identity_present) return 0;
    if (!identity_valid) return reject("invalid Combined bundle identity");
    // A profile directory redirected to the standalone save folder would break
    // the fresh-profile boundary even with a matching manifest.
    char data[PATH_MAX];
    const char *scratch = getenv("BOOT_USERDATA"), *home = getenv("HOME");
    int n = scratch && *scratch ? snprintf(data, sizeof data, "%s/Combined", scratch) :
        snprintf(data, sizeof data, "%s/Library/Application Support/NFSMW-port/Combined", home ? home : "/tmp");
    struct stat st;
    if (n < 0 || n >= (int)sizeof data ||
        (lstat(data, &st) ? errno != ENOENT : !S_ISDIR(st.st_mode)))
        return reject("Combined profile must be its own directory");
    return 1;
}

int world_choice_init(void) {
    int status = world_choice_check_profile();
    c3_fog_ready = 0;
    if (status == 0) {
        const char *overlay = getenv("NFS_CARBON_TRACK_OVERLAY");
        if (overlay && *overlay) prepared_world(overlay, 0);
    }
    if (status <= 0) return status;
    char root[PATH_MAX] = "", token[33] = "", profile[32] = "";
    int selected = read_choice(roots_file_(), root, token, profile);
    if (selected <= 0) return selected;
    if (roots_exported()) {
        char resolved[PATH_MAX];
        if (!bundle_root_value(root, resolved, sizeof resolved)) return reject("invalid embedded Combined root");
        strcpy(root, resolved);
    }
    if (root[0] != '/') return reject("Combined world root must be absolute");
    if (prepared_world(root, 1)) return -1;
    // Feed the existing consumers and lock the atlas row before settings load.
    if (setenv("NFS_CARBON_TRACK_OVERLAY", root, 1) ||
        setenv("NFS_CARBON_ROUTE_SCALE", "1", 1) ||
        setenv("NFS_CARBON_MINIMAP", "atlas", 1) ||
        setenv("NFS_CARBON_C3_FOG", "on", 1))
        return reject("cannot configure Combined world");
    fprintf(stderr, "world choice: Combined root=%s\n", root);
    return 1;
}
