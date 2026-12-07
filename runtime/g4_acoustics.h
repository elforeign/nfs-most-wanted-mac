// MW world queries for the measured renderer. Mesh records use G4NULL01 axes.
#ifndef G4_ACOUSTICS_H
#define G4_ACOUSTICS_H
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
enum { COLLISION_FACE = 1, COLLISION_BARRIER = 2, COLLISION_ALL = 3 };
enum { ACOUSTIC_PERIOD = 1024, WET_RING = 8192, ACOUSTIC_RATE = 44100, ACOUSTIC_CHUNK = 256 };
typedef struct { double x, y, z; } Vector;
typedef struct { uint32_t kind; float vertex[3][3]; } MeshRecord;
_Static_assert(sizeof(MeshRecord) == 40, "G4MESH01 record layout");
typedef struct { float x, y; } Point;
typedef struct {
    Point *points;
    float height, min_x, max_x, min_y, max_y;
    uint32_t kind, count;
} Zone;

typedef struct {
    Vector a, u, v, normal;
    float lower[3], upper[3], center[3];
    uint32_t kind;
} Triangle;
typedef struct {
    float lower[3], upper[3];
    unsigned first, count, left, right, mask;
} CollisionNode;
typedef struct {
    Triangle *triangles;
    CollisionNode *nodes;
    Zone *zones;
    unsigned zone_count;
    unsigned used;
} CollisionMesh;
typedef struct { Vector origin, direction; double minimum, maximum; unsigned mask; } Segment;
typedef struct { const Triangle *triangle; double distance; } Hit;
typedef struct {
    Vector listener, forward;
    Hit roof, walls[2];
    unsigned zone;
    bool valid, covered, enclosed;
} AcousticScene;
typedef struct { Vector arrival; double delay, gain; unsigned surface; } Reflection;

static Vector vector(const float xyz[3]) {
    return (Vector){xyz[0], xyz[1], xyz[2]};
}

static Vector plus(Vector a, Vector b) {
    return (Vector){a.x + b.x, a.y + b.y, a.z + b.z};
}

static Vector minus(Vector a, Vector b) {
    return (Vector){a.x - b.x, a.y - b.y, a.z - b.z};
}

static Vector times(Vector v, double scale) {
    return (Vector){v.x * scale, v.y * scale, v.z * scale};
}

static double dot(Vector a, Vector b) {
    return a.x * b.x + a.y * b.y + a.z * b.z;
}

static Vector cross(Vector a, Vector b) {
    return (Vector){a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x};
}

static int sort_axis(const void *left, const void *right, unsigned axis) {
    const Triangle *a = left, *b = right;
    return (a->center[axis] > b->center[axis]) - (a->center[axis] < b->center[axis]);
}

static int sort_x(const void *a, const void *b) { return sort_axis(a, b, 0); }
static int sort_y(const void *a, const void *b) { return sort_axis(a, b, 1); }
static int sort_z(const void *a, const void *b) { return sort_axis(a, b, 2); }

static unsigned collision_node(CollisionMesh *mesh, unsigned first, unsigned count) {
    unsigned index = mesh->used++;
    CollisionNode *node = &mesh->nodes[index];
    Triangle *triangles = mesh->triangles + first;
    node->first = first;
    node->count = count;
    memcpy(node->lower, triangles[0].lower, sizeof node->lower);
    memcpy(node->upper, triangles[0].upper, sizeof node->upper);
    for (unsigned i = 0; i < count; ++i) {
        const Triangle *tri = &triangles[i];
        node->mask |= tri->kind;
        for (unsigned axis = 0; axis < 3; ++axis) {
            node->lower[axis] = fminf(node->lower[axis], tri->lower[axis]);
            node->upper[axis] = fmaxf(node->upper[axis], tri->upper[axis]);
        }
    }
    if (count <= 8) return index;
    unsigned axis = 0;
    for (unsigned i = 1; i < 3; ++i)
        if (node->upper[i] - node->lower[i] > node->upper[axis] - node->lower[axis]) axis = i;
    qsort(triangles, count, sizeof *triangles, axis == 0 ? sort_x : axis == 1 ? sort_y : sort_z);
    node->left = collision_node(mesh, first, count / 2);
    node->right = collision_node(mesh, first + count / 2, count - count / 2);
    node->count = 0;
    return index;
}

static void collision_free(CollisionMesh *mesh) {
    if (mesh->zones)
        for (unsigned i = 0; i < mesh->zone_count; ++i) free(mesh->zones[i].points);
    free(mesh->zones);
    free(mesh->triangles);
    free(mesh->nodes);
    *mesh = (CollisionMesh){0};
}

static CollisionMesh collision_load(const char *path) {
    CollisionMesh mesh = {0};
    FILE *file = fopen(path, "rb");
    if (!file) return mesh;
    char magic[8];
    if (!(fread(magic, sizeof magic, 1, file) == 1 && !memcmp(magic, "G4MESH01", sizeof magic))) goto invalid;
    uint32_t zone_count;
    if (!(fread(&zone_count, sizeof zone_count, 1, file) == 1 && zone_count <= 512)) goto invalid;
    mesh.zone_count = zone_count;
    if (zone_count) mesh.zones = calloc(zone_count, sizeof(Zone));
    if (!(!zone_count || mesh.zones)) goto invalid;
    for (unsigned i = 0; i < zone_count; ++i) {
        Zone *zone = &mesh.zones[i];
        if (!(fread(&zone->kind, sizeof zone->kind, 1, file) == 1 && (zone->kind == 3 || zone->kind == 4) &&
                fread(&zone->height, sizeof zone->height, 1, file) == 1 && isfinite(zone->height) &&
                fread(&zone->count, sizeof zone->count, 1, file) == 1 && zone->count >= 3 && zone->count <= 1024)) goto invalid;
        zone->points = calloc(zone->count, sizeof(Point));
        if (!(zone->points && fread(zone->points, sizeof(Point), zone->count, file) == zone->count)) goto invalid;
        zone->min_x = zone->max_x = zone->points[0].x;
        zone->min_y = zone->max_y = zone->points[0].y;
        for (unsigned j = 0; j < zone->count; ++j) {
            Point p = zone->points[j];
            if (!(isfinite(p.x) && isfinite(p.y))) goto invalid;
            zone->min_x = fminf(zone->min_x, p.x);
            zone->max_x = fmaxf(zone->max_x, p.x);
            zone->min_y = fminf(zone->min_y, p.y);
            zone->max_y = fmaxf(zone->max_y, p.y);
        }
    }
    long start = ftell(file);
    if (!(start >= 0)) goto invalid;
    if (!(!fseek(file, 0, SEEK_END))) goto invalid;
    long bytes = ftell(file) - start;
    long record_size = sizeof(MeshRecord);
    if (!(bytes > 0 && bytes % record_size == 0 && bytes / record_size <= 1000000)) goto invalid;
    if (!(!fseek(file, start, SEEK_SET))) goto invalid;
    unsigned capacity = (unsigned)(bytes / record_size);
    mesh.triangles = calloc(capacity, sizeof(Triangle));
    mesh.nodes = calloc(2 * capacity, sizeof(CollisionNode));
    if (!(mesh.triangles && mesh.nodes)) goto invalid;
    unsigned count = 0;
    for (unsigned i = 0; i < capacity; ++i) {
        MeshRecord record;
        if (!(fread(&record, sizeof record, 1, file) == 1)) goto invalid;
        if (!(record.kind == COLLISION_FACE || record.kind == COLLISION_BARRIER)) goto invalid;
        Triangle tri = {.kind = record.kind};
        for (unsigned axis = 0; axis < 3; ++axis) {
            float a = record.vertex[0][axis], b = record.vertex[1][axis], c = record.vertex[2][axis];
            if (!(isfinite(a) && isfinite(b) && isfinite(c))) goto invalid;
            tri.lower[axis] = fminf(a, fminf(b, c));
            tri.upper[axis] = fmaxf(a, fmaxf(b, c));
            tri.center[axis] = a / 3 + b / 3 + c / 3;
        }
        tri.a = vector(record.vertex[0]);
        tri.u = minus(vector(record.vertex[1]), tri.a);
        tri.v = minus(vector(record.vertex[2]), tri.a);
        Vector normal = cross(tri.u, tri.v);
        double area = sqrt(dot(normal, normal));
        if (area < 1e-7) continue; // Strip stitching can repeat vertices.
        tri.normal = times(normal, 1 / area);
        mesh.triangles[count++] = tri;
    }

    if (!count) goto invalid;
    if (fclose(file)) {
        collision_free(&mesh);
        return mesh;
    }
    collision_node(&mesh, 0, count);
    return mesh;

invalid:
    fclose(file);
    collision_free(&mesh);
    return mesh;
}

static double hit_box(const Segment *ray, const CollisionNode *node, double maximum) {
    if (!(node->mask & ray->mask)) return INFINITY;
    double minimum = ray->minimum;
    const double origins[3] = {ray->origin.x, ray->origin.y, ray->origin.z};
    const double directions[3] = {ray->direction.x, ray->direction.y, ray->direction.z};
    for (unsigned i = 0; i < 3; ++i) {
        double lo = node->lower[i] - origins[i], hi = node->upper[i] - origins[i];
        if (fabs(directions[i]) < 1e-10) {
            if (lo > 0 || hi < 0) return INFINITY;
            continue;
        }
        double a = lo / directions[i], b = hi / directions[i];
        minimum = fmax(minimum, fmin(a, b));
        maximum = fmin(maximum, fmax(a, b));
        if (maximum + 1e-8 < minimum) return INFINITY;
    }
    return minimum;
}

static double hit_triangle(const Segment *ray, const Triangle *tri) {
    if (!(tri->kind & ray->mask)) return INFINITY;
    Vector p = cross(ray->direction, tri->v);
    double det = dot(tri->u, p);
    if (fabs(det) < 1e-9) return INFINITY;
    Vector s = minus(ray->origin, tri->a);
    double u = dot(s, p) / det;
    if (u < -1e-7 || u > 1 + 1e-7) return INFINITY;
    Vector q = cross(s, tri->u);
    double v = dot(ray->direction, q) / det;
    if (v < -1e-7 || u + v > 1 + 1e-7) return INFINITY;
    double distance = dot(tri->v, q) / det;
    return distance >= ray->minimum ? distance : INFINITY;
}

static void cast_node(const CollisionMesh *mesh, unsigned index, const Segment *ray, Hit *hit) {
    const CollisionNode *node = &mesh->nodes[index];
    if (node->count) {
        for (unsigned i = 0; i < node->count; ++i) {
            const Triangle *tri = mesh->triangles + node->first + i;
            double distance = hit_triangle(ray, tri);
            if (distance < hit->distance) *hit = (Hit){tri, distance};
        }
        return;
    }
    double left = hit_box(ray, &mesh->nodes[node->left], hit->distance);
    double right = hit_box(ray, &mesh->nodes[node->right], hit->distance);
    if (left <= right) {
        if (left < hit->distance) cast_node(mesh, node->left, ray, hit);
        if (right < hit->distance) cast_node(mesh, node->right, ray, hit);
    } else {
        if (right < hit->distance) cast_node(mesh, node->right, ray, hit);
        if (left < hit->distance) cast_node(mesh, node->left, ray, hit);
    }
}

static Hit cast(const CollisionMesh *mesh, Vector origin, Vector direction,
                double minimum, double maximum, unsigned mask) {
    Segment ray = {origin, direction, minimum, maximum, mask};
    Hit hit = {.distance = maximum};
    if (maximum > minimum && hit_box(&ray, &mesh->nodes[0], maximum) < maximum)
        cast_node(mesh, 0, &ray, &hit);
    return hit;
}

static Hit overhead(const CollisionMesh *mesh, Vector point) {
    Hit hit = cast(mesh, point, (Vector){0, 0, 1}, .25, 13, COLLISION_FACE);
    if (hit.triangle && fabs(hit.triangle->normal.z) < .65) return (Hit){0};
    return hit;
}

static unsigned track_zone(const CollisionMesh *mesh, Vector point) {
    unsigned type = 0;
    for (unsigned i = 0; i < mesh->zone_count; ++i) {
        const Zone *zone = &mesh->zones[i];
        if (point.x < zone->min_x || point.x > zone->max_x || point.y < zone->min_y || point.y > zone->max_y ||
            (zone->height && point.z > zone->height)) continue;
        bool inside = false;
        for (unsigned a = 0, b = zone->count - 1; a < zone->count; b = a++) {
            Point p = zone->points[a], q = zone->points[b];
            if ((p.y > point.y) != (q.y > point.y) && point.x < p.x + (q.x - p.x) * (point.y - p.y) / (q.y - p.y))
                inside = !inside;
        }
        if (inside && zone->kind == 3) return 3;
        if (inside) type = zone->kind;
    }
    return type;
}

static AcousticScene acoustic_scene(const CollisionMesh *mesh, Vector listener, Vector forward) {
    AcousticScene scene = {.valid = true, .listener = listener, .forward = forward};
    scene.zone = track_zone(mesh, listener);
    scene.enclosed = scene.zone == 3;
    scene.roof = overhead(mesh, listener);
    scene.covered = scene.roof.triangle != NULL;
    if ((!scene.covered && !scene.zone) || dot(forward, forward) < .5) return scene;

    // A roof with lateral collision on both sides over a road-length section
    // is enclosed. A deck alone still supplies a reflection candidate.
    Vector side = {-forward.y, forward.x, 0};
    for (unsigned i = 0; i < 2; ++i) {
        Hit wall = cast(mesh, listener, side, .3, 18, COLLISION_ALL);
        if (wall.triangle && fabs(wall.triangle->normal.z) < .55) {
            // A low curb can have a barrier face. Require the same plane to
            // extend above head height before using it as a wall.
            Vector raised = plus(listener, (Vector){0, 0, 1.5});
            Hit upper = cast(mesh, raised, side, .3, 18, COLLISION_ALL);
            if (upper.triangle && fabs(dot(upper.triangle->normal, wall.triangle->normal)) > .95 &&
                fabs(upper.distance - wall.distance) < 1.0)
                scene.walls[i] = wall;
        }
        side = times(side, -1);
    }
    scene.enclosed |= scene.covered && scene.walls[0].triangle && scene.walls[1].triangle &&
                      overhead(mesh, plus(listener, times(forward, 8))).triangle &&
                      overhead(mesh, plus(listener, times(forward, -8))).triangle;
    return scene;
}

static bool direct_occluded(const CollisionMesh *mesh, Vector listener, Vector source,
                            double distance, bool ea_tunnel_barrier) {
    if (distance <= 1.5 || distance > 125) return false;
    Vector direction = times(minus(source, listener), 1 / distance);
    if (!ea_tunnel_barrier)
        return cast(mesh, listener, direction, .55, distance - .75, COLLISION_ALL).triangle != NULL;
    // EA's racer/cop tunnel controller already uses flag 2. Preserve its
    // decision when that barrier path could apply, including at portals.
    return cast(mesh, listener, direction, .55, distance - .75, COLLISION_FACE).triangle &&
           !cast(mesh, listener, direction, .1, distance - .1, COLLISION_BARRIER).triangle;
}

static Reflection first_reflection(const CollisionMesh *mesh, const AcousticScene *scene,
                                   Vector source, double direct) {
    Reflection strongest = {0};
    if ((!scene->covered && !scene->zone) || direct > 125) return strongest;
    bool use_walls = scene->enclosed || scene->zone == 4;
    const Triangle *surfaces[] = {scene->roof.triangle,
                                 use_walls ? scene->walls[0].triangle : NULL,
                                 use_walls ? scene->walls[1].triangle : NULL};
    Vector listener = scene->listener;
    for (unsigned i = 0; i < sizeof surfaces / sizeof *surfaces; ++i) {
        const Triangle *surface = surfaces[i];
        if (!surface || (i && fabs(surface->normal.z) >= .55)) continue;
        // The lower-facing deck is the reflecting side. On its upper side
        // the same triangle is a separate road level.
        if (!i && surface->normal.z > -.65) continue;
        Vector normal = surface->normal;
        double source_height = dot(minus(source, surface->a), normal);
        double listener_height = dot(minus(listener, surface->a), normal);
        if (source_height * listener_height <= .04) continue;
        Vector image = minus(source, times(normal, 2 * source_height));
        Vector arrival = minus(image, listener);
        double path = sqrt(dot(arrival, arrival));
        double excess = path - direct;
        double delay = excess * (ACOUSTIC_RATE / 343.0);
        if (delay < 6 || delay >= WET_RING - ACOUSTIC_CHUNK - 2 || path > 150) continue;
        Vector direction = times(arrival, 1 / path);
        double surface_distance = path * listener_height / (listener_height + source_height);
        double outgoing = path - surface_distance;
        if (surface_distance < .35 || outgoing < .35) continue;

        // Check the actual specular point on the mesh. A bounce may cross a
        // triangle seam, so accept a coplanar face at the computed distance.
        Hit point = cast(mesh, listener, direction, .15, surface_distance + .045, COLLISION_ALL);
        if (!point.triangle || point.triangle->kind != surface->kind ||
            fabs(point.distance - surface_distance) > .045 || fabs(dot(point.triangle->normal, normal)) < .98)
            continue;
        Vector bounce = plus(listener, times(direction, surface_distance));
        Vector other = times(minus(source, bounce), 1 / outgoing);
        if (cast(mesh, bounce, other, .15, outgoing - .55, COLLISION_ALL).triangle) continue;

        double gain = (i ? .17 : .22) * fmax(.3, direct / path);
        if (gain > strongest.gain) strongest = (Reflection){arrival, delay, gain, i ? 2 : 1};
    }
    return strongest;
}


static bool world_position(Vector v) {
    return fabs(v.x) < 1e5 && fabs(v.y) < 1e5 && fabs(v.z) < 1e5 && dot(v, v) > 1;
}

static bool update_acoustic_scene(const CollisionMesh *mesh, AcousticScene *scene, Vector listener,
                                  Vector player, bool have_player, unsigned *player_zone) {
    Vector look = minus(player, listener);
    look.z = 0;
    double horizontal = sqrt(dot(look, look));
    // Early captures and some camera updates carry no height. Use the
    // contemporaneous car position only when it can supply that height.
    if (!listener.z) {
        if (!have_player || horizontal > 15) {
            scene->valid = false;
            return false;
        }
        listener.z = player.z + 1.0;
    }
    Vector movement = minus(listener, scene->listener);
    bool cut = scene->valid && dot(movement, movement) > 20 * 20;
    Vector forward = scene->forward;
    if (have_player && horizontal >= .25 && horizontal <= 15) forward = times(look, 1 / horizontal);
    *scene = acoustic_scene(mesh, listener, forward);
    *player_zone = have_player ? track_zone(mesh, player) : scene->zone;
    return cut;
}

typedef struct {
    bool obstruction, previous_hit;
    uint64_t ea_portal_until;
} AcousticPath;

typedef struct {
    Reflection reflection;
    unsigned zone;
    bool hit, ea_portal;
} AcousticArrival;

static AcousticArrival acoustic_arrival(const CollisionMesh *mesh, const AcousticScene *scene,
                                         AcousticPath *path, Vector source, unsigned player_zone,
                                         bool ea_barrier, uint64_t frame) {
    AcousticArrival result = {0};
    if (scene->valid && world_position(source)) {
        Vector offset = minus(source, scene->listener);
        double distance = sqrt(dot(offset, offset));
        result.zone = track_zone(mesh, source);
        // SFXCTL_Tunnel owns the direct path across a type-3 boundary.
        if (ea_barrier && (player_zone == 3) != (result.zone == 3))
            path->ea_portal_until = frame + ACOUSTIC_RATE / 2;
        result.ea_portal = frame < path->ea_portal_until;
        result.hit = !result.ea_portal && direct_occluded(mesh, scene->listener, source, distance, ea_barrier);
        result.reflection = first_reflection(mesh, scene, source, distance);
    }
    if (result.hit == path->previous_hit) path->obstruction = result.hit;
    path->previous_hit = result.hit;
    return result;
}

static void reflection_angles(const AcousticScene *scene, Vector source, Vector arrival,
                              double direct_bearing, double *bearing, double *elevation) {
    Vector forward = scene->forward;
    const double degrees = 180.0 / 3.141592653589793;
    if (dot(forward, forward) > .5) {
        *bearing = atan2(forward.y * arrival.x - forward.x * arrival.y, dot(forward, arrival)) * degrees;
    } else {
        Vector direct = minus(source, scene->listener);
        *bearing = direct_bearing + atan2(direct.y * arrival.x - direct.x * arrival.y,
                                          direct.x * arrival.x + direct.y * arrival.y) * degrees;
    }
    *elevation = atan2(arrival.z, hypot(arrival.x, arrival.y));
}

typedef struct {
    double amount, lowpass;
    bool ready;
} AcousticShadow;

static double acoustic_shadow(AcousticShadow *shadow, bool obstruction, double dry, bool audible) {
    // Smooth the gain shadow and 1.25 kHz pole together over 1024 source frames.
    shadow->amount = obstruction ? fmin(1, shadow->amount + 1.0 / 1024) :
                                   fmax(0, shadow->amount - 1.0 / 1024);
    if (!shadow->ready || !audible) shadow->lowpass = dry;
    shadow->ready = audible;
    shadow->lowpass += .16316 * (dry - shadow->lowpass);
    return dry + shadow->amount * (.42 * shadow->lowpass - dry);
}
#endif
