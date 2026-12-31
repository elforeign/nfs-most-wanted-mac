// Combined launch contract (installed by Setup, covered by the app signature):
// Info.plist: NFSInstanceID = 32 lowercase hexadecimal characters,
//             NFSProfile = Combined (relative to the normal support directory).
// <support>/Combined/roots.txt: matching instance_id and profile, plus
// combined_root = absolute <generation>/combined (bundle-relative for exports).
// That root retains Setup's .setup-combined.json and its per-file digests.
// No bundle identity means Retail.
// BOOT_USERDATA and NFS_ROOTS retain their existing scratch/test meanings.
#pragma once

// Called after update recovery and before reading game roots. Returns -1
// for a damaged/mismatched Combined install. Retail changes no environment.
int world_choice_init(void);
// Refuse a redirected Combined profile before the startup code opens its files.
int world_choice_check_profile(void);
// Bundle identity only; does not create directories or read the manifest.
// NULL retains the standalone Carbon profile.
const char *world_choice_profile(void);

// Rockport bounds in the native Palmont world-map projection.
typedef struct { double left, top, right, bottom; } CarbonMapRect;
CarbonMapRect world_choice_map_rect(void);

typedef struct {
    float haze[3], sky[3];
    float distance_scale, haze_scale, sky_scale, scatter, falloff;
} CarbonC3FogProfile;

enum {
    C3_FOG_SUNNY_HIGH, C3_FOG_SUNNY_LOW, C3_FOG_CLOUDY_HIGH, C3_FOG_CLOUDY_LOW,
    C3_FOG_PROFILE_COUNT
};

typedef struct {
    CarbonC3FogProfile profiles[C3_FOG_PROFILE_COUNT];
    float beta_min, beta_max, mie_phase, rayleigh_phase, distance_cap;
} CarbonC3FogInputs;

// Prepared player data, loaded at startup. NULL when the world has no fog inputs.
const CarbonC3FogInputs *world_choice_c3_fog(void);
