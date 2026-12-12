/* Basic Video uses the same FNG option groups as Advanced. The fourth group
 * can bind a native toggle without adding a Carbon graphics option ID. */
#include "host.h"
#include "lighting_mode.h"

static uint32_t lighting_screen_vtable, lighting_toggle_vtable;
static uint32_t lighting_text;
static const uint32_t VIDEO_SCREEN = 0x00A97BA8u;
static const uint32_t LEAVE = 0x911AB364u, CONFIRM = 0x406415E3u, CLICK = 0x0C407210u;

DaynightClock *carbon_lighting_clock_state(uint32_t *world);
void carbon_lighting_clock_sample(uint32_t world, float phase);

static uint32_t lighting_call(Cpu *c, uint32_t fn, uint32_t self, int argc, const uint32_t *args) {
    Cpu guest = *c;
    guest.ecx = self;
    return call_guest(&guest, fn, argc, args);
}

static void lighting_string(Cpu *c, uint32_t object, const char *text) {
    if (!object) return;
    if (!lighting_text) lighting_text = galloc(64 * sizeof(uint16_t));
    uint16_t *wide = (uint16_t *)(G + lighting_text);
    size_t n = strlen(text);
    if (n > 63) n = 63;
    for (size_t i = 0; i < n; ++i) wide[i] = (unsigned char)text[i];
    wide[n] = 0;
    lighting_call(c, 0x00583B10u, 0, 2, (uint32_t[]){object, lighting_text});
}

static int lighting_draw(Cpu *c) {
    const char *title = lighting_mode_dirty() ? "Lighting (Accept to save)" : "Lighting";
    char value[64];
    snprintf(value, sizeof value, "%s%s", lighting_mode_label(lighting_mode_choice()),
             lighting_mode_needs_restart() ? " *" : "");
    if (lighting_mode_needs_restart() && !lighting_mode_dirty()) title = "Lighting (restart to apply)";
    lighting_string(c, M32(c->ecx + 0x18), title);
    lighting_string(c, M32(c->ecx + 0x1C), value);
    c->esp += 4;
    return 1;
}

static void lighting_edit(int direction, int accept) {
    uint32_t world;
    DaynightClock *clock = carbon_lighting_clock_state(&world);
    float phase = world ? MF32(world + 8) : 0;
    if (direction) lighting_mode_preview(lighting_mode_next(direction), clock, world, &phase);
    else if (accept) lighting_mode_accept(clock, world, &phase);
    else lighting_mode_cancel(clock, world, &phase);
    carbon_lighting_clock_sample(world, phase);
}

static int lighting_act(Cpu *c) {
    uint32_t message = M32(c->esp + 8);
    int direction = message == 0x9120409Eu ? -1 : message == 0xB5971BF1u ? 1 : 0;
    if (direction) {
        lighting_edit(direction, 0);
        if (diag_on) diag_event("carbon lighting: preview %s", lighting_mode_label(lighting_mode_choice()));
        lighting_call(c, M32(lighting_toggle_vtable + 4), c->ecx, 0, NULL);
    }
    c->esp += 12;
    return 1;
}

static uint32_t lighting_focus(uint32_t screen) {
    uint32_t item = M32(screen + 0x34);
    if (!item || M32(item + 0x3C) != 3) return 0;
    uint32_t toggle = M32(item + 0x48);
    return toggle && M32(toggle) == lighting_toggle_vtable ? toggle : 0;
}

static int lighting_notify(Cpu *c) {
    uint32_t message = M32(c->esp + 4), screen = c->ecx;
    if (message == LEAVE && lighting_mode_dirty()) lighting_edit(0, 0);
    if ((message == CONFIRM || message == CLICK) && !M8(screen + 0x151) &&
        lighting_mode_dirty()) {
        uint32_t toggle = lighting_focus(screen);
        uint32_t item = M32(screen + 0x34);
        if (toggle && (message == CONFIRM || M32(c->esp + 8) == M32(item + 0x10))) {
            lighting_edit(0, 1);
            lighting_call(c, M32(lighting_toggle_vtable + 4), toggle, 0, NULL);
            c->esp += 20;
            return 1;
        }
    }
    dispatch(c, 0x005CA050u);
    return 1;
}

static int lighting_destroy(Cpu *c) {
    if (lighting_mode_dirty()) lighting_edit(0, 0);
    dispatch(c, 0x005C8840u);
    return 1;
}

static void lighting_add_row(Cpu *c, uint32_t screen) {
    uint32_t slot = lighting_call(c, 0x005711C0u, 0, 2, (uint32_t[]){0x009D54E8u, 4});
    uint32_t toggle = lighting_call(c, 0x006A1560u, 0, 1, (uint32_t[]){0x8C});
    if (!toggle) return;
    // Use the native detail toggle constructor for its layout and arrows.
    Cpu guest = *c;
    guest.esp -= 4;
    uint32_t label = guest.esp;
    M32(label) = 0x984ADDC5u;
    lighting_call(&guest, 0x0058C0E0u, toggle, 7,
                  (uint32_t[]){label, 0x13CB, 0x70DFDA39u, 0, 0, 0, 0});
    M8(toggle + 0x64) = 1;
    M32(toggle) = lighting_toggle_vtable;
    if (!lighting_call(c, 0x005BCA70u, screen, 2, (uint32_t[]){slot, toggle})) return;
    M32(screen + 0x164) = 4;
    if (diag_on) diag_event("carbon lighting: Basic slot 4 selected %s", lighting_mode_label(lighting_mode_choice()));
}

static int lighting_finish_layout(Cpu *c) {
    uint32_t screen = c->ecx;
    // Basic contributes three native rows. The finalizer adds the trailing
    // spacer, which must follow the last row for native focus and input.
    if (M32(screen + 0x164) == 3) lighting_add_row(c, screen);
    dispatch(c, 0x005C5EF0u);
    return 1;
}

static void lighting_vtables(void) {
    if (lighting_screen_vtable) return;
    lighting_screen_vtable = galloc(0x24);
    memcpy(G + lighting_screen_vtable, G + 0x009D5490u, 0x24);
    M32(lighting_screen_vtable) = host_fn(lighting_destroy, "Carbon Lighting screen teardown");
    M32(lighting_screen_vtable + 4) = host_fn(lighting_notify, "Carbon Lighting screen notification");
    M32(lighting_screen_vtable + 0x1C) = host_fn(lighting_finish_layout, "Carbon Lighting screen layout");

    lighting_toggle_vtable = galloc(0x50);
    memcpy(G + lighting_toggle_vtable, G + 0x009D1C60u, 0x50);
    uint32_t draw = host_fn(lighting_draw, "Carbon Lighting draw");
    M32(lighting_toggle_vtable + 4) = draw;
    M32(lighting_toggle_vtable + 0x10) = host_fn(lighting_act, "Carbon Lighting input");
    M32(lighting_toggle_vtable + 0x20) = draw;
    M32(lighting_toggle_vtable + 0x40) = draw;
}

void carbon_lighting_menu(Cpu *c, void (*original)(Cpu *)) {
    uint32_t screen = M32(VIDEO_SCREEN);
    if (screen && M32(screen) == 0x009D5490u) {
        lighting_vtables();
        lighting_mode_begin();
        M32(screen) = lighting_screen_vtable;
    }
    original(c);
}
