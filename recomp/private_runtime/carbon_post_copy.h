// The three native scene snapshots are plain point copies of the whole scene.
// Motion blur and post dispatch share AB0678/AB067C as their two texture levels.
int render_carbon_post_copy(uint32_t caller, uint32_t source, uint32_t destination) {
    const int motion_blur = caller == 0x0072E74Eu;
    const int post_input = caller == 0x00729827u;
    const int rain_target = caller == 0x00729852u;
    if ((!motion_blur && !post_input && !rain_target) || !mtl || float_scene_on || hdrclip_on)
        return 0;
    static int enabled = -1;
    if (enabled < 0) {
        const char *setting = getenv("NFS_POST_CUTS");
        enabled = !setting || strcmp(setting, "0");
    }
    if (!enabled || (diag_on && postfx_look_variant("postcopyold"))) return 0;
    if (source != M32(0x00AB04F4u)) return 0;

    Obj *surface = obj(source), *level = obj(destination);
    if (!surface || surface->kind != K_SURFACE || surface->parent || surface->fmt != 21 ||
        !level || level->kind != K_SURFACE || !level->parent || level->level || level->face)
        return 0;
    Obj *texture = obj(level->parent);
    if (!texture || texture->kind != K_TEXTURE || texture->levels != 1 || texture->fmt != surface->fmt)
        return 0;

    RenderTex *scene = surface_rt(source), *target = gpu_tex(texture);
    if (!scene || !scene->rt || !target || !target->rt || target->ms) return 0;
    id<MTLTexture> src = scene->tex, dst = target->tex;
    if (!src || !dst || src == dst || src.parentTexture || dst.parentTexture ||
        src.pixelFormat != MTLPixelFormatBGRA8Unorm || dst.pixelFormat != src.pixelFormat ||
        src.width != dst.width || src.height != dst.height) return 0;

    msaa_resolve(scene);
    end_pass();
    if (scene->ms && !post_input && src.usage == dst.usage && src.storageMode == dst.storageMode &&
        scene->bytes == target->bytes) {
        // The snapshot owns the resolved texture. The world keeps its original
        // samples and resolves into the recycled texture on its next read.
        // Keep the first post copy independent for the rain pass, which
        // samples it while drawing into the second snapshot.
        scene->tex = dst;
        target->tex = src;
        scene->stale = 1;
        if (diag_on && gpt_on) {
            static unsigned logged;
            const unsigned bit = motion_blur ? 1 : 2;
            if (!(logged & bit)) {
                logged |= bit;
                diag_event("carbon post copy: handed off resolve at %08x", caller);
            }
        }
    } else {
        ensure_cmd();
        blackbox_render_host(frame_serial, BB_HOST_QUAD);
        id<MTLBlitCommandEncoder> blit = gpt_blit(cmd, "carbon post copy %08x", caller);
        [blit copyFromTexture:src toTexture:dst];
        [blit endEncoding];
    }
    return 1;
}
