/* Native treatment owns the grade. Route its final backbuffer write through
 * the shared floating target when the native world has a separate surface. */
static void carbon_hdr_composition_begin(void) {
    float headroom = render_hdr_headroom();
    if (headroom <= 1 || fs_active || fs_composing || fs_serial == frame_serial ||
        M32(0x00A99BBCu) != 6 || M32(0x00AB04D8u) != dev.backbuffer) return;
    uint32_t world = M32(0x00AB04F4u);
    if (!world || world == dev.backbuffer) return;
    render_float_backbuffer_begin(headroom);
}

void render_carbon_hdr_hud(uint32_t caller) {
    // The first SetRenderTarget of the native HUD/FE pass at 00730CB0.
    if (fs_active && caller == 0x00730CDEu)
        render_float_scene_final(1);
}
