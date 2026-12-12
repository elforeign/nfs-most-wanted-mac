#include "host.h"
#include <math.h>
#include <stdlib.h>

#include "carbon_movie_fit.c"

enum { QUAD = 0x1000, DEVICE = 0x2000, VTABLE = 0x3000, EFFECT = 0x4000, STACK = 0x10000 };
enum { MOVIE_TEXTURE = 0xA97BF0, OTHER_TEXTURE = 0x8000 };
uint8_t *G;
static float vertices[4][8];
static unsigned draws;
static const char *test_name;

#define CHECK(pred) do { if (!(pred)) { \
    fprintf(stderr, "movie fit %s line %d: %s\n", test_name, __LINE__, #pred); exit(2); \
} } while (0)

static unsigned carbon_mode_index(void) { return 0; }
void widescreen_mode(int mode, uint32_t *w, uint32_t *h) {
    (void)mode;
    *w = 640;
    *h = 480;
}
int user32_notch_fill(void) { return 0; }
uint32_t call_guest(Cpu *c, uint32_t fn, int n, const uint32_t *args) {
    (void)c; (void)fn; (void)n; (void)args;
    abort();
}
#include "game_widescreen.h"

static void fe_scale(Cpu *c, float m[16]) {
    struct { const char *name; } matrix = {"WorldViewProj"}, *q = &matrix;
#include "game_frontend_matrix.h"
}
int carbon_splithud_transform(float *t) { (void)t; return 0; }
void carbon_splithud_clip(Cpu *c) { (void)c; abort(); }

void f_00714640(Cpu *c) { c->esp += 4; }
void f_007145F0(Cpu *c) { c->esp += 4; }
void f_007140F0(Cpu *c) { (void)c; abort(); }
void f_00714140(Cpu *c) { (void)c; abort(); }
void dispatch(Cpu *c, uint32_t target) {
    CHECK(arg(c, 0) == DEVICE);
    if (target == 1) {
        c->esp += 8;
    } else {
        CHECK(target == 2 && M32(c->esp) == 0x0071CDC8);
        CHECK(arg(c, 1) == 6 && arg(c, 2) == 2 && arg(c, 4) == 32);
        memcpy(vertices, G + arg(c, 3), sizeof vertices);
        ++draws;
        c->esp += 24;
    }
}

void f_0071C770(Cpu *c);
#include "native.inc"

static void draw(unsigned width, unsigned height, const char *movie, uint32_t texture,
                 float quad_width, float quad_height, int retail, int fe_caller) {
    M32(0x00AB06FCu) = width;
    M32(0x00AB0700u) = height;
    memset(G + 0xA97A88, 0, 64);
    strcpy((char *)G + 0xA97A88, movie);
    M16(texture + 0x28) = 1024;
    M16(texture + 0x2A) = 512;
    for (unsigned i = 0; i < 4; ++i) {
        uint32_t vertex = QUAD + 16 * i;
        int right = i == 1 || i == 2, bottom = i >= 2;
        MF32(vertex) = 320.0f + (right ? 0.5f : -0.5f) * quad_width;
        MF32(vertex + 4) = 240.0f + (bottom ? 0.5f : -0.5f) * quad_height;
        MF32(vertex + 8) = 1.0f;
        MF32(QUAD + 0x40 + 8 * i) = (float)right;
        MF32(QUAD + 0x44 + 8 * i) = (float)bottom;
        M32(QUAD + 0x80 + 4 * i) = 0xFF123456u;
    }
    uint8_t before[0x94];
    memcpy(before, G + QUAD, sizeof before);
    Cpu c = {.esp = STACK, .cw = 0x37F, .ebx = 7, .esi = 8, .edi = 9, .ebp = 10};
    M32(STACK) = fe_caller ? 0x00584B8F : 0x00585478;
    M32(STACK + 4) = QUAD;
    M32(STACK + 8) = texture;
    M32(STACK + 12) = 0;
    draws = 0;
    if (retail) {
        carbon_orig_0071C770(&c);
    } else if (fe_caller) {
        f_0070EFB0(&c);
    } else {
        f_0071C770(&c);
    }
    CHECK(c.esp == STACK + (!retail && fe_caller ? 16 : 4));
    CHECK(c.ebx == 7 && c.esi == 8 && c.edi == 9 && c.ebp == 10);
    CHECK(draws == 1);
    CHECK(memcmp(before, G + QUAD, sizeof before) == 0);
}

static float edge_error(unsigned w, unsigned h, float left, float top, float right, float bottom,
                        float bar) {
    Cpu c = {0};
    float matrix[16] = {1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1};
    carbon_fe_scope = 1;
    fe_scale(&c, matrix);
    float error = 0.0f;
    for (unsigned i = 0; i < 4; ++i) {
        float x = (1.0f + vertices[i][0] * matrix[0]) * w * 0.5f;
        float picture_y = vertices[i][1] + bar * (vertices[3 - i][1] - vertices[i][1]);
        float y = (1.0f - picture_y * matrix[5]) * h * 0.5f;
        error = fmaxf(error, fabsf(x - (i == 1 || i == 2 ? right : left)));
        error = fmaxf(error, fabsf(y - (i >= 2 ? bottom : top)));
    }
    return error;
}

static float fitted(unsigned w, unsigned h, float left, float top, float right, float bottom) {
    draw(w, h, "ea_bumper_WS", MOVIE_TEXTURE, 930, 523, 1, 1);
    float retail_vertices[4][8];
    memcpy(retail_vertices, vertices, sizeof vertices);
    draw(w, h, "ea_bumper_WS", MOVIE_TEXTURE, 930, 523, 0, 1);
    for (unsigned i = 0; i < 4; ++i)
        CHECK(memcmp(&retail_vertices[i][2], &vertices[i][2], 6 * sizeof(float)) == 0);
    return edge_error(w, h, left, top, right, bottom, 0.0f);
}

static float opening_error(int retail) {
    /* FEAnyMovie keyframes and the capture's VP6 picture cut at rows 64 and 448. */
    const float bar = 64.0f / 512.0f;
    test_name = "career opening";
    draw(1920, 1080, "Seq01_Opening", MOVIE_TEXTURE, 930, 700, 1, 1);
    float retail_vertices[4][8];
    memcpy(retail_vertices, vertices, sizeof vertices);
    if (!retail) {
        draw(1920, 1080, "sEq01_oPening", MOVIE_TEXTURE, 930, 700, 0, 1);
        for (unsigned i = 0; i < 4; ++i)
            CHECK(memcmp(&retail_vertices[i][2], &vertices[i][2], 6 * sizeof(float)) == 0);
    }
    float wide = edge_error(1920, 1080, 0, 0, 1920, 1080, bar);
    draw(1440, 1080, "Seq01_Opening", MOVIE_TEXTURE, 640, 480, retail, 1);
    float standard = edge_error(1440, 1080, 0, 135, 1440, 945, bar);
    printf("opening 1920x1080 %.6f px, 1440x1080 %.6f px\n", wide, standard);
    CHECK(standard < 0.001f);
    return wide;
}

static void preserved(const char *name, unsigned w, uint32_t texture, float qw, float qh, int fe_caller) {
    test_name = name;
    draw(w, 1080, name, texture, qw, qh, 1, fe_caller);
    float expected[4][8];
    memcpy(expected, vertices, sizeof expected);
    draw(w, 1080, name, texture, qw, qh, 0, fe_caller);
    CHECK(memcmp(expected, vertices, sizeof expected) == 0);
}

int main(int argc, char **argv) {
    G = calloc(1, 0xC00000);
    if (!G) return 2;
#include "constants.inc"
    M8(0x00A63E24u) = 1;
    M32(0x00AB0ABCu) = DEVICE;
    M32(0x00AB0BA4u) = EFFECT;
    M32(EFFECT + 0x44) = DEVICE;
    M32(DEVICE) = VTABLE;
    M32(VTABLE + 0x104) = 1;
    M32(VTABLE + 0x14C) = 2;

    test_name = "wide bumper";
    float max_error;
    if (argc == 2 && !strcmp(argv[1], "retail")) {
        draw(1920, 1080, "ea_bumper_WS", MOVIE_TEXTURE, 930, 523, 1, 1);
        max_error = edge_error(1920, 1080, 0, 0, 1920, 1080, 0.0f);
    } else if (argc == 2 && !strcmp(argv[1], "opening-retail")) {
        max_error = opening_error(1);
    } else {
        max_error = fitted(1920, 1080, 0, 0, 1920, 1080);
        max_error = fmaxf(max_error, fitted(2560, 1440, 0, 0, 2560, 1440));
        max_error = fmaxf(max_error, fitted(3840, 2160, 0, 0, 3840, 2160));
        max_error = fmaxf(max_error, fitted(1440, 1080, 0, 135, 1440, 945));
        max_error = fmaxf(max_error, fitted(2560, 1080, 320, 0, 2240, 1080));
        preserved("EA_Bumper", 1440, MOVIE_TEXTURE, 640, 480, 1);
        preserved("EA_Bumper", 1920, MOVIE_TEXTURE, 930, 523, 1);
        preserved("Attract", 1920, MOVIE_TEXTURE, 930, 700, 1);
        preserved("EA_Bumper_WS_extra", 1920, MOVIE_TEXTURE, 930, 700, 1);
        preserved("EA_Bumper_WS", 1920, OTHER_TEXTURE, 226, 89, 1);
        preserved("EA_Bumper_WS", 1920, MOVIE_TEXTURE, 226, 89, 0);
        preserved("EA_Bumper_WS", 0, MOVIE_TEXTURE, 930, 523, 1);
        preserved("Seq01_Opening", 1440, MOVIE_TEXTURE, 640, 480, 1);
        preserved("Seq02_Busted", 1920, MOVIE_TEXTURE, 930, 700, 1);
        preserved("Seq01_Opening_extra", 1920, MOVIE_TEXTURE, 930, 700, 1);
        preserved("Seq01_Opening", 1920, OTHER_TEXTURE, 930, 700, 1);
        preserved("Seq01_Opening", 1920, MOVIE_TEXTURE, 930, 700, 0);
        puts("12 controls preserve all vertices");
        max_error = fmaxf(max_error, opening_error(0));
    }
    printf("max edge error %.6f px\n", max_error);
    free(G);
    return max_error > 1.0f;
}
