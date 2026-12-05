// The native Video widget owns layout, focus, mouse hit testing and deletion.
#include "host.h"
#include "lighting_mode.h"

static uint32_t screen, vtable, text;
static int accepted;

DaynightClock *daynight_lighting_clock(void);
uint32_t daynight_lighting_world(void);
void daynight_lighting_sample(uint32_t world, float phase);

static uint32_t menu_call(Cpu *c, uint32_t fn, uint32_t self, int argc, const uint32_t *args) {
    Cpu guest = *c;
    guest.ecx = self;
    return call_guest(&guest, fn, argc, args);
}

static void menu_string(Cpu *c, uint32_t object, const char *value) {
    if (!object) return;
    if (!text) text = galloc(64);
    snprintf((char *)G + text, 64, "%s", value);
    M32(object + 0x1C) |= 2u; // FEString uses explicit text.
    menu_call(c, 0x0050D880u, object, 1, &text);
}

static int menu_draw(Cpu *c) {
    const char *title = lighting_mode_needs_restart() ? "Lighting (restart to apply)" : "Lighting";
    menu_string(c, M32(c->ecx + 0x2C), title);
    menu_string(c, M32(c->ecx + 0x30), lighting_mode_label(lighting_mode_choice()));
    RET(0, 0);
}

static void menu_edit(int direction, int accept) {
    uint32_t world = daynight_lighting_world();
    DaynightClock *clock = daynight_lighting_clock();
    float phase = world ? MF32(world + 8) : 0;
    if (direction) lighting_mode_preview(lighting_mode_next(direction), clock, world, &phase);
    else if (accept) lighting_mode_accept(clock, world, &phase);
    else lighting_mode_cancel(clock, world, &phase);
    daynight_lighting_sample(world, phase);
}

static int menu_act(Cpu *c) {
    uint32_t message = arg(c, 1);
    int direction = message == 0x9120409Eu ? -1 : message == 0xB5971BF1u ? 1 : 0;
    if (direction) {
        accepted = 0;
        menu_edit(direction, 0);
        M8(c->ecx + 0x2A) = 1;
        menu_call(c, M32(vtable + 0x38), c->ecx, 1, &message);
        menu_call(c, M32(vtable + 0x0C), c->ecx, 0, NULL);
        if (diag_on) diag_event("mw lighting: preview %s", lighting_mode_label(lighting_mode_choice()));
    }
    RET(0, 2);
}

void mw_lighting_setup(Cpu *c, uint32_t video) {
    if (screen != video) {
        screen = video;
        accepted = 0;
        lighting_mode_begin();
    }
    if (M8(video + 0x154)) return;

    // AddToggleOption binds both strings by slot and handles shared arrows.
    uint32_t label = M32(video + 0xB0), value = M32(video + 0xB4);
    if (!menu_call(c, 0x00573CC0u, video, 1, &label) ||
        !menu_call(c, 0x00573CC0u, video, 1, &value)) return;

    uint32_t widget = menu_call(c, 0x00652AD0u, 0, 1, (uint32_t[]){0x5C});
    if (!widget) return;
    menu_call(c, 0x00589300u, widget, 1, (uint32_t[]){1});
    if (!vtable) {
        vtable = galloc(0x40); // AddToggleOption's existing row filter reads 16 entries.
        memcpy(G + vtable, G + M32(widget), 0x3C);
        M32(vtable + 4) = host_fn(menu_act, "MW Lighting input");
        M32(vtable + 0x0C) = host_fn(menu_draw, "MW Lighting draw");
    }
    M32(widget) = vtable;
    uint32_t slot = menu_call(c, 0x00588570u, video, 2, (uint32_t[]){widget, 1});
    if (diag_on) diag_event("mw lighting: Basic slot %u selected %s", slot,
                            lighting_mode_label(lighting_mode_choice()));
}

void mw_lighting_options(Cpu *c, int event) {
    if (!screen || screen != c->ecx) return;
    uint32_t message = event == 1 ? arg(c, 0) : 0;
    if (event == 0 || message == 0x911AB364u) {
        if (lighting_mode_dirty()) menu_edit(0, 0);
        accepted = 0;
    }
    if (event == 1 && lighting_mode_dirty() && (message == 0x4D0D83B9u ||
        (message == 0x406415E3u && (menu_call(c, 0x00510360u, screen, 0, NULL) & 0xFF)))) {
        accepted = 1;
    }
    if (event == 2) {
        if (lighting_mode_dirty()) menu_edit(0, accepted);
        screen = 0;
        accepted = 0;
    }
}
