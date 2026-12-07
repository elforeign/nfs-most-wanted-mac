// Persistent per-product publisher trust shared with setup_kit/update_manifest.py.
#ifndef PUB_UPDATE_TRUST_H
#define PUB_UPDATE_TRUST_H
#import <Foundation/Foundation.h>
#include <sys/file.h>
#include "pub_update_manifest.h"
#include "pub_update_write.h"

static inline NSString *PUTrustSupport(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/NFSMW-Setup"];
}

static inline BOOL PUTrustPrivate(int fd, BOOL directory) {
    struct stat st;
    return !fstat(fd, &st) && st.st_uid == geteuid() && !(st.st_mode & 077) &&
        (directory ? S_ISDIR(st.st_mode) : S_ISREG(st.st_mode) && st.st_nlink == 1);
}

static inline BOOL PUTrustRead(int directory, NSString *name, const char *product, PUMTrust *state) {
    int fd = openat(directory, name.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) return errno == ENOENT;
    char bytes[PUM_MANIFEST_MAX + 1];
    size_t length = 0;
    BOOL ok = PUTrustPrivate(fd, NO);
    while (ok && length < sizeof bytes) {
        ssize_t count = read(fd, bytes + length, sizeof bytes - length);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) { ok = count == 0; break; }
        length += (size_t)count;
    }
    close(fd);
    if (!ok || length > PUM_MANIFEST_MAX) return NO;
    char buffer[PUM_MANIFEST_MAX], *lines[4];
    unsigned count = pum_lines(bytes, length, buffer, lines, 4);
    return count >= 3 && !strcmp(lines[0], "NFS-UPDATE-STATE-1") &&
        !strncmp(lines[1], "product=", 8) && !strcmp(lines[1] + 8, product) &&
        !strncmp(lines[2], "sequence=", 9) && pum_decimal(lines[2] + 9, UINT64_MAX, &state->sequence) &&
        state->sequence && (count == 3 || (!strncmp(lines[3], "retire=", 7) &&
                                            pum_retire_parse(lines[3] + 7, &state->retired)));
}

static inline BOOL PUTrustWrite(int directory, NSString *name, const char *product, const PUMTrust *state) {
    char retired[PUM_RETIRE_WIRE_MAX];
    if (!pum_retire_format(&state->retired, retired)) return NO;
    NSString *body = [NSString stringWithFormat:@"NFS-UPDATE-STATE-1\nproduct=%s\nsequence=%" PRIu64 "\n",
                      product, state->sequence];
    if (state->retired.count) body = [body stringByAppendingFormat:@"retire=%s\n", retired];
    return PUReplaceFileAt(directory, name, [body dataUsingEncoding:NSASCIIStringEncoding], 0600);
}

// Authenticate before opening the trust store. Sequence and retirements advance
// atomically under the same lock in delivery, staging and launch. A legacy proof
// can read an atomic snapshot without creating trust state.
static inline const char *PUVerifyUpdateWithPins(NSData *raw, NSData *sig, const char *repo,
        const char *product, const char *tag, PUMManifest *out, NSString *support,
        const uint8_t *const *pins, size_t pinCount, BOOL requireSequence) {
    static const char *const stateError =
        "Cannot access the saved update trust state. Check Application Support permissions.";
    memset(out, 0, sizeof *out);
    PUMManifest proof;
    char signer[65];
    const char *error = pum_authenticate(raw.bytes, raw.length, sig.bytes, sig.length,
        repo, product, tag, &proof, pins, pinCount, signer);
    if (error) return error;
    if (requireSequence && !proof.sequence) return "The sequenced update manifest has no release sequence.";

    NSString *folder = [support stringByAppendingPathComponent:@"update-trust"];
    if (proof.sequence && ![NSFileManager.defaultManager createDirectoryAtPath:folder
            withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions:@0700} error:NULL])
        return stateError;

    PUMTrust state = {0};
    int directory = open(folder.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (directory < 0) {
        if (errno != ENOENT || proof.sequence) return stateError;
        error = pum_accept(&proof, signer, &state, pum_now());
        if (!error) *out = proof;
        return error;
    }
    int lock = -1;
    NSString *name = [NSString stringWithFormat:@"%s.state", product];
    error = stateError;
    if (!PUTrustPrivate(directory, YES)) goto done;
    if (proof.sequence) {
        NSString *lockName = [NSString stringWithFormat:@"%s.lock", product];
        lock = openat(directory, lockName.fileSystemRepresentation,
                      O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0600);
        if (lock < 0 || !PUTrustPrivate(lock, NO) || flock(lock, LOCK_EX)) goto done;
    }
    if (!PUTrustRead(directory, name, product, &state)) goto done;
    uint64_t sequence = state.sequence;
    unsigned retired = state.retired.count;
    error = pum_accept(&proof, signer, &state, pum_now());
    if (!error && (state.sequence != sequence || state.retired.count != retired) &&
        !PUTrustWrite(directory, name, product, &state)) error = stateError;
    if (!error) *out = proof;
done:
    if (lock >= 0) close(lock);
    close(directory);
    return error;
}

static inline const char *PUVerifyUpdate(NSData *raw, NSData *sig, const char *repo,
        const char *product, const char *tag, PUMManifest *out, NSString *support, BOOL requireSequence) {
    return PUVerifyUpdateWithPins(raw, sig, repo, product, tag, out, support, PUM_PINS, 2, requireSequence);
}
#endif
