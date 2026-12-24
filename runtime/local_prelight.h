// Rockport scenery only. The file reader supplies the guest's copy of the
// stream. Never change the archive, the ray scene or a shared material.
#pragma once
#include "game_select.h"
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <unistd.h>

static int local_prelight_stream(const char *path) {
    const char *name = "STREAML2RA.BUN";
    size_t n = strlen(path), len = strlen(name);
    if (n < len ||
        (n > len && path[n-len-1] != '/' && path[n-len-1] != '\\')) return 0;
    if (strcasecmp(path+n-len,name)
#if NFS_GAME != NFS_GAME_MW
        && strcasecmp(path+n-len,"STREAML5RA.BUN")
#endif
    ) return 0;
    const char *mode = getenv("NFS_LOCAL_PRELIGHT");
    if (mode && (!strcasecmp(mode,"off") || !strcmp(mode,"0"))) return 0;
#if NFS_GAME != NFS_GAME_MW
    static int warned;
    if (!warned) fprintf(stderr, "local prelight: other game, leaving scenery unchanged\n");
    warned = 1;
    return 0;
#else
    return 1;
#endif
}

typedef struct {
    uint32_t key, offset, size, key_offset, vertices, stride;
    uint64_t fingerprint;
    unsigned char target, ranges[12][2]; // inclusive vertex-buffer indices
    uint32_t extra_vertices, extra_stride, extra_count; // optional complete second draw
} PrelightModel;

// Identity placements. The last strip crosses the tube at (3429,630).
// Match the adjoining lit wall / soffit there. Let that pool fall away
// before daylight rises to the darker of the two outside seam samples.
static unsigned char coast_prelight(const uint8_t *vertex) {
    float xyz[3];
    memcpy(xyz, vertex, sizeof xyz);
    float along = .972f*(3429-xyz[0]) + .235f*(630-xyz[1]);
    float peak = xyz[2] < -4 ? 100 : 82;
    float t = along < 40 ? 1-along/40 : (along-40)/20;
    if (t > 1) t = 1;
    return (unsigned char)(26.5f + ((along < 40 ? peak : 32)-26)*t*t*(3-2*t));
}

// Both sides of the fenced bend. Rise from 36 to 46, below the
// fence concrete (62–85). Repeated edge vertices share Y.
static unsigned char fence_prelight(const uint8_t *vertex) {
    float y;
    memcpy(&y, vertex + 4, sizeof y);
    float t = (y - 577) / 37;
    if (t <= 0) return 36;
    if (t >= 1) return 46;
    return (unsigned char)(36.5f + 10*t*t*(3-2*t));
}

static void prelight_vertex(const PrelightModel *m, const uint8_t *solid, unsigned pos,
                            off_t start, off_t end, uint8_t *data) {
    off_t rgb = m->offset + pos + 24;
    unsigned char target = m->target;
    if (!target)
        target = m->key == 0x822832b6 ? fence_prelight(solid+pos) : coast_prelight(solid+pos);
    for (int c=0; c<3; ++c)
        if (rgb+c >= start && rgb+c < end) data[rgb+c-start] = target;
}

static void local_prelight_read(int fd, off_t start, uint8_t *data, size_t length) {
#if NFS_GAME == NFS_GAME_MW
    // Absolute solid offsets in STREAML2RA. Fingerprint the entire solid
    // (including indices, normals and materials) before using draw offsets.
    static const PrelightModel models[] = {
        {0x38607a18,160614840,7756,40,1224,36,UINT64_C(0xce59fec9fd62f2e7),
         36,{{13,14},{16,40},{42,43},{47,47}},0,0,0}, // Rosewood shopping island
        {0xba804d9d,335019144,10692,40,1016,60,UINT64_C(0xb9b98c63895ad70b),
         28,{{93,113},{135,136},{140,143}},0,0,0}, // Point Camden, red house retaining boards
        {0x779c7bc3,304011696,10252,32,2568,36,UINT64_C(0x80a84df0d735449b),
         32,{{52,55},{83,86},{91,91},{94,94}},0,0,0}, // Frat House, below the fenced wall
        // Coast west mouth. Zero target selects the distance curve.
        {0x0cc775d7,416114064,10640,32,1648,36,UINT64_C(0xa3c8cc24cd0d8d97),
         0,{{34,35},{40,45},{50,51},{56,57},{60,66},{69,72},{75,78},{81,84},{192,245}},0,0,0},
        {0x0cec333a,434590056,10252,40,3608,36,UINT64_C(0x47cf2226c66d783c),
         0,{{26,27},{32,33},{35,36},{46,49},{136,140},{143,182}},1560,60,33},
        // R13. The first panel straddles two solids (second buffer in R0).
        {0x822832b5,416213168,4568,32,2000,36,UINT64_C(0x1258e5e3acc61e8f),
         36,{{9,9}},0,0,0},
        {0x822832b6,416217736,8660,40,1144,36,UINT64_C(0xdb1732af2790721b),
         0,{{3,3},{6,6},{9,10},{13,14},{17,18},{21,22},{25,26},{29,30},
            {33,34},{37,38},{41,41},{46,46}},0,0,0},
        // Highlands split. Both the concrete and its painted bevel are
        // within 35 cm of lit pavement/grass throughout. Scale the median
        // neighbour bake by the lane/concrete response at grazing light:
        // round(84 * 46.49 / 68.67). Keep both copies of the seam together.
        {0x31e8cd09,484658324,31520,44,5228,60,UINT64_C(0x50e5413cb6b9e30a),
         57,{{82,117}},13420,60,168},
    };
    static unsigned warned;
    if (start < 0) return;
    for (unsigned i=0; i<sizeof models/sizeof *models; ++i) {
        const PrelightModel *m = &models[i];
        off_t end = start + length;
        if (end <= m->offset || start >= m->offset + m->size) continue;
        // A block boundary may bisect a solid or even a colour. For split
        // reads verify against the same descriptor without moving its cursor.
        uint8_t scratch[31520];
        const uint8_t *solid;
        if (start <= m->offset && end >= m->offset + m->size)
            solid = data + (m->offset - start);
        else {
            if (m->size > sizeof scratch) goto skip;
            if (pread(fd,scratch,m->size,m->offset) != m->size) goto skip;
            off_t lo = start > m->offset ? start : m->offset;
            off_t hi = end < m->offset + m->size ? end : m->offset + m->size;
            if (memcmp(scratch + (lo-m->offset), data + (lo-start), hi-lo)) goto skip;
            solid = scratch;
        }
        uint32_t key;
        memcpy(&key,solid+m->key_offset,4);
        uint64_t hash = UINT64_C(14695981039346656037);
        for (unsigned j=0; j<m->size; ++j) hash = (hash ^ solid[j]) * UINT64_C(1099511628211);
        if (key != m->key || hash != m->fingerprint) goto skip;
        for (unsigned r=0; r<sizeof m->ranges/sizeof *m->ranges && m->ranges[r][1]; ++r)
            for (unsigned v=m->ranges[r][0]; v<=m->ranges[r][1]; ++v)
                prelight_vertex(m,solid,m->vertices+v*m->stride,start,end,data);
        for (unsigned v=0; v<m->extra_count; ++v)
            prelight_vertex(m,solid,m->extra_vertices+v*m->extra_stride,start,end,data);
        continue;
    skip:
        if (!(warned & (1u<<i)))
            fprintf(stderr,"local prelight: unknown solid %08x, leaving original colours\n",m->key);
        warned |= 1u<<i;
    }
#endif
}
