#import <Foundation/Foundation.h>
#include <CommonCrypto/CommonDigest.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include "world_choice.h"
#include "roots.h"

static char instance[33];
static int identity_loaded, identity_present, identity_valid;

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

static int prepared_world(const char *root) {
    @autoreleasepool {
        FILE *marker = open_world_file(root, ".setup-combined.json");
        if (!marker) return reject("Combined preparation record missing or unreadable");
        char buffer[64 * 1024];
        size_t size = fread(buffer, 1, sizeof buffer, marker);
        int valid = feof(marker) && !ferror(marker);
        fclose(marker);
        if (!valid) return reject("invalid Combined preparation record");
        id record = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytes:buffer length:size]
                                                    options:0 error:NULL];
        id files = [record isKindOfClass:NSDictionary.class] ? record[@"files"] : nil;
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
    if (prepared_world(root)) return -1;
    // Feed the existing consumers and lock the atlas row before settings load.
    if (setenv("NFS_CARBON_TRACK_OVERLAY", root, 1) ||
        setenv("NFS_CARBON_ROUTE_SCALE", "1", 1) ||
        setenv("NFS_CARBON_MINIMAP", "atlas", 1) ||
        setenv("NFS_CARBON_C3_FOG", "on", 1))
        return reject("cannot configure Combined world");
    fprintf(stderr, "world choice: Combined root=%s\n", root);
    return 1;
}
