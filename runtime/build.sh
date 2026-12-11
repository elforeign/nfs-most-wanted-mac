#!/bin/sh
# Links the boot runtime against the recompiled game (run port/recomp/build_all.py,
# port/host/audio/build.sh and port/host/shaders/build.sh first).
set -e
. "$(dirname "$0")/env.sh"; nfs_need_py
cd "$(dirname "$0")"
# cliprec.mm owns the AAC writer input and timed capture consumer. Its capture
# and fold-down symbols come from the host/media archives below; build those
# before this link (never rebuild shared archives from parallel test runners).
ffmpeg=../third_party/ffmpeg
audio=../host/audio/build
JOC_FLAGS=
set --
if [ -n "${NFS_JOC_FFMPEG:-}" ] && [ "${NFS_PUBLIC:-0}" != 1 ]; then
    ffmpeg=$NFS_JOC_FFMPEG
    audio=$audio/joc
    JOC_FLAGS=-DNFS_JOC_LIVE
    mkdir -p ../.metal-cache/mw-build
    joc_snd=../.metal-cache/mw-build/joc_snd.c
    "$TOOLS_PY" -I ../media/joc/underrun_guest.py ../recomp/out "$joc_snd"
    set -- "$joc_snd"
fi
FF=$ffmpeg/lib
# The build id in problem reports and the F10 menu: commit (+dirty), build time.
# Reused artifacts keep the id/time of their actual production build.
BUILD_ID="$(git rev-parse --short HEAD 2>/dev/null || echo unknown)$(git diff --quiet HEAD 2>/dev/null || echo +)$(date +' %Y-%m-%d %H:%M')"
# NFS_PUBLIC=1: the public build. Extra EA Trax (owner-only) is not compiled: extratrax_public.c replaces extratrax.c and
# extratrax_codec.c, so its code, catalog, F10 row and owner paths are absent (not merely off).
# Public imported cars use the trusted catalog and independent save admission.
if [ "${NFS_PUBLIC:-0}" = 1 ]; then
    PUB_FLAGS="-DNFS_PUBLIC=1"
    XT_SRC="
        extratrax_public.c
        pub_discord.c
        pub_update.m
        pub_settings.c
        report_github.m
        report_submit.m
    "
    CARS_SRC="
        private_cars_public.c
        car_catalog.c
        carsave_public.c
    "
else
    PUB_FLAGS=""
    XT_SRC="
        extratrax.c
        extratrax_codec.c
    "
    CARS_SRC="
        private_cars.c
        car_physics.c
    "
fi
SERVER_FLAGS=""; SERVER_LIB=""
if [ -f ../recomp/out/server/server.a ]; then
    SERVER_FLAGS="-DNFS_SERVER_LINKED=1"; SERVER_LIB=../recomp/out/server/server.a
fi
exec "$TOOLS_PY" -I ../recomp/build_inputs.py --runtime-build "${BOOT_OUT:-boot}" "$BUILD_ID" \
    -O2 \
    -g \
    -w \
    -DSAVE_TIMING_ENABLED \
    $PUB_FLAGS \
    $JOC_FLAGS \
    $SERVER_FLAGS \
    -I ../recomp \
    -I ../recomp/out \
    -I "$ffmpeg/include" \
    -fobjc-arc \
    -- \
    music_balance.c \
    trigopt.c \
    car_audio.c \
    car_audio_tmx.c \
    car_grip.c \
    car_performance.c \
    car_grip_force.c \
    car_grip_wheel.c \
    car_grip_assist.c \
    car_grip_bridge.c \
    car_audio_runtime.c \
    car_audio_csis.c \
    car_audio_engine_class.c \
    car_audio_player.c \
    car_audio_backend.c \
    car_audio_filter.c \
    boot.c \
    cash_cheat.c \
    underglow_ui.c \
    underglow_menu.c \
    headlights.m \
    lamp_pools.m \
    headlight_profile.c \
    autobeam.c \
    underglow_render.m \
    rain_cover.m \
    underglow_light.m \
    underglow.c \
    underglow_store.c \
    underglow_photometry.c \
    car85.c \
    bmw_availability.c \
    contact_mass.c \
    $CARS_SRC \
    server_loader.c \
    lanserver_selftest.c \
    app.m \
    pub_update_launch.m \
    heap.c \
    d3dx.c \
    d3dx_effect.c \
    threads.c \
    user32.m \
    d3d9.m \
    render.m \
    sign_diag.m \
    pipeline_cache.m \
    render_target.m \
    render_query.m \
    render_present.m \
    cliprec.mm \
    live_encode.mm \
    live_seg.mm \
    livestream.mm \
    stream_key.m \
    live_fake.m \
    clip_packets.mm \
    replay.mm \
    replay_export.mm \
    replay_input.c \
    replay_bindings.c \
    render_post.m \
    shared_depth.m \
    atmosphere.m \
    pre_treatment.m \
    post_cuts.c \
    render_thread.m \
    rt_scene.m \
    rt_bounce.m \
    rt_shadow.m \
    rt_sun.m \
    rt_vehicles.m \
    rt_world.m \
    render_gbuffer.m \
    soft_smoke_half.m \
    gpupass.m \
    dsound.c \
    audio_limiter.c \
    g4_capture.c \
    g4_head_motion.m \
    posaudio.c \
    dinput.c \
    ws2_32.c \
    interp.c \
    diag.c \
    save_timing.c \
    breaker_diag.c \
    diag_car.c \
    imports.c \
    movies.c \
    x360.m \
    x360_post.m \
    lens_drops.c \
    x360_textures.m \
    padprompts.c \
    maxperf_career.c \
    padbind.c \
    controlpages.c \
    controltype.c \
    pedals.c \
    steerresp.c \
    simrate_tire.c \
    simrate_launch.c \
    simrate_brake.c \
    simrate_busted.c \
    simrate_engineaudio.c \
    simrate_steer.c \
    chasecam.c \
    vinyls.m \
    widescreen.c \
    temporal_state.c \
    temporal_render.m \
    padguest.c \
    qrsplit.c \
    splitworld.c \
    splitcapture.c \
    mirror.c \
    lampglow.c \
    aa_setting.c \
    live_picture.c \
    live_picture_sweep.c \
    alpha_to_coverage.c \
    clearcoat.c \
    decal_depth.m \
    car_shadow.m \
    rt_road.m \
    rt_paint.m \
    rt_raycost.m \
    rt_gi.m \
    rt_path.m \
    night_barrier.m \
    lampbatch.m \
    detail.c \
    streaming.c \
    bootflow.c \
    pacing.c \
    rumble.m \
    padfx.m \
    padlink.c \
    feedback.c \
    overlay.m \
    probe.m \
    paint_flake.c \
    glass_port.m \
    car_normals_port.m \
    materials.m \
    water_port.m \
    particles_physical.c \
    realworld_materials.c \
    traffic_detail.c \
    traffic_pilot.c \
    roadfilm.m \
    lighting.c \
    daynight.c \
    daynight_clock.c \
    lighting_mode.c \
    daynight_shadows.c \
    daynight_stream.m \
    daynight_lamps.c \
    night_lamps.c \
    daynight_carlamps.c \
    traffic_headlights.c \
    flare_streaks.c \
    car_locallight.c \
    -x objective-c daynight_sky.c -x none \
    settings.c \
    text_fit.c \
    settings_port.c \
    portmenu.m \
    guide.m \
    report.m \
    blackbox.c \
    blackbox_errors.c \
    blackbox_render.m \
    blackbox_input.c \
    blackbox_mw.c \
    blackbox_mw_fe.c \
    blackbox_mw_cinematics.c \
    onscreen_keyboard.c \
    gpuclients.m \
    slowlog.m \
    slowlog_lumab.c \
    slowclock.c \
    gameplay_opts.c \
    fe_console.c \
    mw_lighting_menu.c \
    attrib_x360.c \
    trees.c \
    auxlights.c \
    x360audio.c \
    reverbfade.c \
    $XT_SRC \
    x360abk.c \
    x360copspeech.c \
    x360nisaudio.c \
    x360_shadow_fit.cpp \
    "$@" \
    -- \
    ../recomp/out/speed.a \
    $SERVER_LIB \
    "$audio/libhostaudio.a" \
    "$audio/libmedia.a" \
    ../host/shaders/build/libsmtranslate.a \
    "$FF/libavformat.a" \
    "$FF/libavcodec.a" \
    "$FF/libswscale.a" \
    "$FF/libswresample.a" \
    "$FF/libavutil.a" \
    -lc++ \
    -lz \
    -framework Accelerate \
    -framework AudioToolbox \
    -framework CoreAudio \
    -framework CoreMotion \
    -framework CoreFoundation \
    -framework AVFoundation \
    -framework VideoToolbox \
    -framework CoreVideo \
    -framework CoreMedia \
    -framework Cocoa \
    -framework QuartzCore \
    -framework Metal \
    -weak_framework MetalFX \
    -framework ImageIO \
    -framework CoreGraphics \
    -framework CoreText \
    -framework CoreServices \
    -framework GameController \
    -framework IOKit \
    -framework Security \
    -framework SystemConfiguration
