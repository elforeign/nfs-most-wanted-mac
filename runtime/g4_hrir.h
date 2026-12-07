// Measured SADIE II response, fractional delay and SRC shared by both renderers.
#ifndef G4_HRIR_H
#define G4_HRIR_H
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum {
    HEAD_RATE = 48000, HRIR_TAPS = 224, HEAD_FADE = 128, HEAD_TAIL = 512,
    HEAD_HISTORY = 256, DELAY_HISTORY = 128, RESAMPLE_TAPS = 32, DELAY_TAPS = 16,
    RESAMPLE_PHASES = 160, DELAY_PHASES = 256,
};

typedef struct {
    float direction[3], delay[2], fir[2][HRIR_TAPS];
} HrirVertex;
typedef struct { uint32_t index[3]; double inverse[3][3]; } HrirFace;
typedef struct {
    HrirVertex *vertices;
    HrirFace *faces;
    unsigned face_count;
} HrirMesh;

typedef struct { float fir[2][HRIR_TAPS]; double delay[2]; } HeadFilter;
_Static_assert(sizeof(HrirVertex) == (5 + 2 * HRIR_TAPS) * sizeof(float), "packed HRIR vertex");

static void hrir_free(HrirMesh *mesh) {
    free(mesh->vertices);
    free(mesh->faces);
    *mesh = (HrirMesh){0};
}

static HrirMesh hrir_load(const char *path) {
    HrirMesh mesh = {0};
    FILE *file = fopen(path, "rb");
    if (!file) return mesh;
    char magic[8];
    uint32_t header[4];
    if (!(fread(magic, 1, sizeof magic, file) == sizeof magic &&
            !memcmp(magic, "G4HRIR01", sizeof magic) && fread(header, sizeof *header, 4, file) == 4 &&
            header[0] == HEAD_RATE && header[1] == HRIR_TAPS &&
            header[2] >= 4 && header[2] <= 2048 && header[3] == 2 * header[2] - 4)) goto invalid;
    unsigned vertices = header[2], faces = header[3];
    mesh = (HrirMesh){calloc(vertices, sizeof *mesh.vertices), calloc(faces, sizeof *mesh.faces), faces};
    if (!(mesh.vertices && mesh.faces)) goto invalid;
    if (!(fread(mesh.vertices, sizeof *mesh.vertices, vertices, file) == vertices)) goto invalid;
    for (unsigned i = 0; i < vertices; ++i) {
        const HrirVertex *v = &mesh.vertices[i];
        double norm = 0;
        for (unsigned axis = 0; axis < 3; ++axis) norm += (double)v->direction[axis] * v->direction[axis];
        if (!(fabs(norm - 1) < 1e-5)) goto invalid;
        for (unsigned ear = 0; ear < 2; ++ear) {
            if (!(v->delay[ear] >= 8 && v->delay[ear] < DELAY_HISTORY - 16)) goto invalid;
            for (unsigned tap = 0; tap < HRIR_TAPS; ++tap)
                if (!(isfinite(v->fir[ear][tap]))) goto invalid;
        }
    }
    for (unsigned i = 0; i < faces; ++i) {
        HrirFace *face = &mesh.faces[i];
        if (!(fread(face->index, sizeof *face->index, 3, file) == 3)) goto invalid;
        for (unsigned j = 0; j < 3; ++j) {
            if (!(face->index[j] < vertices)) goto invalid;
        }
        const float *a = mesh.vertices[face->index[0]].direction;
        const float *b = mesh.vertices[face->index[1]].direction;
        const float *c = mesh.vertices[face->index[2]].direction;
        double determinant = 0;
        for (unsigned axis = 0; axis < 3; ++axis) {
            unsigned p = (axis + 1) % 3, q = (axis + 2) % 3;
            face->inverse[0][axis] = (double)b[p] * c[q] - (double)b[q] * c[p];
            face->inverse[1][axis] = (double)c[p] * a[q] - (double)c[q] * a[p];
            face->inverse[2][axis] = (double)a[p] * b[q] - (double)a[q] * b[p];
            determinant += a[axis] * face->inverse[0][axis];
        }
        if (!(fabs(determinant) > 1e-8)) goto invalid;
        for (unsigned row = 0; row < 3; ++row)
            for (unsigned axis = 0; axis < 3; ++axis) face->inverse[row][axis] /= determinant;
    }
    if (fgetc(file) != EOF || ferror(file)) goto invalid;
    if (fclose(file)) hrir_free(&mesh);
    return mesh;

invalid:
    fclose(file);
    hrir_free(&mesh);
    return mesh;
}

static bool head_filter(const HrirMesh *mesh, const double direction[3], unsigned *face_index, HeadFilter *filter) {
    for (unsigned i = 0; i < mesh->face_count; ++i) {
        const HrirFace *face = &mesh->faces[*face_index];
        double weight[3];
        for (unsigned j = 0; j < 3; ++j) {
            const double *row = face->inverse[j];
            weight[j] = row[0] * direction[0] + row[1] * direction[1] + row[2] * direction[2];
        }
        // Intersect the ray with the triangle plane, then normalize to barycentrics.
        if (weight[0] >= -1e-9 && weight[1] >= -1e-9 && weight[2] >= -1e-9) {
            double total = 0;
            for (unsigned j = 0; j < 3; ++j) total += (weight[j] = fmax(0, weight[j]));
            memset(filter, 0, sizeof *filter);
            for (unsigned j = 0; j < 3; ++j) {
                const HrirVertex *vertex = &mesh->vertices[face->index[j]];
                double w = weight[j] / total;
                for (unsigned ear = 0; ear < 2; ++ear) {
                    filter->delay[ear] += w * vertex->delay[ear];
                    for (unsigned tap = 0; tap < HRIR_TAPS; ++tap)
                        filter->fir[ear][tap] += (float)w * vertex->fir[ear][tap];
                }
            }
            return true;
        }
        *face_index = (*face_index + 1) % mesh->face_count;
    }
    return false;
}

static double head_sinc(double position) {
    const double pi = 3.14159265358979323846;
    return fabs(position) < 1e-12 ? 1 : sin(pi * position) / (pi * position);
}

static double head_lanczos(double position, double radius) {
    return fabs(position) < radius ? head_sinc(position) * head_sinc(position / radius) : 0;
}

static void head_resample_table(float resample[RESAMPLE_PHASES][RESAMPLE_TAPS]) {
    for (unsigned phase = 0; phase < RESAMPLE_PHASES; ++phase) {
        float *weights = resample[phase];
        double total = 0;
        double radius = RESAMPLE_TAPS / 2;
        for (unsigned j = 0; j < RESAMPLE_TAPS; ++j)
            total += (weights[j] = (float)head_lanczos(j - radius + (double)phase / RESAMPLE_PHASES, radius));
        for (unsigned j = 0; j < RESAMPLE_TAPS; ++j) weights[j] /= (float)total;
    }
}

static void head_fractional_table(float fractional[DELAY_PHASES + 1][DELAY_TAPS]) {
    for (unsigned phase = 0; phase <= DELAY_PHASES; ++phase) {
        float *weights = fractional[phase];
        double total = 0;
        double radius = DELAY_TAPS / 2;
        for (unsigned j = 0; j < DELAY_TAPS; ++j)
            total += (weights[j] = (float)head_lanczos(j - radius + 1 - (double)phase / DELAY_PHASES, radius));
        for (unsigned j = 0; j < DELAY_TAPS; ++j) weights[j] /= (float)total;
    }
}

static inline float head_dot(const float *input, const float *fir, unsigned count) {
#pragma clang fp reassociate(on)
    float result = 0;
    for (unsigned j = 0; j < count; ++j) result += input[-(int)j] * fir[j];
    return result;
}

static void head_near_gains(const double ear_energy[2], double right, double distance, double gains[2]) {
    // SADIE II D2 SourcePosition radius and lateral ReceiverPosition offsets, in metres.
    const double radius = 1.2, half_head = .09;
    double fade = fmin(1, (radius - distance) / .4);
    fade = fade * fade * (3 - 2 * fade);
    double to_ear[2], gain[2], energy = 0, adjusted = 0;
    for (unsigned ear = 0; ear < 2; ++ear) {
        double side = ear ? half_head : -half_head;
        to_ear[ear] = sqrt(fmax(0, distance * distance + side * side - 2 * distance * side * right));
    }
    // Raise both distances at the floor so a lateral source cannot lose
    // separation as the nearer ear reaches its minimum distance.
    double floor_offset = fmax(0, .25 - fmin(to_ear[0], to_ear[1]));
    for (unsigned ear = 0; ear < 2; ++ear) {
        double side = ear ? half_head : -half_head;
        double measured = sqrt(radius * radius + side * side - 2 * radius * side * right);
        gain[ear] = 1 + fade * (measured / (to_ear[ear] + floor_offset) - 1);
        energy += ear_energy[ear];
        adjusted += ear_energy[ear] * gain[ear] * gain[ear];
    }
    // Use the measured ear energies as weights so the authored dry gain still
    // controls the pair's broadband gain after the near-field correction.
    double normalize = adjusted ? sqrt(energy / adjusted) : 1;
    for (unsigned ear = 0; ear < 2; ++ear)
        gains[ear] = gain[ear] * normalize;
}

#endif
