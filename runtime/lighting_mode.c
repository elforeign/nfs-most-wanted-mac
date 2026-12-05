#include "lighting_mode.h"
#include "game_select.h"
#include "settings.h"
#include <stdlib.h>
#include <string.h>
#include <strings.h>

typedef enum { PROFILE_LEGACY, PROFILE_MW, PROFILE_D65, PROFILE_CARBON } Profile;

static const char *const labels[] = {
    "Current settings", "Retail MW / Day", "Retail MW / Night", "Retail MW / Cycle",
    "Neutral D65 / Day", "Neutral D65 / Night", "Neutral D65 / Cycle",
#if NFS_GAME == NFS_GAME_PRIVATE
    "Retail Carbon (clock off)",
#endif
};
static const char *const values[] = {
    "current", "mw-day", "mw-night", "mw-cycle", "d65-day", "d65-night", "d65-cycle",
#if NFS_GAME == NFS_GAME_PRIVATE
    "carbon",
#endif
};
static Setting lighting = {
    .id = "graphics.lighting_mode", .category = SET_GAMEPLAY, .label = "Lighting",
    .type = SET_CHOICE, .choices = labels, .values = values, .hidden = 1,
    .nchoices = sizeof values / sizeof *values,
};

static Profile active_profile;
static unsigned launch_overrides;
static int active_clock;
static struct {
    int initial, choice, preview;
    uint32_t world;
    float phase;
    DaynightClock clock;
} edit;

static int setting_is(const char *key, const char *value) {
    const char *text = getenv(key);
    return text && !strcasecmp(text, value);
}

static Profile profile(int choice) {
    if (choice == LIGHTING_CARBON) return PROFILE_CARBON;
    if (choice >= LIGHTING_D65_DAY) return PROFILE_D65;
    return choice >= LIGHTING_MW_DAY ? PROFILE_MW : PROFILE_LEGACY;
}

static void choice_clock(int choice, DaynightMode *mode, double *hour) {
    int time = (choice - LIGHTING_MW_DAY) % 3;
    *mode = time == 2 ? DAYNIGHT_CYCLE : DAYNIGHT_FIXED;
    *hour = time == 1 ? 0 : 12;
}

static void export_clock(int choice) {
    DaynightMode mode;
    double hour;
    choice_clock(choice, &mode, &hour);
    setenv("NFS_DAYNIGHT_MODE", mode == DAYNIGHT_CYCLE ? "cycle" : "fixed", 1);
    setenv("NFS_DAYNIGHT_HOUR", hour ? "12" : "0", 1);
}

void lighting_mode_register(void) {
    launch_overrides = !!getenv("NFS_WORLD_LIGHTING") | (!!getenv("NFS_DAYNIGHT") << 1) |
        (!!getenv("NFS_DAYNIGHT_MODE") << 2) | (!!getenv("NFS_DAYNIGHT_HOUR") << 3);
    settings_add(&lighting);
}

void lighting_mode_load(void) {
#if NFS_GAME == NFS_GAME_MW
    void daynight_lighting_clock_setup(void (*policy)(DaynightMode *, double *));
    daynight_lighting_clock_setup(lighting_mode_clock);
#endif
    if (lighting.value && !launch_overrides) {
        Profile saved = profile(lighting.value);
        setenv("NFS_WORLD_LIGHTING", saved == PROFILE_D65 ? "neutral-d65" : "original", 1);
        if (saved == PROFILE_CARBON) setenv("NFS_DAYNIGHT", "off", 1);
        else {
            // As with the launch switches, an explicit clock profile enables the port clock.
            unsetenv("NFS_DAYNIGHT");
            export_clock(lighting.value);
        }
#if NFS_GAME == NFS_GAME_MW
        void daynight_configure(void), daynight_sky_configure(void);
        daynight_configure();
        daynight_sky_configure();
#endif
    }
    active_clock = setting_is("NFS_WORLD_LIGHTING", "neutral-d65") ||
        (!setting_is("NFS_DAYNIGHT", "off") && !setting_is("NFS_DAYNIGHT", "0"));
    active_profile = setting_is("NFS_WORLD_LIGHTING", "neutral-d65") ? PROFILE_D65 :
        (setting_is("NFS_WORLD_LIGHTING", "original") || setting_is("NFS_WORLD_LIGHTING", "pc") ||
         setting_is("NFS_WORLD_LIGHTING", "0")) ? PROFILE_MW : PROFILE_LEGACY;
#if NFS_GAME == NFS_GAME_PRIVATE
    if (!active_clock) active_profile = PROFILE_CARBON;
#endif
}

static int current_choice(void) {
    if (active_profile == PROFILE_CARBON) return LIGHTING_CARBON;
    if (!active_clock || (active_profile != PROFILE_MW && active_profile != PROFILE_D65))
        return LIGHTING_CURRENT;
    int first = active_profile == PROFILE_MW ? LIGHTING_MW_DAY : LIGHTING_D65_DAY;
    if (setting_is("NFS_DAYNIGHT_MODE", "cycle")) return first + 2;
    if (setting_is("NFS_DAYNIGHT_MODE", "fixed")) {
        const char *text = getenv("NFS_DAYNIGHT_HOUR");
        if (!text || !*text) return first;
        char *end;
        double hour = strtod(text, &end);
        if (end != text && !*end) {
            if (hour == 12) return first;
            if (hour == 0 || hour == 24) return first + 1;
        }
    }
    return LIGHTING_CURRENT;
}

void lighting_mode_begin(void) {
    memset(&edit, 0, sizeof edit);
    edit.initial = edit.choice = lighting.value && !launch_overrides ? lighting.value : current_choice();
}

int lighting_mode_choice(void) { return edit.choice; }
int lighting_mode_dirty(void) { return edit.choice != edit.initial; }
int lighting_mode_needs_restart(void) {
    return edit.choice && (profile(edit.choice) != active_profile ||
        (!active_clock && edit.choice != LIGHTING_CARBON));
}

int lighting_mode_next(int direction) {
    int first = edit.initial == LIGHTING_CURRENT ? LIGHTING_CURRENT : LIGHTING_MW_DAY;
    if (!edit.choice) return direction > 0 ? LIGHTING_MW_DAY : lighting.nchoices - 1;
    int choice = edit.choice + direction;
    if (choice < first) return lighting.nchoices - 1;
    return choice >= lighting.nchoices ? first : choice;
}

const char *lighting_mode_label(int choice) { return labels[choice]; }

void lighting_mode_clock(DaynightMode *mode, double *hour) {
    if (edit.preview) choice_clock(edit.choice, mode, hour);
}

static void restore_preview(DaynightClock *clock, uint32_t world, float *phase) {
    if (world && world == edit.world) {
        *clock = edit.clock;
        *phase = edit.phase;
    }
    edit.world = 0;
    edit.preview = 0;
    edit.choice = edit.initial;
}

void lighting_mode_preview(int choice, DaynightClock *clock, uint32_t world, float *phase) {
    if (choice < 0 || choice >= lighting.nchoices || choice == edit.choice) return;
    if (!active_clock || choice == edit.initial || choice == LIGHTING_CURRENT || choice == LIGHTING_CARBON) {
        restore_preview(clock, world, phase);
        edit.choice = choice;
        return;
    }
    if (!edit.world && world) {
        edit.world = world;
        edit.clock = *clock;
        edit.phase = *phase;
    }
    edit.choice = choice;
    edit.preview = 1;
}

void lighting_mode_cancel(DaynightClock *clock, uint32_t world, float *phase) {
    restore_preview(clock, world, phase);
}

void lighting_mode_accept(DaynightClock *clock, uint32_t world, float *phase) {
    if (!lighting_mode_dirty() || edit.choice == LIGHTING_CURRENT) return;
    settings_set(&lighting, edit.choice);
    if (!lighting_mode_needs_restart() && !launch_overrides && edit.choice != LIGHTING_CARBON) {
        export_clock(edit.choice);
        edit.world = 0;
        edit.preview = 0;
    } else {
        lighting_mode_cancel(clock, world, phase);
    }
    edit.initial = edit.choice = lighting.value;
}
