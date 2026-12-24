// render_present.m - Present, frame timing and diag capture encoding (split from render.m; shared state in render_internal.h).
#include "render_internal.h"
#include "sign_diag.h"
#include "brightness.h"
#include "rt_scene.h"
#include "rt_bounce.h"
#include "rt_vehicles.h"
#include "rt_world.h"
#include "hdr_output.h"
#include "hdrclip.h"
#import <Cocoa/Cocoa.h>
#include "settings.h"
#include "framecap.h"
#include "cliprec.h"
#include "rt_native.h"
#include "rt_quality.h"
#include "rt_sun.h"
#include <stdatomic.h>
#include <errno.h>
#include <time.h>

void report_note(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
#include "present_image_diag_impl.h"

// ---------------- present ----------------
// The game thread has no run loop, so nothing drained its autorelease pool: every frame's render pass descriptors,
// encoders and command buffers stayed alive (~11 MB a minute). A pool now spans each frame, from Present to Present.
void *objc_autoreleasePoolPush(void);
void objc_autoreleasePoolPop(void *pool);
static void frame_pool_cycle(void) {
    static __thread void *pool;
    if (pool) objc_autoreleasePoolPop(pool);
    pool = objc_autoreleasePoolPush();
}
// Per-frame timing is diagnostic only; ordinary presentation reads no clocks here.
static uint64_t present_timing_frame;
typedef struct { uint64_t frame; double present; } PresentTiming;
static PresentTiming present_timing_begin(uint64_t frame) {
    PresentTiming timing = {.frame = frame};
    if (!diag_on) return timing;
    timing.present = host_ticks() / 1e9;
    present_timing_frame = frame;
    NSWindow *window = [layer.delegate isKindOfClass:NSView.class] ? ((NSView *)layer.delegate).window : nil;
    NSScreen *screen = window.screen ?: NSScreen.mainScreen;
    double update = 0;
    if (@available(macOS 12.0, *)) update = screen.lastDisplayUpdateTimestamp;
    diag_event("present-frame frame=%llu Present=%.9f screen_update=%.9f",
               (unsigned long long)frame, timing.present, update);
    return timing;
}
void present_timing_wait(uint64_t deadline, uint64_t woke, uint64_t acquired) {
    if (diag_on)
        diag_event("present-loop frame=%llu deadline=%.9f wake=%.9f acquired=%.9f",
                   (unsigned long long)(present_timing_frame + 1), deadline / 1e9, woke / 1e9, acquired / 1e9);
}
// Per-frame GPU timing for stats.log: how long Present waits for the GPU (for the previous frame), and the GPU
// time of each frame's last command buffer (from its completion handler).
static uint64_t wait_ns, gpu_ns, timed_frames;
static uint64_t wall_acc_ns, wall_acc_n;   // perf.tsv gpu_wall: kernelStart (queued to the GPU) to GPUEnd, per completed command buffer
// Intervals between frames actually shown, by length: <12 ms, 12-20.5, 20.5-29, longer; [4] = dropped drawables.
static uint64_t present_hist[5];
void render_present_hist(uint64_t out[5]) { for (int i = 0; i < 5; ++i) out[i] = __atomic_exchange_n(&present_hist[i], 0, __ATOMIC_RELAXED); }
static pthread_mutex_t presentation_mu = PTHREAD_MUTEX_INITIALIZER;
static RenderPresentation presentation;
static double last_presented;
static double gpu_average;              // seconds; completion-thread EMA, only used by opt-in adaptive scheduling
#if NFS_GAME == NFS_GAME_PRIVATE
static id<MTLSharedEvent> upload_fence;

void render_wait_uploads(uint64_t serial) {
    if (upload_fence && in_flight(serial)) {
        // GPU reads of the upload ring end at this signal. Other consumers of
        // wait_serial still see the completion handlers finish in their usual order.
        if (@available(macOS 12.0, *))
            if ([upload_fence waitUntilSignaledValue:serial timeoutMS:50]) return;
    }
    // Command-buffer errors can skip the signal. The completion handler still
    // advances the ordinary fence and reports the error.
    wait_serial(serial);
}
#endif
#if NFS_GAME == NFS_GAME_MW
// The loop starts recording against an estimate of when the last submitted frame will finish.
// The upload fence still bounds the number of live frames independently of this estimate.
static int tree_pace_next;
static uint64_t tree_pace_start;       // game thread, after both loop waits
static uint64_t tree_cpu_serial, tree_cpu_ns;  // these and the GPU samples are protected by done_mu
static uint64_t tree_gpu_serial, tree_gpu_end, tree_gpu_ns;

static int tree_pace_enabled(void) {
    static int enabled = -1;
    if (enabled < 0) {
        const char *control = diag_on ? getenv("BOOT_DIAG_TREE_PACING") : NULL;
        enabled = !control || strcmp(control, "queued") != 0;
    }
    return enabled;
}

static uint64_t tree_pace_average(uint64_t previous, uint64_t sample) {
    return previous ? (3 * previous + sample) / 4 : sample;
}

int render_frame_pace_deadline(uint64_t *deadline) {
    *deadline = 0;
    if (!tree_pace_next) return 0;
    uint64_t submitted = frame_serial - 1;
    pthread_mutex_lock(&done_mu);
    if (tree_gpu_serial && tree_gpu_serial < submitted && submitted - tree_gpu_serial <= 2 &&
        tree_cpu_serial && tree_cpu_serial >= submitted - 1) {
        uint64_t finish = tree_gpu_end + (submitted - tree_gpu_serial) * tree_gpu_ns;
        // Leave 2.25 ms of overlap even when recording happens to be faster than the GPU.
        uint64_t lead = MAX(tree_cpu_ns, tree_gpu_ns) + 2250000;
        if (finish > lead) *deadline = finish - lead;
    }
    pthread_mutex_unlock(&done_mu);
    return 1;
}

void render_frame_pace_started(uint64_t acquired) {
    tree_pace_start = acquired;
}

static void tree_pace_submitted(uint64_t serial, uint64_t start) {
    uint64_t elapsed = host_ticks() - start;
    if (elapsed > 50000000) return;      // skip loads and diagnostic pauses
    pthread_mutex_lock(&done_mu);
    if (serial > tree_cpu_serial) {
        uint64_t previous = serial == tree_cpu_serial + 1 ? tree_cpu_ns : 0;
        tree_cpu_ns = MAX(elapsed, tree_pace_average(previous, elapsed));  // react immediately to slower recording
        tree_cpu_serial = serial;
    }
    pthread_mutex_unlock(&done_mu);
}
#endif
static double next_display;
void render_presentation_changed(void) { next_display = 0; }
// Called on the game thread. This is presentation policy, never a sim clock.
void render_presentation_stats(RenderPresentation *out) {
    static double refresh_ms = 1000.0 / 60, min_ms, max_ms, granularity_ms;
    static int vrr, native_fullscreen;
    double now = host_ticks() / 1e9;
    if (now >= next_display) {
        next_display = now + 1;
        NSWindow *window = [layer.delegate isKindOfClass:NSView.class] ? ((NSView *)layer.delegate).window : nil;
        NSScreen *s = window.screen ?: NSScreen.mainScreen;
        double hz = s.maximumFramesPerSecond;
        refresh_ms = 1000.0 / (hz > 0 ? hz : 60);
        min_ms = max_ms = granularity_ms = 0;
        if (@available(macOS 12.0, *)) {
            min_ms = s.minimumRefreshInterval * 1000;
            max_ms = s.maximumRefreshInterval * 1000;
            granularity_ms = s.displayUpdateGranularity * 1000;
            if (min_ms > 0) refresh_ms = min_ms;
        }
        vrr = min_ms > 0 && max_ms > min_ms + 0.01 && granularity_ms == 0;
        native_fullscreen = !!(window.styleMask & NSWindowStyleMaskFullScreen);
    }
    static const int limits[] = {0, 120, 60, 40};
    int choice = settings_get("graphics.frame_rate_limit");
    int limit = choice >= 0 && choice < 4 ? limits[choice] : 0;
    pthread_mutex_lock(&presentation_mu);
    presentation.limit = limit;
    presentation.refresh_ms = refresh_ms;
    presentation.min_ms = min_ms; presentation.max_ms = max_ms; presentation.granularity_ms = granularity_ms;
    presentation.vrr_available = vrr; presentation.native_fullscreen = native_fullscreen;
    presentation.vrr_requested = settings_get("graphics.variable_refresh") == 1;
    presentation.adaptive_scheduling = presentation.vrr_requested && vrr && native_fullscreen &&
        (!limit || 1000.0 / limit <= max_ms);
    presentation.display_sync = layer ? layer.displaySyncEnabled : 1;
    presentation.duration_ms = framecap_duration(1000.0 / refresh_ms, limit) * 1000;
    if (presentation.adaptive_scheduling) {
        double target = limit ? 1000.0 / limit : gpu_average * 1000;
        presentation.duration_ms = fmax(min_ms, fmin(max_ms, target));
    }
    *out = presentation;
    pthread_mutex_unlock(&presentation_mu);
}
static void presented(id<MTLDrawable> drawable) {
    // Metal reports actual display time here, not submission or GPU completion.
    double t = drawable.presentedTime;
    pthread_mutex_lock(&presentation_mu);
    if (t <= 0) {
        ++presentation.shown[4];
        __atomic_fetch_add(&present_hist[4], 1, __ATOMIC_RELAXED);
    } else if (t > last_presented) {
        if (last_presented > 0) {
            double ms = (t - last_presented) * 1000;
            ++presentation.shown[framecap_interval_bucket(ms)];
            __atomic_fetch_add(&present_hist[ms < 12 ? 0 : ms < 20.5 ? 1 : ms < 29 ? 2 : 3], 1, __ATOMIC_RELAXED);
        }
        last_presented = t;
    }
    pthread_mutex_unlock(&presentation_mu);
}
// The game loop's frame duration under the limit (pacing.c, looppace.h), ms; 0 when Off.
double render_loop_limit_ms(void) {
    if (!mtl) return 0;
    RenderPresentation p;
    render_presentation_stats(&p);
    return p.limit > 0 ? p.duration_ms : 0;
}
void render_frame_timing(double *wait_ms, double *gpu_ms) {
    uint64_t n = __atomic_exchange_n(&timed_frames, 0, __ATOMIC_RELAXED), g = __atomic_exchange_n(&gpu_ns, 0, __ATOMIC_RELAXED);
    *wait_ms = n ? wait_ns / 1e6 / n : 0;
    *gpu_ms = n ? g / 1e6 / n : 0;
    wait_ns = 0;
}
// perf.tsv's gpu_wall: mean ms from the command buffer reaching the GPU queue (kernelStartTime) to its GPU end since the last call.
// Beside gpu_mean (GPUStart..GPUEnd) it separates a GPU that runs the work slower from one that starts it late (waiting behind
// another client's work or a clock ramp).
double render_gpu_wall_ms(void) {
    uint64_t n = __atomic_exchange_n(&wall_acc_n, 0, __ATOMIC_RELAXED), w = __atomic_exchange_n(&wall_acc_ns, 0, __ATOMIC_RELAXED);
    return n ? w / 1e6 / n : 0;
}
// ---------------- diag captures, encoded off the game thread ----------------
// Full-size PNGs take ~100-300 ms to encode at 4K: done on the game thread (or in a command buffer's completion
// handler, which holds back every later frame's completion) that stalled the game and, at 120 Hz, went past the
// 100 ms catch-up limit, so diag runs lost game time. The frame's copy is a shared buffer filled by the GPU; once
// its command buffer completes, a background queue encodes it. At most 8 single shots wait (a 4K frame is 33 MB);
// a BOOT_DIAG_SEQ burst (already held in memory) is queued whole.
static dispatch_queue_t png_q;
static dispatch_semaphore_t png_slots;
static void png_drain(void) { if (png_q) dispatch_sync(png_q, ^{}); }   // at exit: finish the files
static void png_after(id<MTLCommandBuffer> cb, id<MTLBuffer> buf, const char *path, uint32_t w, uint32_t h, int bounded) {
    if (!png_q) {
        png_q = dispatch_queue_create("nfsmw.diagpng", DISPATCH_QUEUE_SERIAL);
        png_slots = dispatch_semaphore_create(8);
        atexit(png_drain);
    }
    if (bounded) {
        diag_capture_begin();
        dispatch_semaphore_wait(png_slots, DISPATCH_TIME_FOREVER);
        diag_capture_end();
    }   // earlier shots are on committed frames
    char *p = strdup(path);
    [cb addCompletedHandler:^(id<MTLCommandBuffer> b) {
        (void)b;
        dispatch_async(png_q, ^{
            diag_png(p, buf.contents, w, h, w * 4, 0);
            free(p);
            if (bounded) dispatch_semaphore_signal(png_slots);
        });
    }];
}
// ---------------- presenting ----------------
// The finished frame is copied to present_tex in the frame's command buffer; a serial queue then takes a drawable
// from the layer and shows the copy. While the compositor isn't showing the window (covered, hidden, another
// Space) the layer hands out no drawables and nextDrawable blocks for up to a second. That wait happens on the
// presenter queue and frames finished meanwhile aren't shown, so the game never waits for the compositor.
// Order on the GPU: the presenter's command buffer is committed after the frame's, and the next copy into
// present_tex is only encoded once the presenter has committed, so the queue never overwrites a frame being shown.
static dispatch_queue_t present_q;
static _Atomic int presenting;
void overlay_present(id<MTLCommandBuffer> cb);
// The game's gamma ramp (SetGammaRamp, its Brightness option), as D3D9 applies it to a fullscreen swap chain: per channel
// out = ramp[in] / 65535 for the 8-bit value, on the finished frame (post chain and HUD). Applied in the copy to
// present_tex, so the F10 menu (its own window) and the performance overlay (its own layer) are not graded. The identity
// ramp (the default) keeps the plain blit.
static float gamma_lut[768];
static int gamma_active, present_graded;   // present_graded: this frame's present_tex has the ramp (diag shots then read it)
void render_set_gamma(const uint16_t ramp[768]) {
    // Test-only override wins over boot preferences, slider previews and guest SetGammaRamp calls.
    static int test_checked, test_active;
    static uint16_t test_ramp[768];
    if (!test_checked) {
        test_checked = 1;
        const char *e = getenv("NFS_TEST_GAMMA");
        double gamma = e ? atof(e) : 0;
        test_active = isfinite(gamma) && gamma > 0;
        if (test_active)
            for (int i = 0; i < 768; ++i)
                test_ramp[i] = (uint16_t)(65535.0 * pow((i & 255) / 255.0, 1.0 / gamma) + 0.5);
    }
    if (test_active) ramp = test_ramp;
    int identity = 1;
    for (int i = 0; i < 768; ++i) {
        gamma_lut[i] = ramp[i] / 65535.0f;
        if (ramp[i] != (i & 255) * 257) identity = 0;
    }
    gamma_active = !identity;
}
static const char *const gamma_src =
"#include <metal_stdlib>\nusing namespace metal;\n"
"struct VOut { float4 pos [[position]]; float2 uv; };\n"
"vertex VOut gamma_vs(uint vid [[vertex_id]]) { float2 p = float2((vid << 1) & 2, vid & 2); VOut o; o.pos = float4(p * float2(2, -2) + float2(-1, 1), 0, 1); o.uv = p; return o; }\n"
"fragment float4 gamma_fs(VOut i [[stage_in]], texture2d<float> s [[texture(0)]], constant float *lut [[buffer(0)]]) {\n"
"    constexpr sampler pt(filter::nearest, address::clamp_to_edge);\n"
"    float4 c = s.sample(pt, i.uv); uint3 n = uint3(clamp(c.rgb, 0.0, 1.0) * 255.0 + 0.5);\n"
"    return float4(lut[n.r], lut[256 + n.g], lut[512 + n.b], c.a);\n"
"}\n";
static id<MTLLibrary> gamma_lib;   // compiled at load (render_present_warm): a ramp set in play must not compile
static id<MTLLibrary> gamma_library(NSError **err) {
    if (!gamma_lib) gamma_lib = pipeline_library_source([NSString stringWithUTF8String:gamma_src], "gamma", err);
    return gamma_lib;
}
static void gamma_blit(void) {
    static id<MTLRenderPipelineState> pso;
    if (!pso) {
        NSError *err = nil;
        id<MTLLibrary> lib = gamma_library(&err);
        MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
        pd.vertexFunction = [lib newFunctionWithName:@"gamma_vs"];
        pd.fragmentFunction = [lib newFunctionWithName:@"gamma_fs"];
        pd.colorAttachments[0].pixelFormat = present_tex.pixelFormat;
        pso = pipeline_build(pd, __func__, &err);
        if (!pso) { fprintf(stderr, "boot: gamma ramp pipeline: %s\n", err.localizedDescription.UTF8String); gamma_active = 0; }
    }
    if (!pso) return;
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = present_tex; rp.colorAttachments[0].loadAction = MTLLoadActionDontCare; rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    blackbox_render_host(frame_serial, BB_HOST_GAMMA);
    if (gpt_on) gpt_render_auto(rp, "gamma");
    id<MTLRenderCommandEncoder> e = [cmd renderCommandEncoderWithDescriptor:rp];
    if (gpt_on) gpt_name(e);
    [e setRenderPipelineState:pso];
    [e setFragmentTexture:backbuffer_tex atIndex:0];
    [e setFragmentBytes:gamma_lut length:sizeof gamma_lut atIndex:0];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
}
// BEGIN HDR output S helpers (hdr_output_test.py executes these production helpers).
// BGRA8 inputs are the finished legacy frame. The M composition surface holds
// extended-sRGB values so HUD blending retains its legacy gamma-space contract.
// The separate transport texture and native drawable are display-linear.
static int hdr_output_requested, hdr_output_on;
static float hdr_frame_headroom = 1;
static id<MTLTexture> hdr_present_tex;
static uint64_t hdr_nil_drawables, hdr_errors;
static float hdr_brightness_exponent(unsigned channel) {
    // EDR only: continuous power through the guest's gamma-space midpoint.
    // Identity stays exact; power ramps retain their exponent up to the 16-bit
    // guest quantization. Arbitrary ramps become this smooth approximation.
    // 0/1 stay fixed, so white HUD/menu/FMV pixels remain paper white.
    if(!gamma_active)return 1;
    float y=gamma_lut[channel*256+128];
    return fminf(8,fmaxf(.125f,logf(fmaxf(y,1.0f/65535))/logf(128.0f/255)));
}
int render_hdr_output_enabled(void) { return hdr_output_on; }
const char *render_hdr_output_status(void) {
    if(nfs_hdr_output_mode()==0) {
        // Auto decides at launch (the setting needs a restart); afterwards report the current screen, like On.
        if(!hdr_output_requested)return "Auto: SDR (no HDR at launch; restart to re-check)";
        return hdr_output_on && hdr_frame_headroom>1 ? "Auto: HDR active" : "Auto: SDR on this screen";
    }
    return !hdr_output_requested ? "Off" : hdr_output_on && hdr_frame_headroom>1 ? "EDR active" : "SDR fallback";
}
static NSScreen *hdr_output_screen(void) {
    NSWindow *w = [layer.delegate isKindOfClass:NSView.class] ? ((NSView *)layer.delegate).window : nil;
    return w.screen ?: NSScreen.mainScreen;
}
float render_hdr_display_potential(void) {
    __block float potential=1;
    void (^sample)(void)=^{ potential=(float)hdr_output_screen().maximumPotentialExtendedDynamicRangeColorComponentValue; };
    if(NSThread.isMainThread)sample();else dispatch_sync(dispatch_get_main_queue(),sample);
    return isfinite(potential) ? potential : 1;
}
static float hdr_output_ceiling(float h) {
    if(!isfinite(h) || h<=1)return 1;
    h=fminf(h,65504);
    __fp16 half=(__fp16)h;
    // Round down to an actual transport value, including fractional headroom.
    if((float)half>h) { uint16_t bits;memcpy(&bits,&half,2);--bits;memcpy(&half,&bits,2); }
    return (float)half;
}
static void hdr_output_frame_boundary(void) {
    if(!hdr_output_on)return;
    __block float h=1;
    void (^sample)(void)=^{ h=(float)hdr_output_screen().maximumExtendedDynamicRangeColorComponentValue; };
    if(NSThread.isMainThread)sample();else dispatch_sync(dispatch_get_main_queue(),sample);
    // NFS_TEST_HDR_HEADROOM=<x>: a background test window never gets EDR headroom from the screen; force the composition path.
    static float forced=-1;
    if(forced<0){const char *e=getenv("NFS_TEST_HDR_HEADROOM");forced=e?(float)atof(e):0;}
    if(forced>1)h=forced;
    // Poll the actual window.screen every frame: moves, HDR mode changes and
    // wake need no asynchronous notification that could mutate a world frame.
    // Transport stays linear/16F for this renderer's lifetime. H<=1 uses the
    // exact SDR copy/LUT, then decodes those bytes for the linear layer.
    float ceiling=hdr_output_ceiling(h);
    if(diag_on && ceiling!=hdr_frame_headroom)
        diag_event("hdr_output: frame headroom %.6f -> %.6f",hdr_frame_headroom,ceiling);
    hdr_frame_headroom=ceiling;
}
float render_hdr_headroom(void) { return hdr_output_on ? hdr_frame_headroom : 1; }
static void hdr_output_diag(const char *stage, MTLPixelFormat actual) {
    if (!diag_on || !hdr_output_requested) return;
    NSScreen *s = hdr_output_screen();
    diag_event("hdr_output: %s requested=edr active=%d headroom=%.6f potential=%.6f reference=%.6f layer_format=%lu drawable_format=%lu nil_drawables=%llu errors=%llu HDR_transport=unknown",
               stage, hdr_output_on, s.maximumExtendedDynamicRangeColorComponentValue,
               s.maximumPotentialExtendedDynamicRangeColorComponentValue, s.maximumReferenceExtendedDynamicRangeColorComponentValue,
               (unsigned long)layer.pixelFormat, (unsigned long)actual,
               (unsigned long long)__atomic_load_n(&hdr_nil_drawables, __ATOMIC_RELAXED),
               (unsigned long long)__atomic_load_n(&hdr_errors, __ATOMIC_RELAXED));
}
static void hdr_output_error(const char *what, NSError *error) {
    if (!diag_on || !hdr_output_requested) return;
    __atomic_fetch_add(&hdr_errors, 1, __ATOMIC_RELAXED);
    diag_event("hdr_output: error=%s detail=%s", what, error.localizedDescription.UTF8String ?: "unavailable");
    hdr_output_diag("error", MTLPixelFormatInvalid);
}
static const char *const hdr_output_src =
"#include <metal_stdlib>\nusing namespace metal;\n"
"struct HOut { float4 pos [[position]]; float2 uv; };\n"
"vertex HOut hdr_vs(uint vid [[vertex_id]]) { float2 p=float2((vid<<1)&2,vid&2); HOut o; o.pos=float4(p*float2(2,-2)+float2(-1,1),0,1); o.uv=p; return o; }\n"
"float3 hdr_decode(float3 x) { return select(pow((x+0.055)/1.055,float3(2.4)),x/12.92,x<=0.04045); }\n"
"float3 hdr_encode(float3 x) { return select(1.055*pow(x,float3(1.0/2.4))-0.055,12.92*x,x<=0.0031308); }\n"
"fragment float4 hdr_fs(HOut i [[stage_in]], texture2d<float> s [[texture(0)]], constant uint &mode [[buffer(0)]], constant float *lut [[buffer(1)]], constant float4 &tone [[buffer(2)]]) {\n"
"  constexpr sampler pt(filter::nearest,address::clamp_to_edge); float4 c=s.sample(pt,i.uv);\n"
"  c.rgb=max(select(c.rgb,float3(0),!isfinite(c.rgb)),0.0);\n"
"  if (mode&16) {\n"
"    c.rgb=hdr_decode(c.rgb); float peak=max(c.r,max(c.g,c.b));\n"
"    if(peak>1.0) c.rgb *= (1.0+(tone.w-1.0)*(1.0-exp(-(peak-1.0)/(tone.w-1.0))))/peak;\n"
"    c.rgb=hdr_encode(c.rgb);\n"
"  } else if (mode&8) {\n"
"    c.rgb=hdr_decode(min(pow(c.rgb,tone.xyz),float3(65504)));\n"
"    float peak=max(c.r,max(c.g,c.b)); if(peak>tone.w)c.rgb*=tone.w/peak;\n"
"  } else if (!(mode&1)) {\n"
"    if (mode&2) { uint3 n=uint3(clamp(c.rgb,0.0,1.0)*255.0+0.5); c.rgb=float3(lut[n.r],lut[256+n.g],lut[512+n.b]); }\n"
"    c.rgb=hdr_decode(max(c.rgb,0.0));\n"
"  }\n"
"  c.rgb=max(select(c.rgb,float3(0),!isfinite(c.rgb)),0.0);\n"
"  if (mode&4) {\n"
// SDR captures: hue-preserving exponential shoulder above .75, ceiling 1,
// followed by sRGB encoding. This is capture policy only, never EDR display tone.
"    float peak=max(c.r,max(c.g,c.b));\n"
"    if (peak>0.75) c.rgb *= (0.75+0.25*(1.0-exp(-(peak-0.75)/0.25)))/peak;\n"
"    c.rgb=hdr_encode(clamp(c.rgb,0.0,1.0));\n"
"  }\n"
"  return float4(c.rgb,clamp(c.a,0.0,1.0));\n"
"}\n";
static id<MTLRenderPipelineState> hdr_output_pipeline_samples(MTLPixelFormat format, NSUInteger samples) {
    // Used only by the game thread (copy/capture); final presentation uses quad_into.
    static id<MTLLibrary> lib;
    static NSMutableDictionary<NSNumber *, id<MTLRenderPipelineState>> *states;
    if (!states) states = [NSMutableDictionary new];
    NSNumber *key=@(((uint64_t)format<<32)|samples);
    id<MTLRenderPipelineState> pso = states[key];
    if (pso) return pso;
    NSError *error = nil;
    if (!lib) lib = pipeline_library_source([NSString stringWithUTF8String:hdr_output_src], "hdr_output", &error);
    if (!lib) { hdr_output_error("library", error); return nil; }
    MTLRenderPipelineDescriptor *pd = [MTLRenderPipelineDescriptor new];
    pd.vertexFunction = [lib newFunctionWithName:@"hdr_vs"];
    pd.fragmentFunction = [lib newFunctionWithName:@"hdr_fs"];
    pd.colorAttachments[0].pixelFormat = format;
    pd.rasterSampleCount = samples;
    pso = pipeline_build(pd, __func__, &error);
    if (pso) states[key] = pso;
    else hdr_output_error("pipeline", error);
    return pso;
}
static id<MTLRenderPipelineState> hdr_output_pipeline(MTLPixelFormat format) { return hdr_output_pipeline_samples(format,1); }
static void hdr_encode_pass(id<MTLCommandBuffer> cb, id<MTLTexture> src, id<MTLTexture> dst,
                            id<MTLRenderPipelineState> pso, unsigned mode, const float tone[4],
                            const float *lut, int track) {
    MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
    rp.colorAttachments[0].texture = dst;
    rp.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    rp.colorAttachments[0].storeAction = MTLStoreActionStore;
    if (track) gpt_render_auto(rp, (mode & 20) ? "HDR SDR capture" : "EDR copy");
    id<MTLRenderCommandEncoder> e = [cb renderCommandEncoderWithDescriptor:rp];
    if (track) gpt_name(e);
    [e setRenderPipelineState:pso];
    [e setFragmentTexture:src atIndex:0];
    [e setFragmentBytes:&mode length:sizeof mode atIndex:0];
    [e setFragmentBytes:lut length:sizeof gamma_lut atIndex:1];
    [e setFragmentBytes:tone length:4*sizeof(float) atIndex:2];
    [e drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [e endEncoding];
}

#if NFS_GAME == NFS_GAME_MW
// Only one queued presentation owns this snapshot until it commits. A
// drawable resize or a recorder needs a separate linear image for sampling.
enum { HDR_DIRECT = 3 };
static id<MTLRenderPipelineState> hdr_direct_pso;
static float hdr_direct_tone[4];
static id<MTLTexture> hdr_linear_frame(id<MTLCommandBuffer> cb, id<MTLTexture> src,
                                       id<MTLTexture> drawable, int recording) {
    static id<MTLTexture> intermediate;
    static const float unused_lut[768];
    int direct=!recording && drawable.width==src.width && drawable.height==src.height &&
               drawable.pixelFormat==src.pixelFormat;
    if (!direct && (!intermediate || intermediate.width!=src.width || intermediate.height!=src.height)) {
        MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:src.pixelFormat
            width:src.width height:src.height mipmapped:NO];
        d.usage=MTLTextureUsageShaderRead|MTLTextureUsageRenderTarget;
        d.storageMode=MTLStorageModePrivate;
        intermediate=[src.device newTextureWithDescriptor:d];
        if (!intermediate) abort();
    }
    hdr_encode_pass(cb,src,direct?drawable:intermediate,hdr_direct_pso,8,hdr_direct_tone,unused_lut,0);
    return direct ? nil : intermediate;
}
#endif

static int hdr_output_blit(id<MTLCommandBuffer> cb, id<MTLTexture> src, id<MTLTexture> dst, int capture, int grade) {
    id<MTLRenderPipelineState> pso = hdr_output_pipeline_samples(dst.pixelFormat,dst.sampleCount);
    if (!pso) return 0;
    unsigned mode = (src.pixelFormat == MTLPixelFormatRGBA16Float ? 1 : 0) | (grade ? 2 : 0) | (capture ? 4 : 0);
    float tone[4]={1,1,1,render_hdr_composition_headroom()};
    if(capture==2)mode=16;                 // raw world -> gamma composition
    else if(!capture && tone[3]>1)mode=8;  // composition -> linear transport
    if(grade && (mode&8))for(unsigned c=0;c<3;++c)tone[c]=hdr_brightness_exponent(c);
    hdr_encode_pass(cb,src,dst,pso,mode,tone,gamma_lut,gpt_on);
    return 1;
}
void render_hdr_world_copy(id<MTLTexture> src,id<MTLTexture> dst) {
    ensure_cmd();blackbox_render_host(frame_serial, BB_HOST_HDR);if(!hdr_output_blit(cmd,src,dst,2,0))abort();
}
void render_hdr_output_init(void) {
    static int initialized;
    if (initialized) return;
    initialized = 1;
    hdr_output_requested = nfs_hdr_output_requested();
    if (!hdr_output_requested || !layer) return;   // SDR: no layer/colour/PSO changes
    const char *pads=getenv("NFS_PADS");
    if(pads && !strcmp(pads,"2"))return;         // shared split atlas: retain the whole SDR frame
    void (^configure)(void) = ^{
        hdr_output_diag("before-enable", MTLPixelFormatInvalid);
        layer.wantsExtendedDynamicRangeContent = YES;
        // Request transport before sampling usable headroom for a world frame.
        layer.pixelFormat = MTLPixelFormatRGBA16Float;
        CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
        layer.colorspace = cs;
        CGColorSpaceRelease(cs);
        layer.EDRMetadata = nil;
        hdr_output_on = 1;
        hdr_output_diag("after-enable", MTLPixelFormatInvalid);
    };
    if (NSThread.isMainThread) configure();
    else dispatch_sync(dispatch_get_main_queue(), configure);
    // Compile before frames; a failed HDR PSO restores the untouched SDR contract.
    if (!hdr_output_pipeline(MTLPixelFormatRGBA16Float) || !hdr_output_pipeline(MTLPixelFormatBGRA8Unorm)) {
        hdr_output_on = 0;
        void (^restore)(void) = ^{
            layer.wantsExtendedDynamicRangeContent = NO;
            layer.pixelFormat = MTLPixelFormatBGRA8Unorm;
            CGColorSpaceRef srgb_colorspace(void);
            layer.colorspace = srgb_colorspace();
            hdr_output_diag("SDR-pipeline-fallback", MTLPixelFormatInvalid);
        };
        if (NSThread.isMainThread) restore();
        else dispatch_sync(dispatch_get_main_queue(), restore);
    }
    hdr_output_frame_boundary();
}
id<MTLTexture> hdr_capture_source(id<MTLCommandBuffer> cb, id<MTLTexture> src) {
    if (src.pixelFormat != MTLPixelFormatRGBA16Float) return src;
    if(src==backbuffer_tex && render_hdr_composition_headroom()>1) {
        MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:src.width height:src.height mipmapped:NO];
        d.usage=MTLTextureUsageRenderTarget|MTLTextureUsageShaderRead;d.storageMode=MTLStorageModePrivate;
        id<MTLTexture> decoded=[mtl newTextureWithDescriptor:d];
        if(!decoded || !hdr_output_blit(cb,src,decoded,0,0))abort();src=decoded;
    }
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:src.width height:src.height mipmapped:NO];
    td.storageMode = MTLStorageModePrivate;
    td.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> sdr = [mtl newTextureWithDescriptor:td];
    if (!sdr || !hdr_output_blit(cb, src, sdr, 1, 0)) abort();   // never copy FP16 into a four-byte row
    return sdr;
}
static id<MTLTexture> hdr_shot_source(id<MTLCommandBuffer> cb, int show) {
#if NFS_GAME == NFS_GAME_MW
    if (show==HDR_DIRECT && !hdr_output_blit(cb,backbuffer_tex,hdr_present_tex,0,present_graded)) abort();
#endif
    id<MTLTexture> src = show && hdr_output_on && render_hdr_composition_headroom()>1 ? hdr_present_tex : show && present_graded ? present_tex : backbuffer_tex;
    return hdr_capture_source(cb, src);
}
// END HDR output S helpers.

static int present_copy(void) {
    static int brightness_started;
    if (!brightness_started) { brightness_started = 1; brightness_init(); }
    if (!layer || presenting || user32_window_occluded()) return 0;   // occluded: nothing would be shown
    if (!present_q) present_q = dispatch_queue_create("nfsmw.present", DISPATCH_QUEUE_SERIAL);
    present_graded = gamma_active && backbuffer_tex.width == present_tex.width && backbuffer_tex.height == present_tex.height;
    if (hdr_output_on && render_hdr_composition_headroom()>1) {
        if(!hdr_present_tex || hdr_present_tex.width!=backbuffer_tex.width || hdr_present_tex.height!=backbuffer_tex.height) {
            MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:backbuffer_tex.width height:backbuffer_tex.height mipmapped:NO];
            d.usage=MTLTextureUsageShaderRead|MTLTextureUsageRenderTarget;d.storageMode=MTLStorageModePrivate;
            hdr_present_tex=[mtl newTextureWithDescriptor:d];
        }
        blackbox_render_host(frame_serial, BB_HOST_HDR);
#if NFS_GAME == NFS_GAME_MW
        if (hdr_present_tex && bb_rt.ms.sampleCount==2 && backbuffer_tex.width==3840 &&
            backbuffer_tex.height==2160 && render_mw_world_resolve_enabled()) {
            hdr_direct_pso=hdr_output_pipeline(MTLPixelFormatRGBA16Float);
            for (unsigned c=0;c<3;++c) hdr_direct_tone[c]=present_graded?hdr_brightness_exponent(c):1;
            hdr_direct_tone[3]=render_hdr_composition_headroom();
            presenting=HDR_DIRECT;
            return HDR_DIRECT;
        }
#endif
        if(!hdr_present_tex || !hdr_output_blit(cmd,backbuffer_tex,hdr_present_tex,0,present_graded))return 0;
    } else if (present_graded) gamma_blit();
#if NFS_GAME == NFS_GAME_MW
    else if (!hdr_output_on && !float_scene_on && bb_rt.ms.sampleCount == 2 &&
             backbuffer_tex.pixelFormat == MTLPixelFormatBGRA8Unorm &&
             backbuffer_tex.width == 3840 && backbuffer_tex.height == 2160 &&
             present_tex.width == 3840 && present_tex.height == 2160 &&
             render_mw_world_resolve_enabled()) {
        presenting = 1;
        return 2;
    }
#endif
    else {
        blackbox_render_host(frame_serial, BB_HOST_COPY);
        id<MTLBlitCommandEncoder> b = gpt_blit(cmd, "blit present copy");
        [b copyFromTexture:backbuffer_tex toTexture:present_tex];
        [b endEncoding];
    }
    if(hdr_output_on && render_hdr_composition_headroom()<=1) {
        if(!hdr_present_tex || hdr_present_tex.width!=present_tex.width || hdr_present_tex.height!=present_tex.height) {
            MTLTextureDescriptor *d=[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA16Float width:present_tex.width height:present_tex.height mipmapped:NO];
            d.usage=MTLTextureUsageShaderRead|MTLTextureUsageRenderTarget;d.storageMode=MTLStorageModePrivate;
            hdr_present_tex=[mtl newTextureWithDescriptor:d];
        }
        // H=1 executes exactly the old BGRA8 copy/LUT above, then only decodes
        // those bytes for the still-linear layer. No HDR tone or power mapping.
        blackbox_render_host(frame_serial, BB_HOST_HDR);
        if(!hdr_present_tex || !hdr_output_blit(cmd,present_tex,hdr_present_tex,0,0))return 0;
    }
    presenting = 1;
    return 1;
}
static __attribute__((always_inline)) inline void present_draw(CAMetalLayer *l, id<MTLTexture> src, float clip_headroom,
                                                             double duration, const PresentTiming *timing, uint64_t serial) {
    @autoreleasepool {
        PresentTiming ticket = timing ? *timing : (PresentTiming){0};
        if(diag_on)pipeline_frame_scope(1);
        id<CAMetalDrawable> d = [l nextDrawable];
        double drawable_return = (timing && diag_on) ? host_ticks() / 1e9 : 0;
        if (d) {
            if (diag_on && hdr_output_requested) {
                static uint64_t shown;
                if (++shown == 1 || shown % 240 == 0) hdr_output_diag("drawable", d.texture.pixelFormat);
                if (d.texture.pixelFormat != l.pixelFormat) hdr_output_error("drawable-format-mismatch", nil);
            }
            if (timing && diag_on) {
                [d addPresentedHandler:^(id<MTLDrawable> dr) {
                    presented(dr);
                    blackbox_render_present(serial, BB_PRESENT_SHOWN, dr.presentedTime > 0 ? 0 : 1, 0, 0, dr.presentedTime);
                    if (diag_on) diag_event("present-shown frame=%llu presentedTime=%.9f",
                                           (unsigned long long)ticket.frame, dr.presentedTime);
                }];
            } else [d addPresentedHandler:^(id<MTLDrawable> dr) {
                presented(dr);
                blackbox_render_present(serial, BB_PRESENT_SHOWN, dr.presentedTime > 0 ? 0 : 1, 0, 0, dr.presentedTime);
            }];
            id<MTLCommandBuffer> cb = [queue commandBuffer];
            blackbox_render_host(serial, BB_HOST_FINAL);
#if NFS_GAME == NFS_GAME_MW
            if (presenting==HDR_DIRECT) src=hdr_linear_frame(cb,src,d.texture,cliprec_active());
#endif
            if (src) quad_into(cb, src, MTLRegionMake2D(0, 0, src.width, src.height), d.texture, 0, 0,
                      MTLRegionMake2D(0, 0, d.texture.width, d.texture.height), 1);
            if (timing) present_image_encode(cb, d, ticket.frame);
            if (src) cliprec_present(cb, src, d, clip_headroom);
            overlay_present(cb);         // the performance overlay, on its own layer above (overlay.m)
            if (diag_on && hdr_output_requested) [cb addCompletedHandler:^(id<MTLCommandBuffer> b) {
                if (b.error) hdr_output_error("present-command-buffer", b.error);
            }];
            if (timing && diag_on) [cb addCompletedHandler:^(id<MTLCommandBuffer> b) {
                blackbox_render_complete(serial, BB_PRESENT_GPU, (uint32_t)b.status, b.GPUStartTime, b.GPUEndTime, b.error.code);
                if (diag_on) diag_event("present-gpu frame=%llu stage=present GPUEndTime=%.9f",
                                       (unsigned long long)ticket.frame, b.GPUEndTime);
            }];
            else if (blackbox_enabled()) blackbox_render_final(cb, serial);
            // Retain the minimum request. Actual versus scheduled refresh
            // anchoring is measured by the per-frame timestamps, not assumed.
            double present_call = (timing && diag_on) ? host_ticks() / 1e9 : 0;
            if (duration > 0) {
                [cb presentDrawable:d afterMinimumDuration:duration];
            } else [cb presentDrawable:d];
            double commit = (timing && diag_on) ? host_ticks() / 1e9 : 0;
            [cb commit];
            if (timing && diag_on) diag_event("present-submit frame=%llu nextDrawable=%.9f presentDrawable=%.9f commit=%.9f minimum=%.9f",
                                   (unsigned long long)ticket.frame, drawable_return, present_call, commit, duration);
        } else if (diag_on && hdr_output_requested) {
            uint64_t n = __atomic_add_fetch(&hdr_nil_drawables, 1, __ATOMIC_RELAXED);
            if (!(n & (n - 1))) hdr_output_diag("nil-drawable", MTLPixelFormatInvalid);
        }
        if (!d) blackbox_render_present(serial, BB_PRESENT_MISSING, 0, 0, 0, 0);
        if (timing && diag_on && !d) diag_event("present-submit frame=%llu nextDrawable=%.9f drawable=missing minimum=%.9f",
                                     (unsigned long long)ticket.frame, drawable_return, duration);
        if(diag_on)pipeline_frame_scope(0);
        presenting = 0;
    }
}
static void present_show(PresentTiming timing) {
    float clip_headroom = render_hdr_headroom();
    id<MTLTexture> src = hdr_output_on ? hdr_present_tex : present_tex;
    CAMetalLayer *l = layer;
    RenderPresentation policy;
    render_presentation_stats(&policy);
    double duration = policy.duration_ms / 1000;
    dispatch_queue_t q = present_q;
    // Capture diagnostic timing only when enabled; the ordinary draw uses NULL.
    if (diag_on) {
        rt_after_commit(cmd, ^{
            dispatch_async(q, ^{ present_draw(l, src, clip_headroom, duration, &timing, timing.frame); });
        });
    } else {
        rt_after_commit(cmd, ^{
            dispatch_async(q, ^{ present_draw(l, src, clip_headroom, duration, NULL, timing.frame); });
        });
    }
}

void render_present(void) {
    if (!mtl) return;
#if NFS_GAME == NFS_GAME_PRIVATE
    // A partial frame can reach Present without the native HUD target bind.
    render_float_scene_final(1);
#endif
    frame_pool_cycle();
    PresentTiming timing = present_timing_begin(frame_serial);
    if (bb_rt.ms && (probe_sig & PROBE_MSAA)) bb_rt.stale = resolve_magenta = 1;   // BOOT_DIAG_PROBE msaa (probe.m)
    msaa_resolve(&bb_rt);                 // AA on: backbuffer_tex from the multisampled back buffer (see MSAA)
    resolve_magenta = 0;
    end_pass();
    ensure_cmd();
    void probe_present(id<MTLCommandBuffer> cb, id<MTLTexture> shown);
#if NFS_GAME == NFS_GAME_MW
    if (render_hdr_composition_headroom()>1 && bb_rt.ms.sampleCount==2 &&
        backbuffer_tex.width==3840 && backbuffer_tex.height==2160)
        rt_hdr_finish(cmd,bb_rt.ms,backbuffer_tex);
#endif
    if (rt_scene_enabled() || rt_world_enabled() || rt_vehicles_enabled()) rt_scene_flush(cmd);
    if (rt_bounce_enabled()) rt_bounce_present(cmd);
    probe_present(cmd, backbuffer_tex);   // BOOT_DIAG_PROBE: what is shown, captured (probe.m)
    int show = present_copy();
    if (!show) blackbox_render_present(frame_serial, BB_PRESENT_SUPPRESSED, 0, 0, 0, 0);
    // BOOT_SHOT=frame:path.png[,frame:path.png...] saves the back buffer (debugging without a screen)
    id<MTLBuffer> shot = nil;
    char shot_path[512] = "";
    const char *spec = getenv("BOOT_SHOT");
    for (const char *p = spec; p && *p;) {
        unsigned long long fr = strtoull(p, (char **)&p, 10);
        if (*p != ':') break;
        const char *e = strchr(++p, ',');
        size_t n = e ? (size_t)(e - p) : strlen(p);
        if (fr == dev.frames && n < sizeof shot_path) { memcpy(shot_path, p, n); shot_path[n] = 0; }
        p = e ? e + 1 : p + n;
    }
    int diag_simshot_due(char *path, size_t n);
    if (!shot_path[0]) diag_simshot_due(shot_path, sizeof shot_path);
    int postfx_ab_shot(char *path, size_t n);                                 // x360_post.m: same-picture PC / X360 pairs
    postfx_ab_shot(shot_path, sizeof shot_path);
    int carpaint_ab_shot(char *path, size_t n);                               // materials.m: same-frame X360 / PC car paint
    carpaint_ab_shot(shot_path, sizeof shot_path);
    int traffic_detail_ab_shot(char *path, size_t n);
    if (diag_on) traffic_detail_ab_shot(shot_path, sizeof shot_path);
    int detail_ab_shot(char *path, size_t n);                                 // detail.c: same-frame detail distances
    detail_ab_shot(shot_path, sizeof shot_path);
    int envcube_ab_shot(char *path, size_t n);
    envcube_ab_shot(shot_path, sizeof shot_path);
    uint64_t report_generation = shot_path[0] ? 0 : report_shot();
    int due = (shot_path[0] || report_generation) ? 0 : diag_shot_due(dev.frames);
    if (due) snprintf(shot_path, sizeof shot_path, "%s/frame_%05llu.%s", diag_dir, (unsigned long long)dev.frames, due == 2 ? "png" : "jpg");
    if (due == 2) { postfx_ab_shot(shot_path, sizeof shot_path); carpaint_ab_shot(shot_path, sizeof shot_path); } // full-size front-end A/B sets
#if NFS_GAME == NFS_GAME_MW
    if (diag_on && (strstr(shot_path, "_treeproofexact.png") || strstr(shot_path, "_treeproofbreak.png") ||
                    strstr(shot_path, "_nightproof.png") || strstr(shot_path, "_worldproof.png") || strstr(shot_path, "_hdrproof.png"))) {
        NSString *prefix = [@(shot_path) stringByDeletingPathExtension];
        uint32_t w = (uint32_t)backbuffer_tex.width, h = (uint32_t)backbuffer_tex.height;
        id<MTLTexture> comparison = (strstr(shot_path, "_hdrproof.png") || strstr(shot_path, "_nightproof.png")) ? hdr_shot_source(cmd,show) : backbuffer_tex;
        rt_frame_comparison(cmd, comparison, ^(NSArray<id<MTLBuffer>> *captures, uint32_t pitch) {
            NSArray<NSString *> *labels = @[@"A0", @"A1", @"B", @"A2"];
            for (NSUInteger i = 0; i < labels.count; ++i) {
                NSString *file = [NSString stringWithFormat:@"%@_%@.png", prefix, labels[i]];
                diag_png(file.fileSystemRepresentation, captures[i].contents, w, h, pitch, 0);
            }
        });
    }
#endif
    if (shot_path[0] || report_generation) {
        shot = [mtl newBufferWithLength:backbuffer_tex.width * backbuffer_tex.height * 4 options:MTLResourceStorageModeShared];
    }
    if (shot) {
        id<MTLTexture> shot_src = hdr_shot_source(cmd, show); // SDR bytes for BOOT_DIAG and F10 reports
        id<MTLBlitCommandEncoder> b = gpt_blit(cmd, "blit diag shot");
        [b copyFromTexture:shot_src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
                sourceSize:MTLSizeMake(backbuffer_tex.width, backbuffer_tex.height, 1) toBuffer:shot destinationOffset:0
       destinationBytesPerRow:backbuffer_tex.width * 4 destinationBytesPerImage:backbuffer_tex.width * backbuffer_tex.height * 4];
        [b endEncoding];
    }
    // BOOT_DIAG_SEQ=<frame or race+N>:<count>: consecutive back buffers kept in memory and written as PNGs after the
    // last one (seq_NNNNN.png), so frame pacing and what moves between frames can be studied without the PNG
    // encoding slowing those frames down.
    static id<MTLBuffer> seq_buf[64];
    static uint64_t seq_frame[64];
    static int seq_n = -1, seq_have;
    static uint64_t seq_start;
    if (seq_n < 0) {
        seq_n = 0;
        const char *e = getenv("BOOT_DIAG_SEQ");
        const char *colon = e ? strchr(e, ':') : NULL;
        if (colon && diag_on) { seq_n = atoi(colon + 1); if (seq_n > 64) seq_n = 64; }
    }
    if (seq_n > 0 && seq_have < seq_n) {
        if (!seq_start && diag_frame_wanted(dev.frames, "BOOT_DIAG_SEQ")) seq_start = dev.frames;
        if (seq_start && dev.frames >= seq_start) {
            NSUInteger w = backbuffer_tex.width, h = backbuffer_tex.height;
            id<MTLTexture> seq_src = hdr_capture_source(cmd, backbuffer_tex);
            id<MTLBuffer> sb = [mtl newBufferWithLength:w * h * 4 options:MTLResourceStorageModeShared];
            id<MTLBlitCommandEncoder> b = gpt_blit(cmd, "blit diag shot");
            [b copyFromTexture:seq_src sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1)
                      toBuffer:sb destinationOffset:0 destinationBytesPerRow:w * 4 destinationBytesPerImage:w * h * 4];
            [b endEncoding];
            seq_frame[seq_have] = dev.frames;
            seq_buf[seq_have++] = sb;
            if (seq_have == seq_n) {
                for (int i = 0; i < seq_n; ++i) {
                    char path[1024];
                    snprintf(path, sizeof path, "%s/seq_%05llu.png", diag_dir, (unsigned long long)seq_frame[i]);
                    png_after(cmd, seq_buf[i], path, (uint32_t)w, (uint32_t)h, 0);
                    seq_buf[i] = nil;
                }
                // Multiple sim+ times request independent bounded bursts.
                seq_have = 0; seq_start = 0;
            }
        }
    }
    if (diag_on && sign_diag_on && sign_diag_active()) sign_diag_present(cmd, hdr_shot_source(cmd, show));
    if (report_generation) {
        uint32_t w = (uint32_t)backbuffer_tex.width, h = (uint32_t)backbuffer_tex.height;
        [cmd addCompletedHandler:^(id<MTLCommandBuffer> b) {
            if (b.status != MTLCommandBufferStatusCompleted || !shot) {
                report_shot_ready(report_generation, nil);
                return;
            }
            report_shot_ready(report_generation, ^int(const char *path) {
                return diag_png(path, shot.contents, w, h, w * 4, 0);
            });
        }];
    } else if (shot) png_after(cmd, shot, shot_path, (uint32_t)backbuffer_tex.width, (uint32_t)backbuffer_tex.height, 1);
    uint64_t serial = frame_serial;
    int trace_fence = diag_on && rt_quality_requested();
#if NFS_GAME == NFS_GAME_MW
    int batched = render_tree_depth_batched(serial);
    int pace = batched && tree_pace_enabled();
    uint64_t pace_start = tree_pace_start;
    tree_pace_next = pace;
    tree_pace_start = 0;
    if (diag_on) render_tree_samples_submit(cmd, serial);
#endif
    gpt_frame(cmd, serial);
    gpt_phase = "game";
#if NFS_GAME == NFS_GAME_PRIVATE
    if (serial == 1 && rt_quality_requested() && rt_sun_requested() && mtl.supportsRaytracingFromRender) {
        if (@available(macOS 12.0, *)) upload_fence = [mtl newSharedEvent];
        if (upload_fence && diag_on) diag_event("present-fence mode=gpu-event");
    }
    if (upload_fence) rt_signal_frame_end(cmd, upload_fence, serial);
#endif
    [cmd addCompletedHandler:^(id<MTLCommandBuffer> b) {
        uint64_t callback = trace_fence ? host_ticks() : 0;
        blackbox_render_complete(serial, BB_RENDER_GPU, (uint32_t)b.status, b.GPUStartTime, b.GPUEndTime, b.error.code);
        if (diag_on) diag_event("present-gpu frame=%llu stage=frame GPUEndTime=%.9f GPUStartTime=%.9f",
                               (unsigned long long)serial, b.GPUEndTime, b.GPUStartTime);
        pthread_mutex_lock(&presentation_mu);
        double gpu_time = b.GPUEndTime - b.GPUStartTime;
        if (gpu_time > 0) gpu_average = gpu_average > 0 ? 0.25 * gpu_time + 0.75 * gpu_average : gpu_time;
        pthread_mutex_unlock(&presentation_mu);
        __atomic_fetch_add(&gpu_ns, (uint64_t)((b.GPUEndTime - b.GPUStartTime) * 1e9), __ATOMIC_RELAXED);
        perf_gpu_done(serial, (b.GPUEndTime - b.GPUStartTime) * 1e3);
        __atomic_fetch_add(&timed_frames, 1, __ATOMIC_RELAXED);
        if (b.kernelStartTime > 0 && b.GPUEndTime > b.kernelStartTime) {
            __atomic_fetch_add(&wall_acc_ns, (uint64_t)((b.GPUEndTime - b.kernelStartTime) * 1e9), __ATOMIC_RELAXED);
            __atomic_fetch_add(&wall_acc_n, 1, __ATOMIC_RELAXED);
        }
        if (b.error) {
            fprintf(stderr, "boot: render: command buffer error: %s\n", b.error.localizedDescription.UTF8String);
            hdr_output_error("frame-command-buffer", b.error);
        }
        pthread_mutex_lock(&done_mu);
#if NFS_GAME == NFS_GAME_MW
        if (pace && serial > tree_gpu_serial && gpu_time > 0 && gpu_time < .05) {
            uint64_t previous = serial == tree_gpu_serial + 1 ? tree_gpu_ns : 0;
            uint64_t duration = (uint64_t)(gpu_time * 1e9);
            tree_gpu_ns = MIN(duration, tree_pace_average(previous, duration));  // react immediately to faster completion
            tree_gpu_end = (uint64_t)(b.GPUEndTime * 1e9);
            tree_gpu_serial = serial;
        }
#endif
        if (serial > done_serial) __atomic_store_n(&done_serial, serial, __ATOMIC_RELEASE);
        pthread_cond_broadcast(&done_cv);
        pthread_mutex_unlock(&done_mu);
        if (callback) {
            uint64_t published = host_ticks();
            double delivery = callback / 1e9 - b.GPUEndTime;
            if ((b.GPUEndTime > 0 && delivery > .005) || published - callback > 1000000)
                diag_event("present-fence complete frame=%llu gpu_end=%.9f callback=%.9f published=%.9f",
                           (unsigned long long)serial, b.GPUEndTime, callback / 1e9, published / 1e9);
        }
    }];
    [cmd commit];
#if NFS_GAME == NFS_GAME_MW
    if (pace && pace_start) rt_after_commit(cmd, ^{ tree_pace_submitted(serial, pace_start); });
#endif
    if (blackbox_enabled()) rt_after_commit(cmd, ^{
        blackbox_render_present(serial, BB_RENDER_SUBMIT, 0, 0, 0, 0);
    });
    if (diag_on) rt_after_commit(cmd, ^{
        diag_event("present-commit frame=%llu stage=frame observed=%.9f",
                   (unsigned long long)timing.frame, host_ticks() / 1e9);
    });
    if (diag_on && sign_diag_on && sign_diag_active()) sign_diag_finish_present(cmd);
#if NFS_GAME == NFS_GAME_MW
    if (show == HDR_DIRECT) {
        id<MTLTexture> spare=hdr_present_tex;
        hdr_present_tex=backbuffer_tex;
        bb_rt.tex=backbuffer_tex=spare;
        bb_rt.stale=1;
    } else if (show == 2) {
        // The presenter retains the finished resolve. Its previous texture
        // becomes the next resolve target, in command-queue order.
        id<MTLTexture> spare = present_tex;
        present_tex = backbuffer_tex;
        bb_rt.tex = backbuffer_tex = spare;
        bb_rt.stale = 1;
    }
#endif
    if (show) present_show(timing);
    cmd = nil;
    render_float_scene_present_end();
    hdr_output_frame_boundary();             // latch display state for the next complete frame
    uint64_t fence = serial - 1;
#if NFS_GAME == NFS_GAME_MW
    // With the foliage depth batch, recording and GPU work can take about the same time. Let the
    // recorder start the next frame while the previous one completes, before the GPU runs out of work.
    // There are three upload buffers, so the recorder must still wait for the one it will reuse.
    if (fence && batched) --fence;
#endif
    uint64_t w0 = host_ticks();
    // Advance the frame before releasing the GIL. If another guest thread starts drawing during the wait,
    // the first allocation from the next upload buffer checks its previous frame's fence.
    ++frame_serial;
    ring_idx = (ring_idx + 1) % UPLOAD_RING_COUNT;
    ring_off = 0;
    gil_release();
#if NFS_GAME == NFS_GAME_PRIVATE
    render_wait_uploads(fence);
#else
    wait_serial(fence);
#endif
    uint64_t woke = host_ticks();
    gil_acquire();
    uint64_t acquired = host_ticks();
    if (trace_fence && acquired - w0 > 10000000)
        diag_event("present-fence wait frame=%llu fence=%llu begin=%.9f wake=%.9f acquired=%.9f",
                   (unsigned long long)serial, (unsigned long long)fence, w0 / 1e9, woke / 1e9, acquired / 1e9);
    wait_ns += woke - w0;
    diag_idle_ns[IDLE_GPU] += woke - w0;
    diag_idle_ns[IDLE_GIL] += acquired - woke;
    if (diag_on) {
        static uint64_t since, max_wait, max_gil;
        if (!since) since = w0;
        if (woke - w0 > max_wait) max_wait = woke - w0;
        if (acquired - woke > max_gil) max_gil = acquired - woke;
        if (acquired - since >= 1000000000ull) {
            diag_event("gpu-gil t=%.3f wait_ms=%.3f gil_ms=%.3f unlocked=1", acquired / 1e9, max_wait / 1e6, max_gil / 1e6);
            since = acquired; max_wait = max_gil = 0;
        }
    }
    render_stats_log();
    query_stats_log();
    void rt_stats_log(void);
    rt_stats_log();                       // NFS_RENDER_THREAD latency (render_thread.m)
}

// Load-time half of gamma_blit: the library only; its pipeline follows the present texture's format.
void render_present_warm(void) {
    if (!gamma_library(NULL) && diag_on) diag_event("pipeline_prewarm: failed=gamma");
}
