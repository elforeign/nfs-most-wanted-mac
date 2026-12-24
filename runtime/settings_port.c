#include "game_select.h"
#include "settings.h"

static Setting s_simulation_120hz = {.id = "graphics.simulation_120hz", .category = SET_EFFECTS, .order = 100,
    .label = "120 Hz simulation", .help = "Try smoother, more responsive driving with this experimental mode after restarting the game.",
    .type = SET_CHOICE, .choices = (const char *const[]){"Off", "On"},
    .values = (const char *const[]){"off", "120"}, .nchoices = 2, .def = 0, .env = "NFS_SIMHZ_PRESET", .restart = 1};

void settings_register_simulation(void) {
#if NFS_GAME == NFS_GAME_PRIVATE
    s_simulation_120hz.category = SET_DISPLAY;
    s_simulation_120hz.order = 25;
#endif
    settings_add(&s_simulation_120hz);
}

#if NFS_GAME == NFS_GAME_MW
// settings_port.c - the port's own settings in the F10 menu (settings.h): the NFS_* switches that make sense to
// users, live where the code allows it. Other branches register theirs the same way from their own files.
#include <math.h>
#include <dirent.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <CoreFoundation/CoreFoundation.h>

#include "host.h"
#include "live_picture.h"
#include "cliprec.h"
#include "stream_key.h"
#include "roadfilm.h"
#include "realworld_materials.h"
#include "particles_physical.h"
#include "traffic_detail.h"
#include "rain_cover.h"
#include "rt_osgate.h"
#include "rt_quality.h"
#include "roots.h"            // X360_ENGINE_CONSTS / X360E_MIRROR_WORLD (gen/x360_engine.inc)
#include "posaudio.h"
#include "../host/audio/dsound_host.h"

void app_restart_game(int unused);         // app.m: confirmation, then the normal Quit path
void app_quit_game(int unused);            // app.m: confirmation, then the normal Quit path
void x360_set_tone_curve(int x360);
void x360_set_reflection(int x360);
void x360_set_shadow_fit(int preset);
void mirror_set_size(int pct);
void mirror_set_detail(int full);
void mirror_set_msaa(int on);
void materials_set_car_paint(int x360);      // materials.m
void materials_set_rain_ripples(int x360);
void materials_set_parallax(int x360);
void materials_set_car_glass(int x360);
void materials_set_headlamp_glass(int clear);
void materials_set_car_normals(int mode);
void materials_set_car_flake(int mode);
void materials_set_grass(int x360);
void materials_set_water(int x360);
void materials_set_building_glass(int x360);
void materials_set_particles(int x360);
void tyre_spray_set(int choice);
void materials_set_trees(int x360);
void auxlights_set_enabled(int x360);
void lighting_set_world(int neutral);         // lighting.c
void x360_post_set_chain(int x360);           // x360_post.m
void x360_post_set_raindrops(int mode);
void x360_post_set_mirror_exposure(float x);
void x360_post_set_speed_blur(int mode);
void x360_post_set_curve_glow(int mode);
void x360_post_set_bloom_surfaces(int mode);
void x360_post_set_highlights(int mode);
void x360_post_set_deband(int mode);
void rumble_set_enabled(int on);              // rumble.m
void feedback_set_surfaces(int on);           // feedback.c
void feedback_set_props(int on);
void report_save_async(const char *category, const char *note);   // report.m
const char *report_last_path(void);
const char *report_audio_device(void);
void report_live(float *fps, float *p99, float *gpu);
int dsound_output_info(const char **mode, int *live, uint64_t *underruns);
void portmenu_open_folder(const char *path);  // portmenu.m
void portmenu_status(const char *fmt, ...);

#define N(a) (int)(sizeof(a) / sizeof *(a))
#define REG(s) settings_add(&(s))

// ---------------- Picture: the look preset ----------------
// The table in settings.c owns the complete set of affected picture values.
static const char *const kLook[] = {"Port (recommended)", "Xbox 360 retail", "PC retail", "My picks"};
static void look_apply(int v) {
    int r = settings_look_apply(v);
    if (r < 0) portmenu_status("No saved picks yet: change a picture row first.");
    else portmenu_status("%s%s%d row%s awaiting Restart game.",
        v == PRESET_X360 && settings_look_partial() ? "partial: your Xbox 360 files are not installed. " : "",
        settings_look_state() == PRESET_MINE && v != PRESET_MINE ? "My picks: environment overrides differ. " : "", r, r == 1 ? "" : "s");
}
static Setting s_look = {.id = "graphics.look_preset", .category = SET_PICTURE, .order = 10, .label = "Look preset",
    .help = "Port restores recommended picture defaults; retail choices include the original colour filter, closest to retail. Xbox 360 files are needed for the full look. Changes may need Restart game.",
    .type = SET_CHOICE, .choices = kLook, .nchoices = 4, .def = PRESET_PORT, .pref = "", .own_pref = 1,
    .apply = look_apply, .get = settings_look_state, .derived = 1};

// Preset-owned, persisted startup overrides, deliberately absent from F10.
// Existing switches carry these to the renderer just like visible restart rows.
static Setting s_look_data = {.id = "graphics.look_data", .type = SET_CHOICE, .hidden = 1,
    .choices = (const char *const[]){"PC", "X360"}, .values = (const char *const[]){"pc", "x360"},
    .nchoices = 2, .env = "NFS_VISUALLOOK", .restart = 1};
static Setting s_look_contact = {.id = "graphics.look_contact_shadows", .category = SET_LIGHTING, .order = 32, .label = "Contact shadows",
    .help = "Soft shading where objects meet the ground and walls. Up to 1 ms GPU. Ray-traced sun shadows replace it in races.",
    .type = SET_TOGGLE, .def = 1, .env = "NFS_SSAO", .live_env = 1, .apply = live_picture_apply_reload};
static Setting s_look_smoke = {.id = "graphics.look_soft_smoke", .type = SET_TOGGLE, .hidden = 1,
    .def = 1, .env = "NFS_SOFT_SMOKE", .live_env = 1, .apply = live_picture_apply_reload};
static Setting s_look_fog = {.id = "graphics.look_fog", .type = SET_CHOICE, .hidden = 1,
    .choices = (const char *const[]){"PC", "X360"}, .values = (const char *const[]){"pc", "x360"},
    .nchoices = 2, .def = 1, .env = "NFS_FOG", .restart = 1};
static Setting s_look_mirror_art = {.id = "graphics.look_mirror_art", .type = SET_CHOICE, .hidden = 1,
    .choices = (const char *const[]){"PC", "Smooth"}, .values = (const char *const[]){"pc", "smooth"},
    .nchoices = 2, .def = 1, .env = "NFS_MIRROR_ART", .restart = 1};
#if !defined(NFS_PUBLIC) || !NFS_PUBLIC
static Setting s_look_reflections = {.id = "graphics.look_reflections", .type = SET_CHOICE, .hidden = 1,
    .choices = (const char *const[]){"Standard", "Sharp"}, .values = (const char *const[]){"pc", "sharp"},
    .nchoices = 2, .def = 1, .env = "NFS_CAR_REFLECTION", .live_env = 1, .apply = live_picture_apply_reset};
static Setting s_addcar_weight = {.id = "cars.added_weight", .category = SET_GAMEPLAY, .order = 99,
    .label = "Added cars' weight", .help = "Real weight in collisions; driving uses the retail donor. CCX uses dry weight. Restart game to apply.",
    .type = SET_CHOICE, .choices = (const char *const[]){"Real in contact (default)", "Retail"},
    .values = (const char *const[]){"contact", "retail"}, .nchoices = 2,
    .def = 0, .env = "NFS_ADDCAR_PHYSICS", .restart = 1};
static Setting s_look_later_textures = {.id = "graphics.look_later_textures", .type = SET_TOGGLE, .hidden = 1,
    .def = 1, .env = "NFS_LATER_TEXTURES", .restart = 1};
#endif

// ---------------- Section headings (not selectable) ----------------
#define HEAD(var, id_, cat, ord, text, helptext) static Setting var = {.id = id_, .category = cat, .order = ord, .label = text, .help = helptext, .type = SET_HEADING}
HEAD(h_out, "audio.h_output", SET_AUDIO, 5, "Sound", "Where the game's sound goes and how it is protected from distortion.");
HEAD(h_x360snd, "audio.h_x360", SET_AUDIO, 50, "Xbox 360 sound", "Each PC or X360 choice needs the X360 files and a restart.");
HEAD(h_pad, "controls.h_pad", SET_CONTROLS, 5, "Pad", "How the controller reaches the game and this menu.");
HEAD(h_rumble, "controls.h_rumble", SET_CONTROLS, 60, "Controller feedback", "What the controller's motors do.");
HEAD(h_steer, "controls.h_steering", SET_CONTROLS, 100, "Steering", "How the stick turns the wheels.");
HEAD(h_picture, "world.h_picture", SET_EFFECTS, 10, "Picture detail", "Post-processing and frame pacing.");
HEAD(h_night, "world.h_night", SET_LIGHTING, 40, "Night lights", "Lamps, headlights and nearby lights.");
HEAD(h_wet, "world.h_wet", SET_WORLD, 89, "Wet roads and rain", "Reflections, rain and spray.");
HEAD(h_driving, "gameplay.h_driving", SET_GAMEPLAY, 94, "Car imports", "Cars installed through Setup.");
HEAD(h_replay, "display.h_replay", SET_CAPTURE, 46, "Replay", "Save the last 30 seconds.");
HEAD(h_wl, "world.h_lighting", SET_LIGHTING, 5, "Lighting and shadows", "How light, shadow and the scenery's own lamps look.");
HEAD(h_wsurf, "world.h_surfaces", SET_WORLD, 49, "Scenery", "Materials, water and smoke.");
HEAD(h_wdet, "world.h_detail", SET_WORLD, 108, "Scenery detail", "Smooth edges and load scenery ahead.");
HEAD(h_career, "gameplay.h_career", SET_GAMEPLAY, 5, "Career", "Rules of your career and the game's start-up.");
HEAD(h_cheats, "gameplay.h_cheats", SET_GAMEPLAY, 100, "Changes your save", "These change what your save contains.");

// ---------------- World and Cars: ray tracing, night lighting, headlights, car mirror ----------------
// Restart rows: each only sets the NFS_* switch that carries it (settings.h). The ray-tracing rows are hidden on a
// Mac without ray tracing from render shaders (M3 or later); one info row says why. A `needs` callback dims a row
// whose dependency is off and shows the reason as its help.
int rt_menu_ray_tracing(void);               // rt_path.m
int rt_menu_path_tracing(void);
static const char *const kBin[] = {"0", "1"};
static const char *const kBounce[] = {"Off", "Screen", "World probes"}, *const kBounceV[] = {"off", "1", "off"};
static const char *const kBounceQualityV[] = {"off", "1", "probes"};
static int env_off(const char *name) {
    const char *e = getenv(name);
    return e && (!strcmp(e, "0") || !strcasecmp(e, "off"));
}
static int clock_off(void) {
    const char *w = getenv("NFS_WORLD_LIGHTING");
    return env_off("NFS_DAYNIGHT") && !(w && !strcmp(w, "neutral-d65"));
}
static int path_on(void) { return settings_get("graphics.path_trace") == 1; }
static const char *need_replaced(void) { return path_on() ? "Path tracing replaces this" : NULL; }
static const char *need_clock(void) { return clock_off() ? "Needs Day-night lighting" : NULL; }
static const char *need_lamp_shadows(void) {
    return need_replaced() ? need_replaced() : settings_get("graphics.rt_shadows") == 0 ? "Needs Ray-traced lamp shadows" : NULL;
}
static const char *need_any_shadows(void) {
    return need_replaced() ? need_replaced() :
        settings_get("graphics.rt_shadows") == 0 && settings_get("graphics.rt_sun_shadows") == 0 ? "Needs Ray-traced lamp or sun shadows" : NULL;
}
// World probes trace the world ray scene, which the lamp or sun shadows build; Screen builds its own.
static const char *need_bounce(void) {
    return need_replaced() ? need_replaced() : need_clock() ? need_clock() :
        settings_get("graphics.rt_bounce") == 2 && settings_get("graphics.rt_shadows") == 0 &&
        settings_get("graphics.rt_sun_shadows") == 0 ? "Needs Ray-traced lamp or sun shadows" : NULL;
}
static const char *need_path(void) {
    return clock_off() ? "Needs Day-night lighting" : settings_get("graphics.antialiasing") > 0 ? "Needs Anti-aliasing Off" :
           settings_get("graphics.hdr_output") != 1 ? "Needs HDR output Off" : NULL;
}
static const char *need_beam(void) {
    return clock_off() ? "Needs Day-night lighting" : settings_get("graphics.headlight_projection") == 0 ? "Needs Projected headlights" : NULL;
}
static const char *need_lamp_cars(void) {
    return clock_off() ? "Needs Day-night lighting" : settings_get("graphics.daynight_lamps") == 0 ? "Needs Street-lamp light pools" : NULL;
}
// Screen and World probes are alternative choices. Quality mode inherits World probes until overridden.
static void bounce_export(int v) {
    if (v == 2) setenv("NFS_RT_BOUNCE", "1", 1);
    else if (rt_quality_requested()) setenv("NFS_RT_BOUNCE", "0", 0);
}
#define RTROW(var, id_, cat, ord, text, helptext, envname, def_, needsfn) static Setting var = {.id = id_, .category = cat, .order = ord, \
    .label = text, .help = helptext, .type = SET_TOGGLE, .values = kBin, .def = def_, .env = envname, .restart = 1, .needs = needsfn}
HEAD(h_rt, "world.h_rt", SET_RAYS, 150, "Ray tracing", "Needs an M3 or later Mac. Each change needs a restart.");
HEAD(h_exp, "world.h_experimental", SET_RAYS, 160, "Experimental", "Heavy, still being tuned; may change. Needs restart.");
static void rt_info(char *buf, int n) { snprintf(buf, (size_t)n, "needs a Mac with an M3 chip or later"); }
static Setting s_rt_info = {.id = "world.rt_info", .category = SET_RAYS, .order = 151, .label = "Ray tracing", .type = SET_INFO, .pref = "",
    .value_text = rt_info, .hidden = 1};
RTROW(s_rt_shadows, "graphics.rt_shadows", SET_RAYS, 151, "Ray-traced lamp shadows",
    "Headlights and street lamps cast exact shadows at night. About 5 fps at 4K at night (115 to 110). Needs restart.", "NFS_RT_SHADOWS", 1, need_replaced);
RTROW(s_rt_sun, "graphics.rt_sun_shadows", SET_RAYS, 152, "Ray-traced sun shadows",
    "Sharp, accurate sun and moon shadows with contact shading under objects. About 9 fps at 4K at night (119 to 110); GPU +1.1 ms by day. Needs restart.", "NFS_RT_SUN_SHADOWS", 1, need_replaced);
RTROW(s_car_shadows, "graphics.car_shadows", SET_LIGHTING, 33, "Car contact shadows",
    "Cars darken the ground under and beside them from the sun, lamps and headlights. About 6 fps at 4K at night (116 to 110). Needs restart.", "NFS_CAR_SHADOWS", 1, need_any_shadows);
RTROW(s_rt_road, "graphics.rt_road", SET_RAYS, 154, "Ray-traced wet roads",
    "Wet roads reflect the true scene in place of the screen-space copy. About 19 fps at 4K in night rain (107 to 88). Needs restart.", "NFS_RT_ROAD_REFLECTIONS", 0, need_lamp_shadows);
static Setting s_rt_bounce = {.id = "graphics.rt_bounce", .category = SET_RAYS, .order = 161, .label = "Bounce light",
    .help = "Light bounces off nearby walls and roads. RT Quality starts with World probes. Choose Off or Screen to override it. Needs restart.",
    .type = SET_CHOICE, .choices = kBounce, .values = kBounceV, .nchoices = 3, .def = 0, .env = "NFS_RT_GI", .restart = 1,
    .export_extra = bounce_export, .needs = need_bounce};
RTROW(s_rt_paint, "graphics.rt_paint", SET_RAYS, 162, "Ray-traced paint reflections",
    "Your car's paint reflects the real street around it. About 26 fps at 4K at night (110 to 84). Needs restart.", "NFS_RT_PAINT_REFLECTIONS", 0, need_any_shadows);
RTROW(s_path, "graphics.path_trace", SET_RAYS, 163, "Path tracing",
    "Full path-traced lighting in races, rebuilt to 4K with MetalFX. Cuts frame rate by more than half (120 to 48 fps at 4K). Single player, SDR, Anti-aliasing off. Needs restart.", "NFS_PATH_TRACE", 0, need_path);
RTROW(s_blur_shutter, "graphics.blur_shutter", SET_PICTURE, 91, "Longer blur at low fps",
    "Below 60 fps, motion blur lengthens like a slower camera shutter (up to 2x at 30 fps). 60 fps and up look the same. No fps cost. Needs restart.", "NFS_BLUR_SHUTTER", 1, NULL);
RTROW(s_lamps, "graphics.daynight_lamps", SET_LIGHTING, 41, "Street-lamp light pools",
    "Street lamps throw warm pools of light on the road and walls at night. About 2 fps at 4K (112 to 110). Needs restart.", "NFS_DAYNIGHT_LAMPS", 1, need_clock);
RTROW(s_streaks, "graphics.flare_streaks", SET_LIGHTING, 42, "Lamp streaks",
    "Lamps stretch into light trails as you drive fast at night. No measurable fps cost. Needs restart.", "NFS_FLARE_STREAKS", 1, need_clock);
RTROW(s_traffic_lights, "graphics.traffic_headlights", SET_LIGHTING, 43, "Traffic headlights on road",
    "Other cars light the road ahead of them at night. No measurable fps cost. Needs restart.", "NFS_TRAFFIC_HEADLIGHTS", 1, need_clock);
RTROW(s_head_glow, "graphics.headlight_glow", SET_LIGHTING, 44, "Headlight glow",
    "Other cars' headlights show a bright bulb and a small glare at night, in the mirror too. Off draws the PC's faint lamps. No measurable fps cost. Needs restart.", "NFS_HEAD_GLOW", 1, need_clock);
RTROW(s_dusk_look, "graphics.dusk_colours", SET_LIGHTING, 40, "Dawn and dusk colours",
    "Dawn and dusk last longer, with a warm horizon that turns blue overhead. Off changes from day to night faster, without the warm light. No measurable fps cost. Needs restart.", "NFS_DUSK_LOOK", 1, need_clock);
RTROW(s_mirror_lamps, "graphics.mirror_lamps", SET_MIRROR, 55, "Lamp light in mirror",
    "Street lamps and other cars light the road in the mirror at night, as in the main view. About 0.2 ms a frame at 4K. Needs restart.", "NFS_MIRROR_LAMPS", 1, need_lamp_cars);
static const char *const kCarGround[] = {"Retail", "True"};
static Setting s_car_ground = {.id = "graphics.car_ground_mirror", .category = SET_WORLD, .order = 91, .label = "Wet-road car reflection",
    .help = "True mirrors your car about the road under it; Retail mirrors it about its own body, which floats the reflection. No fps cost. Needs restart.",
    .type = SET_CHOICE, .choices = kCarGround, .values = kBin, .nchoices = 2, .def = 1, .env = "NFS_ROAD_REFLECTION_CAR_GROUND", .restart = 1};
RTROW(s_beam, "graphics.headlight_projection", SET_LIGHTING, 44, "Projected headlights",
    "Your low beams light the road, walls and cars ahead like real lamps. About 10 fps at 4K at night (120 to 110). Needs restart.", "NFS_HEADLIGHT_PROJECTION", 1, NULL);
RTROW(s_auto_beam, "graphics.auto_beam", SET_GAMEPLAY, 93, "Automatic high beam",
    "Raises the high beam on dark empty roads and dips it for traffic, lamps and tunnels. About 4 fps at 4K at night (114 to 110). Needs restart.", "NFS_AUTO_BEAM", 1, need_beam);
RTROW(s_lamp_cars, "graphics.lamp_reflections", SET_LIGHTING, 46, "Street-lamp light on cars",
    "Street lamps light and highlight car paint; trees fade above each lamp. About 2 fps at 4K (112 to 110). Needs restart.", "NFS_LAMP_REFLECTIONS", 1, need_lamp_cars);
RTROW(s_local_light, "graphics.car_locallight", SET_LIGHTING, 47, "Nearby lights colour cars",
    "Signs and scenery lights tint cars driving past them. No measurable cost. Needs restart.", "NFS_CAR_LOCALLIGHT", 1, need_clock);
static void register_gfx_rows(void) {
    int rt = rt_menu_ray_tracing(), path = rt_menu_path_tracing();
    if (rt_quality_requested()) {
        s_rt_bounce.def = 2;
        s_rt_bounce.values = kBounceQualityV;
    }
    Setting *rt_rows[] = {&s_rt_shadows, &s_rt_sun, &s_car_shadows, &s_rt_road, &s_rt_bounce, &s_rt_paint};
    for (unsigned i = 0; i < sizeof rt_rows / sizeof *rt_rows; ++i) rt_rows[i]->hidden = !rt;
    s_path.hidden = !path;
    s_rt_info.hidden = rt;
    REG(h_rt); REG(h_exp); REG(s_rt_info); REG(s_rt_shadows); REG(s_rt_sun); REG(s_car_shadows); REG(s_rt_road); REG(s_rt_bounce);
    REG(s_rt_paint); REG(s_blur_shutter); REG(s_path); REG(s_lamps); REG(s_streaks); REG(s_traffic_lights); REG(s_head_glow); REG(s_dusk_look); REG(s_mirror_lamps); REG(s_car_ground); REG(s_beam);
    REG(s_auto_beam); REG(s_lamp_cars); REG(s_local_light);
}

#include "cash_cheat.h"
HEAD(h_cash, "gameplay.h_cash", SET_GAMEPLAY, 130, "Add cash", "One-shot career cash awards, saved with your profile as usual.");
static Setting s_cash20 = {.id = "gameplay.cash_20000", .category = SET_GAMEPLAY, .order = 140, .label = "+20,000",
    .type = SET_INFO, .pref = "", .apply = cash_cheat_20000, .value_text = cash_cheat_status};
static Setting s_cash50 = {.id = "gameplay.cash_50000", .category = SET_GAMEPLAY, .order = 150, .label = "+50,000",
    .type = SET_INFO, .pref = "", .apply = cash_cheat_50000, .value_text = cash_cheat_status};
static Setting s_cash100 = {.id = "gameplay.cash_100000", .category = SET_GAMEPLAY, .order = 160, .label = "+100,000",
    .type = SET_INFO, .pref = "", .apply = cash_cheat_100000, .value_text = cash_cheat_status};
static Setting s_cash_amount = {.id = "gameplay.cash_amount", .category = SET_GAMEPLAY, .order = 170, .label = "Add amount",
    .type = SET_INFO, .pref = "", .apply = cash_cheat_typed, .value_text = cash_cheat_status};

// ---------------- Display ----------------
static const char *const kWindow[] = {"Full screen", "Window"}, *const kWindowV[] = {"1", "0"};
static int window_get(void) { return !user32_fullscreen(); }
static void window_apply(int v) { if (window_get() != v) user32_toggle_fullscreen(); }
static Setting s_window = {.id = "display.window", .category = SET_DISPLAY, .order = 10, .label = "Window mode",
    .help = "Full screen uses the Full screen choice below; Window is resizable, the same as the green button.",
    .type = SET_CHOICE, .choices = kWindow, .values = kWindowV, .nchoices = 2, .env = "NFS_FULLSCREEN", .pref = "",
    .own_pref = 1, .apply = window_apply, .get = window_get};

static const char *const kFullScreen[] = {"Borderless", "Native", "Auto"}, *const kFullScreenV[] = {"borderless", "native", "auto"};
static Setting s_fullscreen = {.id = "display.fullscreen", .category = SET_DISPLAY, .order = 11, .label = "Full screen",
    .help = "Borderless (recommended) keeps Cmd-Tab instant. Native uses its own Space for macOS Game Mode, but on some Macs the graphics chip can get stuck at low speed in long busy scenes. Auto picks Native on the Mac screen and Borderless on any other display. Applies at once.",
    .type = SET_CHOICE, .choices = kFullScreen, .values = kFullScreenV, .nchoices = 3, .def = 0,
    .env = "NFS_FULLSCREEN_MODE", .live_env = 1, .apply = live_picture_apply_fullscreen};
static Setting s_notch = {.id = "display.notch", .category = SET_DISPLAY, .order = 12, .label = "Fill notch area",
    .help = "On: Borderless full screen also draws beside the camera housing on MacBooks that have one (for example 3456x2234 on the 16-inch). Off (default) stays below it. Native full screen is decided by macOS. Applies at once.",
    .type = SET_TOGGLE, .def = 0, .env = "NFS_FULLSCREEN_NOTCH", .live_env = 1, .apply = live_picture_apply_notch};

static const char *const kOverlay[] = {"Off", "Compact", "Full"};
static void overlay_apply(int v) { overlay_set_level(v); }
static Setting s_overlay = {.id = "display.overlay", .category = SET_TESTING, .order = 7, .label = "Performance overlay",
    .help = "Frame rate and timing in the corner, and Full adds a frame-time graph, memory, render, audio and controller details (View menu, Cmd-Option-P).",
    .type = SET_CHOICE, .choices = kOverlay, .nchoices = 3, .env = "NFS_OVERLAY", .pref = "overlay", .own_pref = 1,
    .apply = overlay_apply, .get = overlay_level};

static Setting s_replay_arm = {.id="display.replay_arm", .category=SET_CAPTURE, .order=47,
    .label="Keep the last 30 seconds", .help="Arm or disarm the last 30 seconds of video and stereo sound. Always starts Off. Uses the clip resolution. Video clips and live streaming can share the capture. Disarm leaves other capture actions running.",
    .type=SET_ACTION, .pref="", .apply=replay_arm_action, .value_text=replay_status};
static Setting s_replay_save = {.id="display.replay_save", .category=SET_CAPTURE, .order=48,
    .label="Save last 30 s", .help="Saves the 30 seconds ending when selected to Movies/NFSMW. Wait for warm-up; one save at a time. The buffer stays armed.",
    .type=SET_ACTION, .pref="", .apply=replay_save_action, .value_text=replay_save_status};
static const char *const kReplayKey[]={"F8", "F7", "F6"}, *const kReplayKeyV[]={"f8", "f7", "f6"};
static Setting s_replay_key_enabled = {.id="controls.replay_key_enabled", .category=SET_CAPTURE, .order=49,
    .label="Enable replay shortcut", .help="Enable the save shortcut. Off initially; arm replay separately in Capture. A key assigned in the game's Controls keeps its career binding instead.",
    .type=SET_TOGGLE, .def=0, .env="NFS_REPLAY_KEY_ENABLED"};
static Setting s_replay_key = {.id="controls.replay_key", .category=SET_CAPTURE, .order=50,
    .label="Save replay with key", .help="F8 by default. Used only when Enable replay shortcut is On and this menu is closed. Repeated presses while held save once.",
    .type=SET_CHOICE, .choices=kReplayKey, .values=kReplayKeyV, .nchoices=3, .def=0, .env="NFS_REPLAY_KEY"};
static const char *const kReplayPad[]={"Disabled", "L1 + R1 + L3", "L1 + R1 + R3"}, *const kReplayPadV[]={"off", "l1r1l3", "l1r1r3"};
static Setting s_replay_pad = {.id="controls.replay_pad", .category=SET_CAPTURE, .order=51,
    .label="Save replay with controller", .help="Disabled initially. Press all three within 150 ms; hold saves once. Solo buttons retain career actions after a short recognition delay. Menu and Guide shortcuts take priority; release every button after focus loss or reconnect.",
    .type=SET_CHOICE, .choices=kReplayPad, .values=kReplayPadV, .nchoices=3, .def=0, .env="NFS_REPLAY_PAD"};
static const char *const kClipResolution[] = {"1080p", "1440p", "4K"};
static Setting s_clip_resolution = {.id = "display.clip_resolution", .category = SET_CAPTURE, .order = 44,
    .label = "Clip resolution",
    .help = "Next clip; keeps aspect, never enlarges smaller pictures. Approx MB/min (HEVC / H.264): 1080p 75 / 113, 1440p 133 / 200, 4K 300 / 450 at 16:9; smaller pictures use less.",
    .type = SET_CHOICE, .choices = kClipResolution, .nchoices = 3, .def = CLIPREC_DEFAULT_RESOLUTION};

static Setting s_cliprec = {.id = "display.cliprec", .category = SET_CAPTURE, .order = 43, .label = "Video clip",
    .help = "Record SDR video to Movies/NFSMW, including with HDR output on. Select to start or stop; select again after saving to record another clip. Stereo game sound; always starts Off.",
    .type = SET_ACTION, .pref = "", .apply = cliprec_action, .value_text = cliprec_status};
static Setting s_clips_open = {.id = "display.clips_open", .category = SET_CAPTURE, .order = 45,
    .label = "Show clips in Finder", .help = "Opens Movies/NFSMW in Finder.",
    .type = SET_ACTION, .pref = "", .apply = cliprec_open_folder};

// The key is never a Setting.text value: only constant action/status strings cross this UI.
static Setting s_stream_heading = {.id="display.stream_heading", .category=SET_CAPTURE, .order=60,
    .label="Live streaming", .type=SET_HEADING, .pref=""};
static Setting s_stream_key = {.id="display.stream_key", .category=SET_CAPTURE, .order=61,
    .label="Enter stream key", .help="Opens a secure entry sheet. Remember on this Mac keeps the key for future launches.",
    .type=SET_ACTION, .pref="", .apply=stream_key_edit};
static Setting s_stream_forget = {.id="display.stream_forget", .category=SET_CAPTURE, .order=66,
    .label="Forget stream key", .help="Stops live streaming and removes the key from memory and disk.",
    .type=SET_ACTION, .pref="", .apply=stream_key_forget};
static Setting s_stream_go = {.id="display.stream_go", .category=SET_CAPTURE, .order=63,
    .label="Go live", .help="Starts sending video and stereo sound to YouTube using the entered key. Always starts Off; errors require another explicit Go live.",
    .type=SET_ACTION, .pref="", .apply=stream_key_go};
static Setting s_stream_stop = {.id="display.stream_stop", .category=SET_CAPTURE, .order=64,
    .label="Stop live", .help="Stops uploads and keeps the key for another Go live. Recording and replay continue.",
    .type=SET_ACTION, .pref="", .apply=stream_key_stop};
static Setting s_stream_status = {.id="display.stream_status", .category=SET_CAPTURE, .order=65,
    .label="Stream status", .help="Select to read the current broadcast status.", .type=SET_INFO, .pref="", .value_text=stream_key_status};

// ---------------- Graphics ----------------
// Restart: hc_transform specializes world shaders for float_scene_on, while
// get_shader_variant caches by bytecode/options/material, not that mode.
static const char *const kHdr[] = {"Auto", "Off", "On"}, *const kHdrV[] = {"auto", "off", "edr"};
static Setting s_hdr = {.id = "graphics.hdr_output", .category = SET_PICTURE, .order = 20, .label = "HDR output",
    .help = "Auto follows the display. On requests HDR with SDR fallback. Off uses SDR. HDR cut 4K night racing from 108 to 89 fps in testing. Restart to apply.",
    .type = SET_CHOICE, .choices = kHdr, .values = kHdrV, .nchoices = 3, .def = 0, .env = "NFS_HDR_OUTPUT", .restart = 1};
static void hdr_status(char *buf, int n) { snprintf(buf, (size_t)n, "%s", render_hdr_output_status()); }
static Setting s_hdr_status = {.id = "graphics.hdr_status", .category = SET_PICTURE, .order = 21, .label = "HDR status",
    .help = "The current output. SDR fallback keeps your HDR preference for when the screen has HDR headroom; split screen uses SDR.",
    .type = SET_INFO, .value_text = hdr_status};
static const char *const kFrameLimit[] = {"Off", "120", "60", "40"};
static const char *const kFrameLimitV[] = {"off", "120", "60", "40"};
static void presentation_apply(int v) { (void)v; RenderPresentation ps; render_presentation_stats(&ps); }
static Setting s_framelimit = {.id = "graphics.frame_rate_limit", .category = SET_DISPLAY, .order = 20, .label = "Frame rate limit",
    .help = "Caps the frames shown, live: at 120 Hz choose 120, 60 or 40 fps (at 60 Hz, 40 gives 30 fps), while the simulation keeps real time.",
    .type = SET_CHOICE, .choices = kFrameLimit, .values = kFrameLimitV, .nchoices = 4, .env = "NFS_FRAME_LIMIT", .apply = presentation_apply};
static const char *vrr_needs(void) {
    return window_get() || s_fullscreen.value == 0 ? "Choose Display > Window mode > Full screen and Full screen > Native." : NULL;
}
static Setting s_vrr = {.id = "graphics.variable_refresh", .category = SET_EFFECTS, .order = 90, .label = "Variable refresh pacing",
    .help = "Requires Native full screen and a compatible display. Borderless and windowed modes do not use adaptive pacing.",
    .type = SET_TOGGLE, .env = "NFS_VRR", .needs = vrr_needs, .apply = presentation_apply};
static const char *const kX360Pc[] = {"X360", "PC"}, *const kX360PcV[] = {"x360", "pc"};
static const char *const kPcX360[] = {"PC", "X360"}, *const kPcX360V[] = {"pc", "x360"};
static void postfx_apply(int v) { x360_post_set_chain(v == 0); }
static Setting s_postfx = {.id = "graphics.postfx", .category = SET_EFFECTS, .order = 20, .label = "Post-processing",
    .help = "X360 adds exposure, bloom, blur, depth of field and vignette. Its colour grade and speed blur together took 0.99 ms at 4K at night in SDR. PC keeps the original look.",
    .type = SET_CHOICE, .choices = kX360Pc, .values = kX360PcV, .nchoices = 2, .env = "NFS_POSTFX", .apply = postfx_apply};
static void tone_apply(int v) { x360_set_tone_curve(v == 1); }
static Setting s_tone = {.id = "graphics.tone_curve", .category = SET_EFFECTS, .order = 30, .label = "Tone curve",
    .help = "PC keeps the PC's colour-bloom curve with a brighter sky; X360 uses the X360's black-bloom curve for both terms.",
    .type = SET_CHOICE, .choices = kPcX360, .values = kPcX360V, .nchoices = 2, .env = "NFS_TONE_CURVE", .apply = tone_apply};
// BEGIN private car settings
#include "private_cars.h"
static Setting s_later_cars = {.id="cars.later_games", .category=SET_GAMEPLAY, .order=95,
    .label="Cars from later games", .help="Use approved installed cars. Takes effect after restart.",
    .type=SET_TOGGLE,
#if defined(NFS_PUBLIC) && NFS_PUBLIC
    .def=0,
#else
    .def=1,
#endif
    .restart=1};
#if !defined(NFS_PUBLIC) || !NFS_PUBLIC
static Setting s_traffic_pilot = {.id="cars.traffic_pilot", .category=SET_GAMEPLAY, .order=98,
    .label="Traffic sedan pilot", .help="Allow the approved installed traffic sedan. Takes effect after restart.",
    .type=SET_CHOICE, .choices=(const char *const[]){"Off","On"},
    .values=(const char *const[]){"off","on"}, .nchoices=2, .def=0,
    .env="NFS_TRAFFIC_PILOT", .restart=1};
static Setting h_original_cars = {.id="cars.original_models", .category=SET_GAMEPLAY, .order=180,
    .label="Use original MW model", .type=SET_HEADING};
static const char *const original_car_names[] = {PRIVATE_CARS_SWAP_NAMES};
static Setting s_original_cars[14];
static char original_car_ids[14][64];
static void register_private_car_settings(void) {
    settings_add(&s_later_cars); settings_add(&s_traffic_pilot); settings_add(&h_original_cars);
    for (unsigned i=0;i<14;++i) {
        snprintf(original_car_ids[i],sizeof original_car_ids[i],"cars.original.%s",original_car_names[i]);
        s_original_cars[i]=(Setting){.id=original_car_ids[i], .category=SET_GAMEPLAY, .order=181+(int)i,
            .label=original_car_names[i], .help="On uses the original MW model. Takes effect after restart.",
            .type=SET_TOGGLE, .restart=1};
        settings_add(&s_original_cars[i]);
    }
}
#else
static void public_car_status(char *buf,int n) {
    const char *error=private_cars_error();
    if (*error) snprintf(buf,n,"Imports unavailable: %s",error);
    else if (!private_cars_count()) snprintf(buf,n,"No imported cars active");
    else snprintf(buf,n,"%zu imported cars active",private_cars_count());
}
static Setting s_imported_car_status={.id="cars.imported_status",.category=SET_GAMEPLAY,.order=96,
    .label="Imported cars",.help="Manage installed cars in Setup. Changes take effect after restart.",
    .type=SET_INFO,.pref="",.value_text=public_car_status};
#endif
// END private car settings
static void paint_apply(int v) { materials_set_car_paint(v == 0); }
static Setting s_paint = {.id = "graphics.car_paint", .category = SET_CARS, .order = 10, .label = "Car paint",
    .help = "X360 colours paint highlights with sunlight at no measurable frame cost. PC uses a fixed highlight.",
    .type = SET_CHOICE, .choices = kX360Pc, .values = kX360PcV, .nchoices = 2, .env = "NFS_CAR_PAINT", .live_from_default = 1, .apply = paint_apply};
static const char *const kTraffic[] = {"Off", "On"}, *const kTrafficV[] = {"off", "on"};
static Setting s_traffic = {.id = "graphics.traffic_detail", .category = SET_CARS, .order = 25, .label = "Traffic detail",
    .help = "On applies your car glass treatment to traffic windows and uses racer model distances. Off keeps the original traffic materials and distances.",
    .type = SET_CHOICE, .choices = kTraffic, .values = kTrafficV, .nchoices = 2, .def = 1,
    .env = "NFS_TRAFFIC_DETAIL", .apply = traffic_detail_set};
static void glass_apply(int v) { materials_set_car_glass(v == 1); }
static Setting s_glass = {.id = "graphics.car_glass", .category = SET_CARS, .order = 20, .label = "Car glass",
    .help = "PC keeps the retuned car windows, while X360 uses the console's window opacity and stronger reflections.",
    .type = SET_CHOICE, .choices = kPcX360, .values = kPcX360V, .nchoices = 2, .def = 1, .env = "NFS_CAR_GLASS", .apply = glass_apply};
static const char *const kRealMaterials[] = {"Off", "Glass", "Chrome", "All"};
static const char *const kRealMaterialsV[] = {"off", "glass", "chrome", "all"};
static Setting s_real_materials = {.id = "graphics.realworld_materials", .category = SET_CARS, .order = 42, .label = "Realistic glass and chrome",
    .help = "Adds clear window optics and polished chrome highlights to selected car materials.",
    .type = SET_CHOICE, .choices = kRealMaterials, .values = kRealMaterialsV, .nchoices = 4, .def = 1,
    .env = "NFS_REALWORLD_MATERIALS", .apply = realworld_materials_set};
static const char *const kHeadlamp[] = {"Retail", "Clear"}, *const kHeadlampV[] = {"retail", "clear"};
static void headlamp_apply(int v) { materials_set_headlamp_glass(v == 1); }
static Setting s_headlamp = {.id = "graphics.headlamp_glass", .category = SET_CARS, .order = 41, .label = "Headlamp glass",
    .help = "Retail keeps the original lamp shading. Clear makes headlamp covers transparent over their reflectors; native PC glass stays unchanged.",
    .type = SET_CHOICE, .choices = kHeadlamp, .values = kHeadlampV, .nchoices = 2, .def = 1, .env = "NFS_HEADLAMP_GLASS", .apply = headlamp_apply};
static void carnm_apply(int v) { materials_set_car_normals(v); }
static const char *const kCarnm[] = {"PC", "X360", "Port"}, *const kCarnmV[] = {"pc", "x360", "port"};
static Setting s_carnm = {.id = "graphics.car_normals", .category = SET_CARS, .order = 30, .label = "Tyre and badge detail",
    .help = "X360 adds the console's bump detail to tyre sidewalls, tread and badges (needs the X360 car paint on); PC keeps them flat. Port also adds tread grooves generated from the PC files where the console files are missing.",
    .type = SET_CHOICE, .choices = kCarnm, .values = kCarnmV, .nchoices = 3, .def = 2, .env = "NFS_CAR_NORMALMAPS", .apply = carnm_apply};
static const char *const kFlake[] = {"PC", "X360", "Generated"};
static const char *const kFlakeV[] = {"pc", "x360", "generated"};
static void flake_apply(int v) { materials_set_car_flake(v); }
static Setting s_flake = {.id = "graphics.car_flake", .category = SET_CARS, .order = 35, .label = "Paint flake",
    .help = "X360 uses console noise. Generated adds enlarged metallic grains close to the camera without extra files. PC keeps paint smooth; needs enhanced car paint and shadows.",
    .type = SET_CHOICE, .choices = kFlake, .values = kFlakeV, .nchoices = 3, .def = 1, .env = "NFS_CAR_FLAKE", .apply = flake_apply};
static void grass_apply(int v) { materials_set_grass(v == 1); }
static void trees_apply(int v) { materials_set_trees(v == 1); }
static Setting s_trees = {.id = "graphics.trees", .category = SET_WORLD, .order = 55, .label = "Tree shading",
    .help = "PC lights tree leaves by their flat faces, X360 shades each tree as a soft ball with a lit side and a brighter shade (trees without X360 data keep PC).",
    .type = SET_CHOICE, .choices = kPcX360, .values = kPcX360V, .nchoices = 2, .def = 1, .env = "NFS_TREES", .apply = trees_apply};
static void water_apply(int v) { materials_set_water(v != 0); }   // the provider (X360 or Port) is fixed at start
static void particles_apply(int v) {
    materials_set_particles(v == 3 ? 2 : v != 2);   // 2: the X360 choice (the only one that runs it without console files)
    particles_physical_set(v == 1);
}
static Setting s_particles = {.id = "graphics.particles", .category = SET_WORLD, .order = 75, .label = "Particles",
    .help = "PC and X360 keep their own shading and sizes. Retail uses X360. Physical adds surface fading and lighting. Held frames showed a median GPU increase of 0.107 ms.",
    .type = SET_CHOICE, .choices = (const char *const[]){"Retail", "Physical", "PC", "X360"},
    .values = (const char *const[]){"retail", "physical", "pc", "x360"}, .nchoices = 4, .def = 1,
    .env = "NFS_PARTICLES", .apply = particles_apply};
static Setting s_tyre_spray = {.id = "graphics.tyre_spray", .category = SET_WORLD, .order = 76, .label = "Tyre spray",
    .help = "Natural takes its light from the sky and streetlights. Bright is whiter. Both grow with speed and cost about 1.8 ms a frame in 4K city rain. Original is the thinner PC spray. Needs Particles on Physical.",
    .type = SET_CHOICE, .choices = (const char *const[]){"Natural", "Bright", "Original"},
    .values = (const char *const[]){"natural", "bright", "original"}, .nchoices = 3, .def = 0,
    .env = "NFS_TYRE_SPRAY", .apply = tyre_spray_set};
static void aux_apply(int v) { auxlights_set_enabled(v == 1); }
static Setting s_aux = {.id = "graphics.scenery_lights", .category = SET_LIGHTING, .order = 45, .label = "Scenery lights",
    .help = "PC keeps the original scenery lighting, while X360 adds tunnel and road lights on exactly matched scenery (unmatched scenery keeps PC lighting).",
    .type = SET_CHOICE, .choices = kPcX360, .values = kPcX360V, .nchoices = 2, .def = 1, .env = "NFS_AUX_LIGHTS", .apply = aux_apply};
static const char *const kWater[] = {"PC", "X360", "Port"}, *const kWaterV[] = {"pc", "x360", "port"};
static Setting s_water = {.id = "graphics.water", .category = SET_WORLD, .order = 60, .label = "Water",
    .help = "PC shows animated water. X360 (complete console files) adds wave normals, reflections and sun highlights; Port adds its own wave normals and reflections and is the default without console files. Both cost a reflection pass near water. Restart after changing provider.",
    .type = SET_CHOICE, .choices = kWater, .values = kWaterV, .nchoices = 3, .def = 1, .env = "NFS_WATER", .restart = 1, .apply = water_apply};
static void bglass_apply(int v) { materials_set_building_glass(v != 0); }   // the provider (X360 or Port) is fixed at start
static const char *const kBglass[] = {"PC", "X360", "Port"}, *const kBglassV[] = {"pc", "x360", "port"};
static Setting s_bglass = {.id = "graphics.building_glass", .category = SET_WORLD, .order = 70, .label = "Building glass",
    .help = "PC slides a reflection with the view, X360 (complete console files) reflects by viewing angle with Fresnel edges and sun glints, Port keeps PC glass with the reflection laid over each building's height (the default without console files). Car glass is separate. Restart after changing provider.",
    .type = SET_CHOICE, .choices = kBglass, .values = kBglassV, .nchoices = 3, .def = 1, .env = "NFS_BUILDING_GLASS", .restart = 1, .apply = bglass_apply};
static Setting s_grass = {.id = "graphics.grass", .category = SET_WORLD, .order = 50, .label = "Grass",
    .help = "PC draws flat grass. X360 adds layers near the camera and costs about 4 ms at 4K. Missing assets keep the PC grass.",
    .type = SET_CHOICE, .choices = kPcX360, .values = kPcX360V, .nchoices = 2, .def = 1, .env = "NFS_GRASS", .apply = grass_apply};
static const char *const kWorldLight[] = {"Neutral", "Original"}, *const kWorldLightV[] = {"neutral", "original"};
static void worldlight_apply(int v) { lighting_set_world(v == 0); }
static Setting s_worldlight = {.id = "graphics.world_lighting", .category = SET_LIGHTING, .order = 10, .label = "World lighting",
    .help = "Neutral gives daylight sun that turns warm when low with softer blue shade, while Original keeps the game's authored lighting.",
    .type = SET_CHOICE, .choices = kWorldLight, .values = kWorldLightV, .nchoices = 2, .def = 0, .env = "NFS_WORLD_LIGHTING",
    .apply = worldlight_apply};
static const char *const kRefl[] = {"X360 (half screen)", "PC (320x240)"};
static void reflection_apply(int v) { x360_set_reflection(v == 0); }
static Setting s_refl = {.id = "graphics.road_reflection", .category = SET_WORLD, .order = 90, .label = "Road reflection",
    .help = "How sharp the reflection on wet roads is, the X360's half-screen resolution or the PC's 320x240.", .type = SET_CHOICE, .choices = kRefl, .values = kX360PcV, .nchoices = 2,
    .env = "NFS_ROAD_REFLECTION", .apply = reflection_apply};
static void ripples_apply(int v) { materials_set_rain_ripples(v != 1); }
static Setting s_rain_cover = {.id = "graphics.rain_cover", .category = SET_WORLD, .order = 103,
    .label = "Rain stays out from under roofs", .help = "Roofs block rain, lens drops and ripples. Roads dry as usual. At 4K, On ran at 112.0 fps and Off at 112.3 fps.",
    .type = SET_TOGGLE, .def = 1, .env = "NFS_RAIN_COVER", .apply = rain_cover_set};
static const char *const kRipples[] = {"X360", "PC", "Port"};
static const char *const kRipplesV[] = {"x360", "pc", "port"};
static Setting s_ripples = {.id = "graphics.rain_ripples", .category = SET_WORLD, .order = 100, .label = "Rain ripples",
    .help = "Wet-road raindrop rings. X360 uses complete console files; Port uses authored frames. PC keeps a still reflection. Restart after changing provider.",
    .type = SET_CHOICE, .choices = kRipples, .values = kRipplesV, .nchoices = 3, .env = "NFS_RAIN_RIPPLES", .restart = 1,
    .apply = ripples_apply};
static const char *const kRoadFilm[] = {"Retail", "Water film"};
static const char *const kRoadFilmV[] = {"0", "1"};
static Setting s_roadfilm = {.id = "graphics.road_film", .category = SET_WORLD, .order = 92, .label = "Wet road reflection",
    .help = "Retail keeps the original reflection. Water film reduces it by the viewing angle of an air/water surface. Rain ripples are independent.",
    .type = SET_CHOICE, .choices = kRoadFilm, .values = kRoadFilmV, .nchoices = 2, .def = 0,
    .env = "NFS_ROAD_FILM", .apply = roadfilm_set};
static void parallax_apply(int v) { materials_set_parallax(v == 0); }
static Setting s_parallax = {.id = "graphics.parallax", .category = SET_WORLD, .order = 85, .label = "Wall and kerb depth",
    .help = "X360 shifts normal-mapped walls, kerbs and cliffs with the viewing angle and darkens them faster away from the sun, while PC leaves them flat.",
    .type = SET_CHOICE, .choices = kX360Pc, .values = kX360PcV, .nchoices = 2, .env = "NFS_PARALLAX", .apply = parallax_apply};
static const char *const kDrops[] = {"X360", "PC", "PC, before post"}, *const kDropsV[] = {"x360", "pc", "pc_before"};
static void drops_apply(int v) { x360_post_set_raindrops(v == 0 ? 2 : v == 1 ? 1 : 0); }
static Setting s_drops = {.id = "graphics.raindrops", .category = SET_WORLD, .order = 105, .label = "Raindrops on the lens",
    .help = "X360 draws lens drops after post-processing, using port optics if console textures are missing. PC keeps the original drops. Both held 120 fps in rain.",
    .type = SET_CHOICE, .choices = kDrops, .values = kDropsV, .nchoices = 3, .env = "NFS_RAINDROPS", .apply = drops_apply};
static const char *const kSpeedBlur[] = {"Off", "X360", "Strong"}, *const kSpeedBlurV[] = {"off", "x360", "strong"};
static void speed_blur_apply(int v) { x360_post_set_speed_blur(v); }
static Setting s_speedblur = {.id = "graphics.speed_blur", .category = SET_PICTURE, .order = 90, .label = "Speed blur",
    .help = "Zoom blur keeps the car and centre sharp. Strong is 1.5 times the X360 length. Blur and colour grading together took 0.99 ms at 4K at night in SDR.",
    .type = SET_CHOICE, .choices = kSpeedBlur, .values = kSpeedBlurV, .nchoices = 3, .def = 1, .env = "NFS_SPEED_BLUR",
    .apply = speed_blur_apply};
static const char *const kGlow[] = {"X360 (scaled to screen)", "Tight (16 px)", "None (per pixel)"}, *const kGlowV[] = {"x360", "tight", "pixel"};
static void glow_apply(int v) { x360_post_set_curve_glow(v); }
static Setting s_glow = {.id = "graphics.curve_glow", .category = SET_EFFECTS, .order = 40, .label = "Tone curve glow",
    .help = "How wide the tone curve's local glow spreads: X360 scales it to the screen at any resolution, Tight shows halos on edges at 4K.",
    .type = SET_CHOICE, .choices = kGlow, .values = kGlowV, .nchoices = 3, .env = "NFS_CURVE_GLOW", .apply = glow_apply};
static const char *const kBloomSurf[] = {"Glow", "Halo only", "Natural (eye)"}, *const kBloomSurfV[] = {"glow", "halo", "natural"};
static void bloom_surf_apply(int v) { x360_post_set_bloom_surfaces(v); }
static Setting s_bloomsurf = {.id = "graphics.bloom_surfaces", .category = SET_EFFECTS, .order = 50, .label = "Bloom style",
    .help = "Natural spreads glare softly as the eye sees it, Glow brightens bright areas over themselves, and Halo draws a ring around them.",
    .type = SET_CHOICE, .choices = kBloomSurf, .values = kBloomSurfV, .nchoices = 3, .def = 2, .env = "NFS_BLOOM_SURFACES", .apply = bloom_surf_apply};
static const char *const kHigh[] = {"Roll off", "Clip"}, *const kHighV[] = {"rolloff", "clip"};
static void high_apply(int v) { x360_post_set_highlights(v); }
static Setting s_high = {.id = "graphics.highlights", .category = SET_EFFECTS, .order = 70, .label = "Highlights",
    .help = "Roll off eases bright car paint and glare into white like a camera or the eye, while Clip cuts them off at flat white.",
    .type = SET_CHOICE, .choices = kHigh, .values = kHighV, .nchoices = 2, .def = 0, .env = "NFS_HIGHLIGHTS", .apply = high_apply};
static const char *const kBand[] = {"Smooth", "Off"}, *const kBandV[] = {"smooth", "off"};
static void band_apply(int v) { x360_post_set_deband(v); }
static Setting s_band = {.id = "graphics.deband", .category = SET_EFFECTS, .order = 80, .label = "Smooth sky gradients",
    .help = "Smooth removes the steps in sky gradients with deband and fine dither, while Off shows the 8-bit image as drawn.",
    .type = SET_CHOICE, .choices = kBand, .values = kBandV, .nchoices = 2, .def = 0, .env = "NFS_DEBAND", .apply = band_apply};
// Keep the old slider's saved numeric spellings and default; `main` names the existing x1.0 behavior explicitly.
static const char *kMirrorExposure[] = {"50%", "60%", "70%", "80%", "90%", "100% (default)", "110%", "120%",
    "130%", "140%", "150%", "160%", "170%", "180%", "190%", "200%", "Follow main view"};   // the X360's is marked at start
static const char *const kMirrorExposureV[] = {"0.5", "0.6", "0.7", "0.8", "0.9", "1", "1.1", "1.2", "1.3", "1.4",
    "1.5", "1.6", "1.7", "1.8", "1.9", "2", "main"};
static void mirror_apply(int v) { x360_post_set_mirror_exposure(v == 16 ? 0 : (50 + 10 * v) / 100.0f); }
static Setting s_mirror = {.id = "graphics.mirror_exposure", .category = SET_MIRROR, .order = 10, .label = "Mirror brightness",
    .help = "How bright the rear-view mirror picture is; (X360) marks the console's, and Follow main view matches the main view's exposure.",
    .type = SET_CHOICE, .choices = kMirrorExposure, .values = kMirrorExposureV, .nchoices = N(kMirrorExposure), .def = 5,
    .env = "NFS_MIRROR_EXPOSURE", .apply = mirror_apply};
static const char *const kMirrorSize[] = {"PC (256x256)", "50% of screen size", "67% of screen size", "100% of screen size"},
                         *const kMirrorSizeV[] = {"pc", "50", "67", "100"};
static void mirror_size_apply(int v) { static const int pct[] = {0, 50, 67, 100}; mirror_set_size(pct[v]); }
static Setting s_mirrorsize = {.id = "graphics.mirror_size", .category = SET_MIRROR, .order = 20, .label = "Mirror resolution",
    .help = "Choose PC (256x256) or a share of the mirror's screen size. At 100% with Full detail there was no measurable GPU slowdown.",
    .type = SET_CHOICE, .choices = kMirrorSize, .values = kMirrorSizeV, .nchoices = 4, .def = 3, .env = "NFS_MIRROR_SIZE", .apply = mirror_size_apply};
static const char *const kMirrorDetail[] = {"PC (reduced)", "Full (as the main view)"}, *const kMirrorDetailV[] = {"pc", "full"};
static Setting s_mirrordetail = {.id = "graphics.mirror_detail", .category = SET_MIRROR, .order = 30, .label = "Mirror world detail",
    .help = "Full uses the main view's scenery detail and adds about 0.3 ms of CPU time per frame. PC skips small objects and uses simpler models.",
    .type = SET_CHOICE, .choices = kMirrorDetail, .values = kMirrorDetailV, .nchoices = 2, .def = 1, .env = "NFS_MIRROR_DETAIL", .apply = mirror_set_detail};
static const char *const kMirrorView[] = {"Natural, 45 deg across", "Natural, 60 deg across", "Natural, 75 deg across", "Natural, 90 deg across", "PC (110 deg, squeezed)"},
                         *const kMirrorViewV[] = {"45", "60", "75", "90", "pc"};
static void mirror_view_apply(int v) { static const float d[] = {45, 60, 75, 90, 0}; mirror_set_view(d[v]); }
static Setting s_mirrorview = {.id = "graphics.mirror_view", .category = SET_MIRROR, .order = 40, .label = "Mirror view",
    .help = "Natural shows the world undistorted this wide across, while PC squeezes a square 110 degree view sideways 3.7 times.",
    .type = SET_CHOICE, .choices = kMirrorView, .values = kMirrorViewV, .nchoices = 5, .def = 1, .env = "NFS_MIRROR_VIEW", .apply = mirror_view_apply};
static const char *const kMirrorOnOff[] = {"Off (PC)", "On"}, *const kMirrorOnOffV[] = {"off", "on"};
static void mirror_fog_apply(int v) { mirror_set_fog(v); }
static Setting s_mirrorfog = {.id = "graphics.mirror_fog", .category = SET_MIRROR, .order = 50, .label = "Mirror fog",
    .help = "On fades distant scenery in the mirror into the haze as in the main view, while Off is the PC's fog-free mirror.",
    .type = SET_CHOICE, .choices = kMirrorOnOff, .values = kMirrorOnOffV, .nchoices = 2, .def = 1, .env = "NFS_MIRROR_FOG", .apply = mirror_fog_apply};
static Setting s_mirrormsaa = {.id = "graphics.mirror_msaa", .category = SET_MIRROR, .order = 60, .label = "Mirror anti-aliasing",
    .help = "On matches the main view. Off leaves edges jagged. At 4K with 4x, GPU time was 9.2 ms On and 7.0 ms Off, with about 1.5 ms of run-to-run variation.",
    .type = SET_CHOICE, .choices = kMirrorOnOff, .values = kMirrorOnOffV, .nchoices = 2, .def = 1, .env = "NFS_MIRROR_MSAA", .apply = mirror_set_msaa};
static const char *const kDetail[] = {"PC", "Far (2x)", "Max (4x)"}, *const kDetailV[] = {"pc", "2", "4"};
void detail_set_distance(int v);
static Setting s_detail = {.id = "graphics.detail_distance", .category = SET_PICTURE, .order = 110, .label = "Detail distance",
    .help = "How far scenery keeps its full-detail models and small objects stay drawn, where PC matches the PC at this resolution.",
    .type = SET_CHOICE, .choices = kDetail, .values = kDetailV, .nchoices = 3, .def = 0, .env = "NFS_DETAIL_DISTANCE",
    .apply = detail_set_distance};
static const char *const kStream[] = {"Ahead (no pop-in)", "PC"}, *const kStreamV[] = {"ahead", "pc"};
void streaming_set_mode(int v);
static void stream_apply(int v) { streaming_set_mode(v == 0); }
static Setting s_stream = {.id = "graphics.world_streaming", .category = SET_WORLD, .order = 120, .label = "Load scenery ahead",
    .help = "Ahead loads scenery early to reduce pop-in. It used 150 MB more memory in a test drive. PC loads each zone as you enter.",
    .type = SET_CHOICE, .choices = kStream, .values = kStreamV, .nchoices = 2, .def = 0, .env = "NFS_WORLD_STREAMING",
    .live_from_default = 1, .apply = stream_apply};
static const char *const kOnOff[] = {"X360", "PC"}, *const kOnOffV[] = {"on", "off"};   // shown X360 / PC, saved on / off
static Setting s_hdtex = {.id = "graphics.hd_textures", .category = SET_PICTURE, .order = 130, .label = "HD textures",
    .help = "X360 uses larger matching world textures from the generated set, with no measurable frame-time cost. PC keeps the original textures.",
    .type = SET_CHOICE, .choices = kOnOff, .values = kOnOffV, .nchoices = 2, .env = "NFS_X360_TEXTURES", .restart = 1};
static Setting s_uitex = {.id = "graphics.ui_textures", .category = SET_PICTURE, .order = 140, .label = "Xbox 360 menu art",
    .help = "X360 uses the console's better texture formats for menu, HUD and font textures at the same size.",
    .type = SET_CHOICE, .choices = kOnOff, .values = kOnOffV, .nchoices = 2, .env = "NFS_X360_UI_TEXTURES", .restart = 1};
static const char *const kFit[] = {"X360", "X360 range only", "PC"}, *const kFitV[] = {"x360", "x360range", "pc"};
static Setting s_fit = {.id = "graphics.shadow_fit", .category = SET_LIGHTING, .order = 39, .label = "Sun shadow coverage",
    .help = "X360 uses the console camera, white border and front-face culling. Its larger 1600x1600 map adds about 0.2 ms of GPU time. Set shadow quality in Video options.",
    .type = SET_CHOICE, .choices = kFit, .values = kFitV, .nchoices = 3, .env = "NFS_SHADOW_FIT", .apply = x360_set_shadow_fit};

// ---------------- Audio ----------------
static Setting s_limiter = {.id = "audio.peak_limiter", .category = SET_AUDIO, .order = 40, .label = "Peak limiter",
    .help = "Stops loud game sounds distorting while keeping the surround balance, adding up to 2 ms (movies are unaffected).",
    .type = SET_TOGGLE, .def = 1, .env = "NFS_AUDIO_LIMITER", .apply = ds_set_peak_limiter};
static const char *const kSpeakerLayout[] = {"Game (±45°/±135°)", "ITU 5.1 (±30°/±110°)"};
static const char *const kSpeakerLayoutV[] = {"game", "itu"};
static Setting s_speaker_layout = {.id = "audio.speaker_layout", .category = SET_AUDIO, .order = 30, .label = "Speaker layout",
    .help = "Game keeps the original speaker angles, while ITU 5.1 puts the fronts at 30 degrees and surrounds at 110 with smooth positional gains.",
    .type = SET_CHOICE, .choices = kSpeakerLayout, .values = kSpeakerLayoutV, .nchoices = 2,
    .env = "NFS_SPEAKER_LAYOUT", .restart = 1};
static const char *const kEngSnd[] = {"Retail", "Realistic"}, *const kEngSndV[] = {"retail", "realistic"};
static Setting s_engine_sound = {.id = "audio.engine_sound", .category = SET_AUDIO, .order = 35, .label = "Engine sound",
    .help = "Retail plays your engine from one point. Realistic places it at the engine, spreads nearby vehicles across speakers and plays road noise at the wheels.",
    .type = SET_CHOICE, .choices = kEngSnd, .values = kEngSndV, .nchoices = 2, .def = 1, .env = "NFS_ENGINE_SOUND", .apply = posaudio_set_engine_sound};
static const char *const kAudio[] = {"Automatic", "Dolby TrueHD 5.1 (lossless)", "Dolby Digital Plus 5.1", "Dolby Digital 5.1", "PCM 5.1", "Stereo"};
static const char *const kAudioV[] = {"auto", "truehd", "ddp", "dd", "pcm51", "stereo"};
static int audio_get(void) {
    const char *p = app_pref("audio_output");
    for (int i = 0; p && *p && i < N(kAudioV); ++i) if (!strcasecmp(p, kAudioV[i])) return i;
    return 0;
}
static void audio_apply(int v) { app_pref_set("audio_output", kAudioV[v]); ds_set_output_choice(kAudioV[v]); }   // as the Audio menu
static Setting s_audio = {.id = "audio.output", .category = SET_AUDIO, .order = 10, .label = "Output",
    .help = "Automatic picks Dolby TrueHD for devices that take it, else Dolby Digital or PCM, and the output reopens at once.",
    .type = SET_CHOICE, .choices = kAudio, .values = kAudioV, .nchoices = N(kAudio), .env = "NFS_AUDIO", .pref = "audio_output",
    .own_pref = 1, .apply = audio_apply, .get = audio_get};
static void audio_now(char *buf, int n) {
    const char *mode = NULL;
    int live = -2;
    uint64_t under = 0;
    if (!dsound_output_info(&mode, &live, &under)) { snprintf(buf, (size_t)n, "no sound device yet"); return; }
    snprintf(buf, (size_t)n, "%s%s%s", live > 0 ? (mode ? mode : "?") : live == 0 ? "silent (NFS_AUDIO=null)" : "waiting for a device",
             live > 0 ? " on " : "", live > 0 ? report_audio_device() : "");
}
static Setting s_audio_now = {.id = "audio.now", .category = SET_AUDIO, .order = 20, .label = "Playing now", .type = SET_INFO,
    .help = "The format the game's sound goes out in, and the device it plays on.", .value_text = audio_now};

// ---------------- Controls ----------------
static const char *const kMenuBtn[] = {"Touchpad click", "PS / Guide button", "L3 + R3 (hold)", "Create / View (hold)"};
static const char *const kMenuBtnV[] = {"touchpad", "home", "l3r3", "view"};
static Setting s_menubtn = {.id = "controls.menu_button", .category = SET_CONTROLS, .order = 10, .label = "Button that opens this menu",
    .help = "Picks the controller button that opens and closes this menu: the touchpad click on DualSense and DualShock 4, else View held or Guide.",
    .type = SET_CHOICE, .choices = kMenuBtn, .values = kMenuBtnV, .nchoices = N(kMenuBtn), .env = "NFS_MENU_BUTTON"};
static const char *const kLayout[] = {"PlayStation", "Xbox"}, *const kLayoutV[] = {"playstation", "xbox"};
static void layout_apply(int v) { user32_set_pad_layout_xbox(v); }
static Setting s_layout;
static int layout_get(void) {                 // with no pick, the active pad's own console layout: also the row's default
    s_layout.def = !user32_pad_native();
    return user32_pad_layout_xbox();
}
static Setting s_layout = {.id = "controls.pad_layout", .category = SET_CONTROLS, .order = 20, .label = "Button layout",
    .help = "PlayStation follows the PS2 manual's layout and Xbox the Xbox manual's, and menus show each console's buttons and prompts. Until you pick one, each controller gets its own console's.",
    .type = SET_CHOICE, .choices = kLayout, .values = kLayoutV, .nchoices = 2, .env = "NFS_PAD_LAYOUT", .pref = "pad_layout",
    .own_pref = 1, .apply = layout_apply, .get = layout_get};
static const char *const kPrompts[] = {"Automatic", "Console glyphs", "PC keycaps"}, *const kPromptsV[] = {"auto", "console", "pc"};
static Setting s_prompts = {.id = "controls.prompts", .category = SET_CONTROLS, .order = 30, .label = "Button prompts",
    .help = "Automatic shows console glyphs while a controller is in use and keycaps after a key press or the mouse.",
    .type = SET_CHOICE, .choices = kPrompts, .values = kPromptsV, .nchoices = 3, .env = "NFS_BUTTON_PROMPTS", .restart = 1};
static const char *const kPads[] = {"1 (single player)", "2 (split-screen)"}, *const kPadsV[] = {"1", "2"};
static Setting s_pads = {.id = "controls.pads", .category = SET_CONTROLS, .order = 35, .label = "Split-screen (second controller)",
    .help = "2 lets a second controller join: Quick Race then offers Split Screen, each player with their own half.",
    .type = SET_CHOICE, .choices = kPads, .values = kPadsV, .nchoices = 2, .env = "NFS_PADS", .restart = 1};
static const char *const kOffOnL[] = {"Off", "On"}, *const kOffOnV[] = {"off", "on"};
static void rumble_apply(int v) { rumble_set_enabled(v); }
static Setting s_rumble = {.id = "controls.rumble", .category = SET_CONTROLS, .order = 70, .label = "Rumble",
    .help = "Rumbles the controller with the X360 rumble model (the game's own Rumble option must be on too).",
    .type = SET_TOGGLE, .choices = kOffOnL, .values = kOffOnV, .nchoices = 2, .def = 1, .env = "NFS_RUMBLE", .apply = rumble_apply};
static const char *const kSurfaceLabels[] = {"Off", "Light"}, *const kPropLabels[] = {"By speed", "By impact"}, *const kX360OnV[] = {"x360", "on"};
static void surfaces_apply(int v) { feedback_set_surfaces(v); }
static Setting s_rumble_surfaces = {.id = "controls.rumble_surfaces", .category = SET_CONTROLS, .order = 80, .label = "Rumble on cobbles",
    .help = "Adds a light road texture to cobble, stone and railroad that rises with speed, which the X360 felt like asphalt.",
    .type = SET_TOGGLE, .choices = kSurfaceLabels, .values = kX360OnV, .nchoices = 2, .def = 1, .env = "NFS_RUMBLE_SURFACES", .apply = surfaces_apply};
static void props_apply(int v) { feedback_set_props(v); }
static Setting s_rumble_props = {.id = "controls.rumble_props", .category = SET_CONTROLS, .order = 90, .label = "Prop hit rumble",
    .help = "Boxes, cones and other props rumble by how hard they were hit, while X360 rumbled by your speed so a box at 50 m/s felt like a wall.",
    .type = SET_TOGGLE, .choices = kPropLabels, .values = kX360OnV, .nchoices = 2, .def = 1, .env = "NFS_RUMBLE_PROPS", .apply = props_apply};
// DualSense effects are built in. Removed effect preferences are never loaded:
// settings_init visits registered rows only, so stale saved keys are ignored silently.

// ---------------- Diagnostics ----------------
static Setting h_perf = {.id = "diag.h_perf", .category = SET_TESTING, .order = 5, .label = "Performance", .type = SET_HEADING,
    .help = "Show timing while driving or check the last second here."};
static void perf_now(char *buf, int n) {
    float fps, p99, gpu;
    report_live(&fps, &p99, &gpu);
    snprintf(buf, (size_t)n, "%.1f fps   p99 %.2f ms   GPU %.2f ms", fps, p99, gpu);
}
static Setting s_perf = {.id = "diag.perf", .category = SET_TESTING, .order = 10, .label = "Last second", .type = SET_INFO,
    .help = "Frame rate, 99th-percentile frame time and GPU time over the last second (the game is frozen while this menu is open in a race).",
    .value_text = perf_now};
static Setting s_audio_now2 = {.id = "diag.audio", .category = SET_DIAGNOSTICS, .order = 20, .label = "Audio output", .type = SET_INFO, .hidden = 1,
    .help = "The format the game's sound goes out in, and the output device.", .value_text = audio_now};
static Setting h_report = {.id = "diag.h_report", .category = SET_DIAGNOSTICS, .order = 30, .label = "Report a problem", .type = SET_HEADING,
    .help = "Saving stays local. Review the report before sharing it publicly."};
static const char *const kCat[] = {"Audio", "Graphics", "Controls", "Gameplay", "Crash / freeze", "Other"};
static const char *const kCatV[] = {"Audio", "Graphics", "Controls", "Gameplay", "Crash-freeze", "Other"};
static Setting s_cat = {.id = "diag.report_category", .category = SET_DIAGNOSTICS, .order = 40, .label = "What's wrong",
    .help = "Pick the kind of problem; it goes on the report's first lines.", .type = SET_CHOICE, .choices = kCat, .values = kCatV,
    .nchoices = N(kCat), .def = 5, .pref = ""};
static Setting s_note = {.id = "diag.report_note", .category = SET_DIAGNOSTICS, .order = 50, .label = "Note", .type = SET_TEXT,
    .help = "Select to type up to 256 characters. Controller: hold Circle to delete, R3 clears all. Keyboard: Cmd+Backspace clears all."};
static void report_save(int v) {
    (void)v;
    Setting *c = settings_find("diag.report_category");
    report_save_async(c ? kCatV[c->get ? c->get() : c->value] : "Other", settings_text("diag.report_note"));
}
static void report_saved_text(char *buf, int n) {
    const char *p = report_last_path(), *slash = p ? strstr(p, "/reports/") : NULL;
    snprintf(buf, (size_t)n, "%s", slash ? slash + 1 : "");
}
static Setting s_save = {.id = "diag.report_save", .category = SET_DIAGNOSTICS, .order = 60, .label = "Save report", .type = SET_ACTION,
    .help = "Writes a local folder in reports/ with the saved game frame, recent stats/events, log and settings. Review text before sending; screenshot sharing starts Off and requires viewing the saved frame.",
    .apply = report_save, .value_text = report_saved_text};
static void open_reports(int v) {
    (void)v;
    char dir[1100];
    snprintf(dir, sizeof dir, "%s/reports", userdata_dir());
    portmenu_open_folder(dir);
}
static Setting s_open = {.id = "diag.report_open", .category = SET_TESTING, .order = 110, .label = "Show reports in Finder", .type = SET_ACTION,
    .help = "Opens the reports folder.", .apply = open_reports};
static Setting h_log = {.id = "diag.h_log", .category = SET_TESTING, .order = 80, .label = "Logging", .type = SET_HEADING,
    .help = "Deep logs, the logs folder and restarting the game."};
static Setting s_full = {.id = "diag.full_logging", .category = SET_TESTING, .order = 90, .label = "Full diagnostic logging",
    .help = "From the next launch writes every event, frame and stat into logs/<time>/ for a deep session, so turn it off afterwards.",
    .type = SET_TOGGLE, .choices = kOffOnL, .values = kOffOnV, .nchoices = 2, .env = "BOOT_DIAG", .pref = "diag_logging",
    .own_pref = 1, .restart = 1};
static void open_logs(int v) { (void)v; portmenu_open_folder(diag_on && diag_dir ? diag_dir : log_dir()); }
static Setting s_restart = {.id = "diag.restart_game", .category = SET_DISPLAY, .order = 50, .label = "Restart game", .type = SET_ACTION,
    .help = "Saves settings and restarts after a second press within 4 seconds, losing race progress since the last save.", .apply = app_restart_game};
static Setting s_quit = {.id = "diag.quit_game", .category = SET_DISPLAY, .order = 51, .label = "Quit game", .type = SET_ACTION,
    .help = "Saves settings and closes the game after a second press within 4 seconds, losing race progress since the last save.", .apply = app_quit_game};
static Setting s_logs = {.id = "diag.logs_open", .category = SET_TESTING, .order = 100, .label = "Show logs in Finder", .type = SET_ACTION,
    .help = "Opens this run's log folder (the diagnostic folder with full logging).", .apply = open_logs};

// Keep the LAN row outside the language-only extraction used by gamelang_test.py.
static Setting s_lan = {.id = "gameplay.lan", .category = SET_GAMEPLAY, .order = 80, .label = "LAN play (beta)",
    .help = "In development; both Macs must be on the same network. Takes effect after a restart.",
    .type = SET_TOGGLE, .def = 0, .env = "NFS_LAN", .own_pref = 1, .restart = 1};

// ---------------- Gameplay: the game's text language (old public issues #7, #12) ----------------
// speed.exe reads one registry value, Language, and looks it up in its LanguageConversionTable (0x8fb578, FUN_006c5350
// area); the text then comes from LANGUAGES\<NAME>.BIN (LanguageInfoTable 0x8f40f8). Those ten are the only texts this exe
// can load (its table also names Korean, Chinese, Japanese and Thai, but there is no .bin path for them). Speech files are
// not suffixed (SOUND/SPEECH/copspeech.big): speech stays in the language the PC game was installed with.
// The choice: the F10 row when set; else (Auto) the first of the Mac's preferred languages whose .bin is in the player's
// LANGUAGES folder; else English US (today's fixed value) when English.bin is there, else the first pack present. The row
// is listed only when the folder has more than one pack, so an English-only install shows no new row.
// Russian.bin (Russian installs) has no entry in this exe's tables: a registry value of "Russian" matches nothing and the
// exe keeps its English US default (0x8fb574 starts at -1). So it is loaded in English's slot: the registry says
// "English US" and the exe's open of LANGUAGES\ENGLISH.BIN gets Russian.bin (gamelang_path, from boot.c's CreateFileA).
// BEGIN offline gamelang: gamelang_test.py compiles this block in a scratch harness.
typedef struct { const char *reg, *bin, *iso, *label; } GameLang;
static const GameLang kGameLangs[] = {
    {"English US", "English", "en", "English"},
    {"French", "French", "fr", "French (Français)"},
    {"German", "German", "de", "German (Deutsch)"},
    {"Italian", "Italian", "it", "Italian (Italiano)"},
    {"Spanish", "Spanish", "es", "Spanish (Español)"},
    {"Dutch", "Dutch", "nl", "Dutch (Nederlands)"},
    {"Swedish", "Swedish", "sv", "Swedish (Svenska)"},
    {"Danish", "Danish", "da", "Danish (Dansk)"},
    {"Polish", "Polish", "pl", "Polish (Polski)"},
    {"Finnish", "Finnish", "fi", "Finnish (Suomi)"},
    {"Russian", "Russian", "ru", "Russian (Русский)"},
};
#define NGAMELANG (int)(sizeof kGameLangs / sizeof *kGameLangs)
// Packs the exe has no entry for, each with the registry name whose .bin it is opened in place of.
static const struct { const char *reg, *slot; } kGameLangSlots[] = {{"Russian", "English US"}};
static const char *gamelang_slot(int k) {
    for (size_t j = 0; j < sizeof kGameLangSlots / sizeof *kGameLangSlots; ++j)
        if (!strcmp(kGameLangs[k].reg, kGameLangSlots[j].reg)) return kGameLangSlots[j].slot;
    return NULL;
}
static char gamelang_file[NGAMELANG][2400];   // the host path of each pack found by the last scan
// Bit i: LANGUAGES/<bin>.bin (any case, non-empty) is in the game folder.
static unsigned gamelang_packs(const char *dir) {
    unsigned packs = 0;
    DIR *top = dir ? opendir(dir) : NULL;
    struct dirent *e;
    char path[2048] = "";
    while (top && (e = readdir(top))) if (!strcasecmp(e->d_name, "LANGUAGES")) { snprintf(path, sizeof path, "%s/%s", dir, e->d_name); break; }
    if (top) closedir(top);
    DIR *d = path[0] ? opendir(path) : NULL;
    while (d && (e = readdir(d))) {
        size_t n = strlen(e->d_name);
        if (n < 5 || strcasecmp(e->d_name + n - 4, ".bin")) continue;
        for (int i = 0; i < NGAMELANG; ++i) {
            if (strlen(kGameLangs[i].bin) != n - 4 || strncasecmp(e->d_name, kGameLangs[i].bin, n - 4)) continue;
            char f[2400];
            struct stat st;
            snprintf(f, sizeof f, "%s/%s", path, e->d_name);
            if (!stat(f, &st) && S_ISREG(st.st_mode) && st.st_size > 0) { packs |= 1u << i; memcpy(gamelang_file[i], f, sizeof f); }
        }
    }
    if (d) closedir(d);
    return packs;
}
// The language to use: `choice` is a row value ("auto" or a registry name), `mac` the Mac's preferred languages in order
// ("de-DE", "en-US", "zh-Hans"). Returns an index into kGameLangs.
static int gamelang_pick(unsigned packs, const char *const *mac, int nmac, const char *choice) {
    for (int i = 0; choice && strcasecmp(choice, "auto") && i < NGAMELANG; ++i)
        if ((packs >> i & 1) && !strcasecmp(choice, kGameLangs[i].reg)) return i;
    for (int m = 0; m < nmac; ++m) {
        size_t n = mac[m] ? strcspn(mac[m], "-_") : 0;
        for (int i = 0; n && i < NGAMELANG; ++i)
            if ((packs >> i & 1) && strlen(kGameLangs[i].iso) == n && !strncasecmp(mac[m], kGameLangs[i].iso, n)) return i;
    }
    if (packs & 1 || !packs) return 0;          // English US, as before (also when no LANGUAGES folder was found)
    for (int i = 0; i < NGAMELANG; ++i) if (packs >> i & 1) return i;
    return 0;
}
// The registry value for pick k. A slot pack also arms gamelang_path: the slot's LANGUAGES\<NAME>.BIN opens the pack.
static char lang_redirect[2400], lang_redirect_name[64];
static const char *gamelang_apply(int k) {
    lang_redirect[0] = 0;
    const char *slot = gamelang_slot(k);
    for (int i = 0; slot && i < NGAMELANG; ++i)
        if (!strcmp(kGameLangs[i].reg, slot)) {
            snprintf(lang_redirect_name, sizeof lang_redirect_name, "LANGUAGES/%s.BIN", kGameLangs[i].bin);
            memcpy(lang_redirect, gamelang_file[k], sizeof lang_redirect);
            return kGameLangs[i].reg;
        }
    return kGameLangs[k].reg;
}
// boot.c CreateFileA (read-only opens): 1 and `host` set when `guest` is the slot's .bin of the chosen pack.
int gamelang_path(const char *guest, char *host, size_t n) {
    size_t g = guest ? strlen(guest) : 0, s = strlen(lang_redirect_name);
    if (!lang_redirect[0] || g < s || strlen(lang_redirect) >= n) return 0;
    const char *tail = guest + g - s;
    if (tail > guest && tail[-1] != '\\' && tail[-1] != '/' && tail[-1] != ':') return 0;
    char name[64];
    for (size_t i = 0; i <= s; ++i) name[i] = tail[i] == '\\' ? '/' : tail[i];
    if (strcasecmp(name, lang_redirect_name)) return 0;
    snprintf(host, n, "%s", lang_redirect);
    return 1;
}
static unsigned lang_packs;
static const char *lang_choices[NGAMELANG + 1], *lang_values[NGAMELANG + 1];
static Setting s_language = {.id = "gameplay.language", .category = SET_GAMEPLAY, .order = 90, .label = "Language",
    .help = "The game's text and menus, from the language files in your game folder; Auto follows your Mac's language when the game has it, else English. Speech stays as installed.",
    .type = SET_CHOICE, .choices = lang_choices, .values = lang_values, .def = 0, .env = "NFS_LANGUAGE", .pref = "game_language",
    .own_pref = 1, .restart = 1};
// boot.c main, right after settings_init: find the packs and list the row when there is a choice to make.
void settings_language_setup(const char *dir) {
    lang_packs = gamelang_packs(dir);
    int n = 0;
    lang_choices[n] = "Auto"; lang_values[n++] = "auto";
    for (int i = 0; i < NGAMELANG; ++i) if (lang_packs >> i & 1) { lang_choices[n] = kGameLangs[i].label; lang_values[n++] = kGameLangs[i].reg; }
    s_language.nchoices = n;
    if (n > 2) settings_add(&s_language);       // more than one pack
}
// END offline gamelang
// boot.c reg_load: the registry's Language value for this run (registry names: "English US", "German", ...).
const char *settings_game_language(void) {
    Setting *s = settings_find("gameplay.language");
    const char *choice = s && s->boot_value > 0 && s->boot_value < s->nchoices ? lang_values[s->boot_value] : "auto";
    const char *mac[8];
    char buf[8][32];
    int nmac = 0;
    CFArrayRef prefs = CFLocaleCopyPreferredLanguages();
    for (CFIndex i = 0; prefs && i < CFArrayGetCount(prefs) && nmac < 8; ++i) {
        CFStringRef str = CFArrayGetValueAtIndex(prefs, i);
        if (str && CFStringGetCString(str, buf[nmac], sizeof buf[nmac], kCFStringEncodingUTF8)) { mac[nmac] = buf[nmac]; ++nmac; }
    }
    if (prefs) CFRelease(prefs);
    int k = gamelang_pick(lang_packs, mac, nmac, choice);
    const char *reg = gamelang_apply(k);
    fprintf(stderr, "boot: language %s%s%s (%s; Mac %s; packs %#x)\n", kGameLangs[k].reg, reg != kGameLangs[k].reg ? " as " : "",
            reg != kGameLangs[k].reg ? reg : "", strcmp(choice, "auto") ? "F10 choice" : "Auto", nmac ? mac[0] : "?", lang_packs);
    return reg;
}

__attribute__((constructor)) static void settings_port_register(void) {
    if (!rt_osgate_default()) {   // the same rule rt_shadow.m and rt_sun.m read when the switch is unset
        static char lamp_help[256], sun_help[256];
        static const char older[] = " Off by default on macOS 15 and older, where it can crash the graphics driver.";
        snprintf(lamp_help, sizeof lamp_help, "%s%s", s_rt_shadows.help, older);
        snprintf(sun_help, sizeof sun_help, "%s%s", s_rt_sun.help, older);
        s_rt_shadows.def = 0; s_rt_shadows.help = lamp_help;
        s_rt_sun.def = 0; s_rt_sun.help = sun_help;
    }
#if defined(NFS_PUBLIC) && NFS_PUBLIC
    settings_add(&s_later_cars);
    settings_add(&s_imported_car_status);
#endif
#if !defined(NFS_PUBLIC) || !NFS_PUBLIC
    register_private_car_settings();
#endif
    {   // mark the X360's mirror brightness (default.xex, X360E_MIRROR_WORLD) among the 10 % steps
        static char x360_label[24];
        int k = (int)lroundf(X360E_MIRROR_WORLD * 10.0f) - 5;
        if (X360_ENGINE_CONSTS && k >= 0 && k < 16) {
            snprintf(x360_label, sizeof x360_label, "%s (X360)", kMirrorExposure[k]);
            kMirrorExposure[k] = x360_label;
        }
    }
    register_gfx_rows();
    REG(h_picture); REG(h_night); REG(h_wet); REG(h_driving); REG(h_replay);
    REG(s_look); REG(h_out); REG(h_x360snd); REG(h_pad); REG(h_rumble); REG(h_steer); REG(h_wl); REG(h_wsurf); REG(h_wdet); REG(h_career); REG(h_cheats);
    REG(s_window); REG(s_fullscreen); REG(s_notch); REG(s_overlay); REG(s_clip_resolution); REG(s_cliprec); REG(s_clips_open); REG(s_lan);
    REG(s_stream_heading); REG(s_stream_key); REG(s_stream_forget); REG(s_stream_go); REG(s_stream_stop); REG(s_stream_status);
    REG(s_replay_arm); REG(s_replay_save); REG(s_replay_key_enabled); REG(s_replay_key); REG(s_replay_pad);
    REG(s_hdr); REG(s_hdr_status); REG(s_framelimit);
    REG(s_vrr);
    REG(s_postfx); REG(s_speedblur); REG(s_glow); REG(s_bloomsurf); REG(s_high); REG(s_band); REG(s_tone); REG(s_paint); REG(s_glass); REG(s_traffic); REG(s_headlamp); REG(s_real_materials); REG(s_carnm); REG(s_flake); REG(s_grass); REG(s_trees); REG(s_water); REG(s_bglass); REG(s_aux); REG(s_particles); REG(s_tyre_spray); REG(s_worldlight); REG(s_refl); REG(s_ripples); REG(s_rain_cover); REG(s_roadfilm); REG(s_parallax); REG(s_drops); REG(s_mirror); REG(s_mirrorsize); REG(s_mirrordetail); REG(s_mirrorview); REG(s_mirrorfog); REG(s_mirrormsaa); REG(s_detail); REG(s_stream); REG(s_hdtex); REG(s_uitex); REG(s_fit);
    REG(s_look_data); REG(s_look_contact); REG(s_look_smoke); REG(s_look_fog); REG(s_look_mirror_art);
#if !defined(NFS_PUBLIC) || !NFS_PUBLIC
    REG(s_look_reflections); REG(s_look_later_textures); REG(s_addcar_weight);
#endif
    REG(s_audio); REG(s_limiter); REG(s_speaker_layout); REG(s_engine_sound); REG(s_audio_now);
    REG(s_menubtn); REG(s_layout); REG(s_prompts); REG(s_pads); REG(s_rumble); REG(s_rumble_surfaces); REG(s_rumble_props);
    REG(h_perf); REG(s_perf); REG(s_audio_now2);
    REG(h_report); REG(s_cat); REG(s_note); REG(s_save); REG(s_open);
    REG(h_log); REG(s_full); REG(s_logs); REG(s_quit); REG(s_restart);
    REG(h_cash); REG(s_cash20); REG(s_cash50); REG(s_cash100); REG(s_cash_amount);
}
#else
#include "game_settings.h"
#endif
