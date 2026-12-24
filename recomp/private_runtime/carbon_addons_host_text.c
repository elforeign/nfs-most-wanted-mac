/* Native text-field adapter. Only the guest thread reads fields or invokes methods. */
#include "host.h"
#include "onscreen_keyboard.h"
#include "carbon_pad_layout.h"
#include <pwd.h>
#include <string.h>
#include <unistd.h>

enum { TEXT_HOST = 0x00A604B8u };
enum { TEXT_ALIAS = 5 };   /* 005CD23C opens the alias dialog with type 5. */
enum { ALIAS_FLOW = 0x00A97BD8u, CREATE_ALIAS = 0x1b };
static uint64_t text_epoch;
static uint64_t allowed_epoch = UINT64_MAX;
static uint32_t allowed_field, allowed_type;
static uint8_t allowed_characters[256];
/* Closing the pad on the alias dialog only hides it: the native field and its
 * draft stay, so Back, Enter and clicks keep their native meaning. */
static uint32_t hidden_field;
static uint64_t hidden_epoch;
void carbon_addons_host_text_restart(void);
uint32_t call_guest(Cpu *, uint32_t, int, const uint32_t *);

static uint32_t text_call(Cpu *c, uint32_t function, uint32_t self, unsigned n, const uint32_t *args) {
    Cpu copy = *c;
    copy.ecx = self;
    return call_guest(&copy, function, (int)n, args);
}

static void seed_alias(Cpu *c) {
    /* 005CD120 state 1B opens the new-alias draft. State 1D commits the
     * accepted text to the profile. Only the edit buffer is written here. */
    uint32_t flow = M32(ALIAS_FLOW);
    if (!flow || M32(flow + 4) != CREATE_ALIAS) return;
    uint32_t field = M32(TEXT_HOST + 0x27C);
    if (!field || M32(field + 4) != TEXT_ALIAS) return;
    uint32_t wide = M32(field + 8);
    unsigned capacity = M32(field + 0x0C), limit = M32(field + 0x10);
    if (!wide || M16(wide) || capacity < 2 || !limit) return;
    if (limit >= capacity) limit = capacity - 1;
    if (limit > 155) limit = 155;

    struct passwd account, *result = NULL;
    char storage[4096];
    const char *name = "PLAYER";
    if (!getpwuid_r(getuid(), &account, storage, sizeof storage, &result) &&
        result && result->pw_name)
        name = result->pw_name;
    unsigned length = 0;
    for (; *name && length < limit; ++name) {
        uint32_t ch = (unsigned char)*name;
        if (ch >= 'a' && ch <= 'z') ch -= 'a' - 'A';
        if (ch >= 32 && (text_call(c, 0x00570340u, field, 1, &ch) & 0xFF))
            M16(wide + 2 * length++) = (uint16_t)ch;
    }
    if (!length) {
        for (const char *fallback = "PLAYER"; *fallback && length < limit; ++fallback)
            M16(wide + 2 * length++) = (unsigned char)*fallback;
    }
    M16(wide + 2 * length) = 0;
    M32(field + 0x1C) = length;
    /* Native initial text is replaced by the first edit. Keep that flag. */
    text_call(c, 0x005AFF30u, field, 0, NULL);
}

/* 005C51B0 creates the edit field at +27C. Its paired native accept/cancel
 * methods clear it after publishing their normal frontend notifications. */
void carbon_addons_host_text_begin(Cpu *c, void (*original)(Cpu *)) {
    int text_host = c->ecx == TEXT_HOST;
    if (text_host) {
        ++text_epoch;
        carbon_addons_host_text_restart();
    }
    original(c);
    if (text_host) seed_alias(c);
}

static void accept_alias(Cpu *c) {
    unsigned owner = (unsigned)osk_capture()->owner;
    uint32_t dialog = M32(0x00A97B14u);
    uint32_t manager = M32(0x00A97A78u);
    if (owner >= 2 || !dialog || !manager) return;
    uint32_t engine = M32(manager);
    if (!engine || engine == 0xFFFFFF28u) return;
    uint32_t name = M32(dialog + 0x0C);
    uint32_t package = text_call(c, 0x005983F0u, manager, 1, &name);
    uint32_t controller = 1u << owner;
    if (!package || !(M32(package + 0x20) & controller)) return;
    uint32_t focus = M32(package + 0x8C);
    if (!focus) return;
    /* FE Accept at 005FDB04/005FDCC5 sends the focused-button event and
     * its package notification. The alias dialog consumes both through
     * its normal FE commands, including text acceptance and the next prompt. */
    uint32_t button[] = {0x0C407210u, 0, package, focus, controller};
    uint32_t notify[] = {0x0C407210u, focus, package, 0xFFFFFFFBu, controller};
    text_call(c, 0x005F2960u, engine, 5, button);
    text_call(c, 0x005F2960u, engine, 5, notify);
}

int carbon_addons_host_text_hidden(void) {
    uint32_t field = M32(TEXT_HOST + 0x27C);
    return field && field == hidden_field && hidden_epoch == text_epoch;
}
void carbon_addons_host_text_show(void) { hidden_field = 0; }

int carbon_addons_host_text_snapshot(Cpu *c, OskCapture *out) {
    uint32_t field = M32(TEXT_HOST + 0x27C);
    if (!field || carbon_addons_host_text_hidden()) return 0;
    memset(out, 0, sizeof *out);
    out->active = 1; out->target = field; out->generation = text_epoch;
    out->owner = osk_last_pad(); out->player = 0;
    out->type = M32(field + 4);
    out->primary_accept = out->type == TEXT_ALIAS && carbon_pad_layout_get() != CARBON_LAYOUT_PC;
    unsigned limit = M32(field + 0x10);
    out->limit = limit < 155 ? limit : 155;
    if (allowed_field != field || allowed_epoch != text_epoch || allowed_type != out->type) {
        memset(allowed_characters, 0, sizeof allowed_characters);
        for (unsigned ch = 32; ch < 256; ++ch)
            allowed_characters[ch] = text_call(c, 0x00570340u, field, 1, &ch) & 0xFF;
        allowed_field = field; allowed_epoch = text_epoch; allowed_type = out->type;
    }
    memcpy(out->allowed, allowed_characters, sizeof out->allowed);
    uint32_t wide = M32(field + 8);
    if (!wide) return 0;
    size_t bytes = 0;
    /* +1C is the cursor, not the length. The native buffer has 156 UTF-16 units. */
    for (unsigned i = 0; i < 155 && M16(wide + 2*i); ++i) {
        unsigned ch = out->type == 2 ? '*' : M16(wide + 2*i);
        if (ch < 128) out->text[bytes++] = (char)ch;
        else if (ch < 2048) { out->text[bytes++] = (char)(0xC0 | ch >> 6); out->text[bytes++] = (char)(0x80 | (ch & 63)); }
        else { out->text[bytes++] = (char)(0xE0 | ch >> 12); out->text[bytes++] = (char)(0x80 | ((ch >> 6) & 63)); out->text[bytes++] = (char)(0x80 | (ch & 63)); }
        ++out->length;
    }
    out->text[bytes] = 0;
    return 1;
}
void carbon_addons_host_text_event(Cpu *c, uint32_t target, int action, unsigned ch) {
    if (!target || M32(TEXT_HOST + 0x27C) != target) return;
    if (action == OSK_ACCEPT && M32(target + 4) == TEXT_ALIAS) {
        accept_alias(c);
        return;
    }
    if (action == OSK_CANCEL && M32(target + 4) == TEXT_ALIAS) {
        hidden_field = target;
        hidden_epoch = text_epoch;
        return;
    }
    if (action == OSK_ACCEPT || action == OSK_CANCEL) {
        text_call(c, action == OSK_ACCEPT ? 0x005A00B0u : 0x005A0030u, TEXT_HOST, 0, NULL);
        return;
    }
    if (action == OSK_CLEAR) {
        /* Native End moves to the end before native Backspace removes the text. */
        text_call(c, 0x005BAD00u, TEXT_HOST, 0, NULL);
        ch = 8;
        for (unsigned i = 0; i < 155 && M32(TEXT_HOST + 0x27C) == target && M32(target + 0x1C); ++i) {
            unsigned before = M32(target + 0x1C);
            text_call(c, 0x005C5260u, TEXT_HOST, 1, &ch);
            if (M32(TEXT_HOST + 0x27C) != target || M32(target + 0x1C) >= before) break;
        }
    } else if (action == OSK_TYPE || action == OSK_DELETE) {
        if (action == OSK_DELETE) ch = 8;
        text_call(c, 0x005C5260u, TEXT_HOST, 1, &ch);
    }
}
