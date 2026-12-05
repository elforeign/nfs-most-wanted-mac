// Offline MW world queries. Mesh records use the same XYZ axes as G4NULL01.
enum { COLLISION_FACE = 1, COLLISION_BARRIER = 2, COLLISION_ALL = 3 };
enum { ACOUSTIC_PERIOD = 1024, WET_RING = 8192 };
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

static CollisionMesh collision_load(const char *path) {
    FILE *file = fopen(path, "rb");
    require(file != NULL, "could not open collision mesh");
    char magic[8];
    require(fread(magic, sizeof magic, 1, file) == 1 && !memcmp(magic, "G4MESH01", sizeof magic),
            "expected a G4MESH01 collision mesh");
    uint32_t zone_count;
    require(fread(&zone_count, sizeof zone_count, 1, file) == 1 && zone_count <= 512, "invalid acoustic zones");
    CollisionMesh mesh = {.zone_count = zone_count};
    if (zone_count) mesh.zones = calloc(zone_count, sizeof(Zone));
    require(!zone_count || mesh.zones, "could not allocate acoustic zones");
    for (unsigned i = 0; i < zone_count; ++i) {
        Zone *zone = &mesh.zones[i];
        require(fread(&zone->kind, sizeof zone->kind, 1, file) == 1 && (zone->kind == 3 || zone->kind == 4) &&
                fread(&zone->height, sizeof zone->height, 1, file) == 1 && isfinite(zone->height) &&
                fread(&zone->count, sizeof zone->count, 1, file) == 1 && zone->count >= 3 && zone->count <= 1024,
                "invalid acoustic zone");
        zone->points = calloc(zone->count, sizeof(Point));
        require(zone->points && fread(zone->points, sizeof(Point), zone->count, file) == zone->count,
                "could not read acoustic zone vertices");
        zone->min_x = zone->max_x = zone->points[0].x;
        zone->min_y = zone->max_y = zone->points[0].y;
        for (unsigned j = 0; j < zone->count; ++j) {
            Point p = zone->points[j];
            require(isfinite(p.x) && isfinite(p.y), "invalid acoustic zone vertex");
            zone->min_x = fminf(zone->min_x, p.x);
            zone->max_x = fmaxf(zone->max_x, p.x);
            zone->min_y = fminf(zone->min_y, p.y);
            zone->max_y = fmaxf(zone->max_y, p.y);
        }
    }
    long start = ftell(file);
    require(start >= 0, "could not locate collision triangles");
    require(!fseek(file, 0, SEEK_END), "could not size collision mesh");
    long bytes = ftell(file) - start;
    long record_size = sizeof(MeshRecord);
    require(bytes > 0 && bytes % record_size == 0 && bytes / record_size <= 1000000,
            "invalid collision mesh extent");
    require(!fseek(file, start, SEEK_SET), "could not seek collision mesh");
    unsigned capacity = (unsigned)(bytes / record_size);
    mesh.triangles = calloc(capacity, sizeof(Triangle));
    mesh.nodes = calloc(2 * capacity, sizeof(CollisionNode));
    require(mesh.triangles && mesh.nodes, "could not allocate collision mesh");
    unsigned count = 0;
    for (unsigned i = 0; i < capacity; ++i) {
        MeshRecord record;
        require(fread(&record, sizeof record, 1, file) == 1, "truncated collision mesh");
        require(record.kind == COLLISION_FACE || record.kind == COLLISION_BARRIER, "unknown collision surface");
        Triangle tri = {.kind = record.kind};
        for (unsigned axis = 0; axis < 3; ++axis) {
            float a = record.vertex[0][axis], b = record.vertex[1][axis], c = record.vertex[2][axis];
            require(isfinite(a) && isfinite(b) && isfinite(c), "invalid collision vertex");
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
    require(!fclose(file) && count, "empty or unreadable collision mesh");
    collision_node(&mesh, 0, count);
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
        double delay = excess * (CAPTURE_RATE / 343.0);
        if (delay < 6 || delay >= WET_RING - CHUNK - 2 || path > 150) continue;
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
