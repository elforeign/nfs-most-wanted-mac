# RT1 scene capture

`NFS_RT1=1` enables diagnostic rigid draw capture and Metal BLAS/TLAS builds.
The default is Off. RT1 has no visible consumer. Local light shadows use the
separate streamed world and vehicle scenes.

Off returns before scene allocation, geometry reads, device capability checks,
native operations and diagnostic handlers. It adds no Metal commands or image
resources. On requires both the ray-tracing API and Apple GPU family 9 support.
Unsupported devices keep the existing raster renderer.

The successful base-draw boundary is shared by all four static/ring emissions.
Auxiliary material passes, query draws, SSAO/lamp/headlight replays, HUD and post
are excluded. Deferred or failed shaders never submit packets. The prepared
declaration is reused. Capture copies accepted position/index bytes and shader
constants before returning; replay never reads guest memory or live device state.

Admission starts with one bytecode-pinned rigid program per game: the MW world
t0 VS1.1 and the private WORLDREFLECT VS3. Both dot POSITION v0 with c0..c3.
These uploaded WVP columns are combined with the matching primary camera's
inverse row-vector VP. Raster half-pixel/Y corrections are not part of this
inverse. Affine, finite, nonsingular placements are required. The private camera
adapter and its binding manifest are separate; no temporal module is imported.
Only the primary view is captured; secondary split views and mirrors are absent.

BLAS contain packed float3 object-space positions and UInt32 triangle lists.
Source UInt16/UInt32 indices, signed bases, stream/element offsets and actual
indexed bounds are honored. Strips alternate winding; fans expand to lists;
repeated-index and zero-area triangles are removed. Points, lines, POSITIONT,
unsupported decoders and instanced D3D streams fail closed. Known skin/morph
declarations, material-tagged foliage/glass, alpha testing (including shader
texkill), blending and water are counted and skipped. Other programs increment
`unknown`; they are never inferred to be rigid.

The geometry key includes never-reused resource IDs, writable Lock/Unlock
generations, declaration/FVF, decoder, ranges and offsets. UP data are copied
and content-keyed, with byte comparison on cache hits. Opaque material repeats
of the same geometry/pose share one instance. Source Release evicts cache rows;
captured packets retain their snapshots. Reset and leaving racing clear the
scene. Unused geometry expires after 120 frames, with a 256 MiB cache admission
limit and 65,536-instance frame limit. Capacity rejections are counted.

New geometry builds BLAS; rigid motion changes only instance descriptors. TLAS
are rebuilt each frame. There is no deformation refit. AS/build/refit scratch
sizes are queried. Separate instance/TLAS/scratch storage is used for overlapping
frames. BLAS residency is declared explicitly. The native callback runs after
the frame encoder ends and before diagnostic presentation, in both direct and
recorded command paths; its resources survive GPU completion.

This is an incomplete camera-visible scene. Cached offscreen geometry is not
automatically placed in the TLAS. Complete city casters, deformation, secondary
views and any visible lighting use remain future work.

With full diagnostics enabled, `rt1.log` records per-frame capture CPU time,
cold BLAS/warm geometry counts, AS GPU ticks/time, queried memory, live retained
geometry/BLAS/frame storage and cumulative skip counts. Live frame bytes include
instances, TLAS and scratch from overlapping frames. A timestamp-counter sample
buffer is allocated only for diagnostic AS frames. GPU ticks are calibrated
against monotonic host nanoseconds across frames; `as_gpu_ms=-1` means no valid
calibration/sample yet. Cold raw ticks can be converted using the subsequent
calibration. Zero-instance frames encode no AS operation and still report skips.

`rt_scene_test.py/.m` exercise production capture/packing, both adapters and real
Metal BLAS/TLAS. Actual 16 by 16 GPU results: initial 4 by 4 occluder, 16 hits and
0/256 wrong bits; second frame after captured constants move it away, 0/256 wrong
bits. Freezing the old transform produces 16/256 wrong bits. All four combinations
of game and direct/recorded path agree. Each case builds one BLAS and two TLAS;
source clearing, Release and reset before recorded replay preserve the result.
The retained geometry is released after completion. Both Off fixtures execute
4,000 API calls with zero scene allocations/encodes. Detailed output is saved in
`.metal-cache/rt-scene-proof.txt`. The suite discovers this test automatically.

## Asset-backed world scene

`NFS_RT_WORLD=1` enables the static world scene. When unset, it follows the
local and sun ray-traced shadow switches and supplies their static casters.
`NFS_RT1=1` collects the
separate raster parity capture. On a supported Metal device, the static
catalog starts building as soon as the game opens a track archive.

The loader resolves the track index, stream and plain or compressed global
packs through the same path and overlay code as the game. The in-memory
catalog identity hashes the effective pack contents. It parses scenery
placement, model and hierarchy references, render vertex/index records and
texture metadata. It chooses the highest available authored model LOD in a
camera-independent order. Paired far-detail sections supply a fallback when
their full-detail section is absent. Tunnels, global scenery and nonresident
sections enter the same catalog.

Unchanging single-use placements share a section BLAS. Repeated models and
override-controlled placements use object-space BLAS instances. The scenery
load hooks and the later game's loaded-section list verify native identities.
The native override table supplies group activation and mirrored placements.
The game thread samples changes to override flags at most once per second
and submits the latest membership and mirror state to the loading queue.
TLAS construction and compaction run on that queue. The game thread
publishes the completed snapshot and uses the previous TLAS during the
batch interval and build. Decode, allocation, or native-binding failures
withhold readiness.

Opaque geometry uses Metal's opaque path. Cut-outs carry the diffuse alpha
channel, U/V address modes and the authored PC alpha-test state. The Metal
intersection function evaluates the comparison at barycentric UV using the
level-zero linear sample. Source-alpha transmission surfaces, including
building glass, keep their hittable surfaces and opacity data. Most Wanted's
race barriers (`XO_TrackBarrier*`) stay out of the scene: they cast no shadow
in the original renderer, and their stripe alpha left stepped dark bands on
the walls the headlights reach behind them. The original
mesh is retained for authored 3D foliage. A single vertical billboard-only
foliage draw can receive a perpendicular copy using the shipped dimensions
and UVs. The crossed silhouette approximates a view-facing card.

Build inputs and scratch are released after compaction. One scratch buffer is
reused across BLAS batches. Logs give staging input peak, queried compacted
and uncompacted AS sizes, retained opacity bytes, scratch and previous-map
overlap. Raster frames reusing the static TLAS encode zero AS work. The world
log reports render-thread collection time and separately reports background
preparation, Metal encoding and GPU time for cold or changed generations.

With diagnostics, each completed generation writes a stable caster census
and the matching native activation bytes. The generation number on each
frame joins it to those files. Each census row contains the section,
placement, submesh, material class, texture key and primitive count as
little-endian 32-bit values, followed by the 64-bit solid key. Pass the effective track root and the census to
`tools_snapshot/rt_world.py`; supply the effective global pair if it is
overridden. `NFS_RT_WORLD=probe:<section>:<placement>:<submesh>` checks the
specified authored caster with short rays. `omit:` with the same ID drops
that caster at admission and traces the same rays. `NFS_RT_WORLD=uncached`
rebuilds after every completed racing generation to expose the cost of losing
the cache. The offline fixture exercises the same Metal filter in direct and
recorded command paths, including the solid-to-miss fence control.

## Cars and moving scenery

`NFS_RT_VEHICLES=1` adds a dynamic TLAS during racing. When unset, it follows
the local and sun ray-traced shadow switches. The native world-model and vehicle
walkers supply the active car connections, part tables and moving scenery
before visibility tests. Each record carries the entity lifetime, model,
part, submesh and effective material. The scene uses the loaded base LOD
and live damage and hierarchy flags. An active list entry with no native
render model has no caster rows. A bound caster that cannot be decoded is
counted as unresolved.

Rigid geometry shares BLAS across entities. The model cache reuses decoded
draws while the native mesh rows, replacement assignments and buffers match.
The pose update refits the TLAS on the render queue. Membership, geometry or
material changes rebuild it.
An entity new to the scene builds at most 12 BLAS per frame and joins the
TLAS once all of its parts are built; entities already in the scene, the first
scene and a scene that would otherwise be empty build at once
(`rt-vehicles.log`, `blas_builds=`).
The scene also rebuilds after 120 consecutive refits. The plain worldbone
position programs use a per-instance GPU palette pass before BLAS and TLAS
updates. Carbon's PCA position programs also snapshot the three coefficient
arrays, including the native interpolation of quantized frames. Unsupported
deformation bindings are reported in the unresolved count. RT1 remains the
primary-view raster parity capture.

Replacement textures use the native model replacement table. Masked
materials retain UVs and the selected texture's level-zero alpha and wrap
modes. The MW tree depth shader retains pixels with sampled alpha at least
0.4 when the material uses the shader-only cutout. Hittable glass can carry
opacity data for transmission queries. The Metal fixture checks both paths
using a replacement that changes one ray from a hit into a miss.

Under diagnostics, `NFS_RT_VEHICLES=probe` writes `rt-vehicles.census`.
The `E` rows name eligible guest submeshes and the `A` rows come from the
submitted TLAS after GPU completion. The `P` rows record expected and actual
ownership of short ray hits, with the model name. `omit:car:0,prop:0` removes
one car and one prop from the scene while the census still expects them.
Ordinals start at zero within each eligible class. `NFS_RT_VEHICLES=rebuild`
forces a TLAS rebuild on every active frame for timings. The fixture covers
direct and recorded updates, spawn/despawn, frozen skin palettes and morph
coefficients, omission, and shared versus duplicated rigid geometry.
`NFS_RT_VEHICLES=compare` collects the same census as `probe` and interleaves
pose refits with full TLAS rebuilds for matched non-solo estimates.

## Solo timing

Run after play ends, with no concurrent builds or GPU tests. Require
`player_running.sh` exit 1 and solo ledger rows with zero other games at both
endpoints. For the existing MW matrix helper, run
`sh runtime/solo_matrix.sh -s 130 off:NFS_RT_WORLD=0 world:NFS_RT_WORLD=1`.
The following Bash recipe specifies warmups, three Off/On pairs and
separate diagnostic attribution runs. It has not been executed here.

```bash
root=$PWD
parent=$(cd .. && pwd)
out=$(mktemp -d /tmp/rt-scene-solo.XXXXXX)
layer=${RT_LAYER:-vehicles}
rt_settings() {
  if [ "$layer" = vehicles ]; then
    rt_args=(NFS_RT_WORLD=1 "NFS_RT_VEHICLES=$1")
  else
    rt_args=("NFS_RT_WORLD=$1")
  fi
}
mw_reg='FirstTime=0,VERSION=1,SIZE=132,g_CarEnvironmentMapEnable=3,g_CarEnvironmentMapUpdateData=1,g_RoadReflectionEnable=3,g_MotionBlurEnable=1,g_ParticleSystemEnable=1,g_WorldLodLevel=3,g_CarLodLevel=1,g_OverBrightEnable=1,g_FSAALevel=1,g_RainEnable=1,g_TextureFiltering=2,g_RacingResolution=4,g_PerformanceLevel=5,g_VSyncOn=0,g_ShadowDetail=2,g_VisualTreatment=1'
private_reg='FirstTime=0,g_PerformanceLevel=5,g_FSAALevel=1,g_CarEnvironmentMapEnable=3,g_RoadReflectionEnable=2,g_MotionBlurEnable=1,g_ParticleSystemEnable=1,g_WorldLodLevel=3,g_CarLodLevel=1,g_RainEnable=1,g_TextureFiltering=2,g_VisualTreatment=1,g_ShadowDetail=2,g_ShaderDetailLevel=3'
mw() {
  rt_settings "$2"
  NFS_SLOT=solo BOOT_BIN="$root/runtime/boot" \
  NFS_GAME="$parent/Need For Speed Most Wanted Black Edition" \
  sh runtime/run_guarded.sh 130 "$out/mw-$1-$2" "${rt_args[@]}" \
    RUN_GUARDED_NODIAG="$3" NFS_SIMHZ=120 NFS_DISPLAY_PIXELS=3840x2160 \
    NFS_FRAME_LIMIT=120 BOOT_RACE=15.1.1 BOOT_AUTODRIVE=1 \
    BOOT_RACE_COPS=1 BOOT_PURSUIT=2 BOOT_RACE_TRAFFIC=50 "BOOT_REG=$mw_reg"
}
private_race() {
  rt_settings "$2"
  carbon_start=(NFS_CARBON_SKIPFE=1 NFS_CARBON_SKIPFE_EVENT=qr.3.1:0:7 NFS_CARBON_SKIPFE_CAR=rx8)
  if [ "${RT_CARBON_NATIVE:-0}" = 1 ]; then
    carbon_start=(BOOT_SEED=carbon BOOT_BACKGROUND=0)
  fi
  NFS_SLOT=solo BOOT_BIN="$root/recomp/out/carbon/boot_carbon" \
  NFS_GAME="$parent/inputs/NFSC" \
  sh runtime/run_guarded.sh 200 "$out/private-$1-$2" "${rt_args[@]}" \
    RUN_GUARDED_NODIAG="$3" NFS_SIMHZ=120 NFS_FRAME_LIMIT=120 \
    NFS_CARBON_RES=3840x2160 "${carbon_start[@]}" \
    BOOT_AUTODRIVE=1 "BOOT_REG=$private_reg"
}
control=rebuild
[ "$layer" = vehicles ] || control=uncached
for game in mw private_race; do
  "$game" warm 0 1
  "$game" warm 1 1
  for pair in 1 2 3; do
    "$game" "pair$pair" 0 1
    "$game" "pair$pair" 1 1
  done
  "$game" attribution 0 0
  "$game" attribution 1 0
  "$game" rebuild "$control" 0
done
```

Verify actual 3840 by 2160 targets. The Carbon SkipFE event admits two racers.
Set `RT_CARBON_NATIVE=1` for the eight-racer gate. Start Quick Race from the
main menu in each seeded Carbon session and use the same car, grid and track.
Compare equal steady-state race windows, holding route, settings, thermal state and
cache state fixed. Report session `busy_p99` and `gpu_p99` separately, and derive
the share exceeding 8.333 ms from frame records rather than per-second averages.
Use `rt-world.log` for world attribution and `rt-vehicles.log` for dynamic
attribution and readiness gaps. The warmed CPU
target is an added p99 of 0.2 ms across collection, preparation and replay
encoding. The warmed GPU target is 0.5 ms of added AS work. Attribute cold
builds and activation transitions separately. For the cache control, compare
world generation counts and AS times against the unchanged-membership window.
The compacted and uncompressed size queries quantify the memory control.

## Most Wanted local light shadows

Most Wanted defaults to ray-traced night headlamp and street-lamp shadows on
Apple9 and later Metal devices that support ray tracing from render shaders.
With their switches unset, the static world scene, dynamic vehicle scene and
G-buffer follow this default. MW car lamp reflections also enable the G-buffer.
Street lamps use its rasterized normals and keep the existing lamp colours and
beam optics. Other Macs use raster
visibility. Set `NFS_RT_SHADOWS=off` and restart to restore raster visibility
on supported Macs. Explicit `NFS_RT_WORLD`, `NFS_RT_VEHICLES` and `NFS_GBUFFER`
values override their local-shadow defaults.

The beam uses its raster depth maps and the street lamps use their original
pools while the world or vehicle scene is unavailable. With both scenes
ready, the two beams trace blocker depth in light space. The material
shader widens the receiver-plane filter with the distance from the blocker
and an 18 × 11 cm headlamp aperture. Street lights are binned into screen
tiles using their projected spheres. At 3840 × 2160 the default lamp mask is 768 × 432.
Up to three lights contribute at a coarse pixel. Sources delivering
at least one fifth of the strongest light's irradiance trace two bounded
rays from a 48 cm disk. Weaker sources trace a single centre ray.
The centre ray also checks for occluders close to the bulb so displaced rays
cannot leak around them. A bulb derived from a scenery model skips its own
static placement in both queries. The lamp pass
filters the coarse irradiance, then reconstructs full-resolution light.
Both filters weight samples by receiver-plane distance and normal
agreement. Each source keeps its own visibility. Vehicle shadows on
upward-facing pavement receive a diffuse bounce of up to 9.5% of that
source's irradiance over the existing ambient light.

With `NFS_GBUFFER=1`, the lamp mask reprojects previous light using valid
surface motion. The previous depth and normal must agree. Only light
sources whose current rays disagree contribute to the history clamp.
This lets a moving car reveal the pavement immediately when the current
rays agree that it is lit. Camera cuts invalidate the history.

Both passes use current-frame car positions and the static scene's decoded
alpha coverage. Fully opaque acceleration structures use a triangle-only
query without an intersection function table. The capability gate also
requires ray tracing from a Metal render pass.

The world scene excludes the MW `SHD_` road and scenery shading overlays.
These surfaces sit slightly above the visible pavement and can create false
shadows if included in a light ray.

With a multisampled scene, the ray beam maps and the vehicle scene update
run before the primary sky draw, as the raster maps do. The sky and the
world then share one scene encoder. `BOOT_DIAG_BEAM_PROFILE=sky-original`,
or the held `beamskyorig` capture, restores generation after the sky, which
ends the scene encoder there and reloads its attachments.

Each ray beam map holds 512x384 rays over 90 by 30 degrees. Beyond 20 m the
lane lies within 2 degrees of the lamp, so the row count sets where the
receiver-plane test starts to read a concave road as shadow: about 54 m with
384 rows, 25 m with the earlier 96 (`rt_scene_test.py`).

With diagnostic held captures, `rtshadowoff` selects the depth-map beam and
original lamp pools, `rtshadowopen` skips all intersections, and
`rtshadownocar` or `rtshadownowall` skips the dynamic or static scene.
`rtlampnocar` and `rtlampnowall` also turn off the headlight beam so the
same controls isolate street-lamp visibility.

With `BOOT_DIAG_GPUPASS=1`, `gpupass.log` reports the left and right beam maps,
the batched street-lamp mask, its coarse filter, and its full-resolution
resolve. The `+gb` and `+gb32` suffixes mark forward encoders with the
original or compact G-buffer attachment. Compare matching forward encoders
with `NFS_GBUFFER=1` and `=0`,
with `NFS_LAMP_REFLECTIONS=off` in both runs, to estimate the sidecar cost.
Street lamps share one ray pass. The tile census in
`events.log` reports the number of lights and their screen coverage. World
generation builds and vehicle builds/refits have GPU timings in their own
logs. The world builds run on a separate queue and can overlap raster work.

### Directional ray shadows

`NFS_RT_SUN_SHADOWS=1` enables directional shadows and short-range
contact rays in the primary race view of both games. It defaults On in Most Wanted
(owner 12-05; `0`/`off` disables) and Off in Carbon, and enables
the static and vehicle ray scenes unless explicitly overridden. Most Wanted uses
the clock vector shared with its directional map. Once the ray path is ready it
retires the directional caster pass and the primary view's screen-space contact
pass. The ray mask excludes panorama terrain and Carbon's player-only track
barriers and reflection blockers. Carbon uses the live direct and ambient light to weight the visibility
and contact terms before local lamps and grading. Its receiver coverage requires
the packed forward surface buffer. Carbon's Neutral D65 preset includes a
directional moon term. Unsupported devices and split-screen views retain their
raster paths.

In Most Wanted a receiver that belongs to the vehicle scene (a vehicle triangle
at the visible surface, or vehicle glass between the surface and the eye) takes
the fixed light direction and the static casters only, with no contact term.
The history is reprojected in world space, so it cannot average a one-sample
term on a surface that moves. Vehicle glass alone carries instance mask bit
0x40 (`RT_VEHICLES_GLASS_MASK`); other vehicle parts carry 0xbf.
A vehicle receiver is traced even where its depth-derived normal faces away
from the light: it cannot hit itself, and the composite blends it into nearby
pixels that still face the light. The composite weights each grid cell by depth
and normal agreement; a pixel on a crease that agrees in normal with no cell
takes the cells at its depth instead of the open value.
The receiver normal is built from the clip-space step to each neighbouring
pixel, so it stays exact on near surfaces far from the world origin.
`BOOT_DIAG_LOOK_AB=rtsunraster,rtsunnobody` redraws a shot with the raster path
and with the receiver test disabled.

### Vehicle contact shadows (Most Wanted)

Vehicle contact shadows are On in the primary race view (owner 12-02);
`NFS_CAR_SHADOWS=off` disables them and requires a restart. When the directional ray path is
ready, or a ready street lamp or headlight ray path reaches a shadow strip,
three short rays sample the vehicle geometry above it. The resulting occlusion
replaces the retail decal alpha in proportion to the light's coverage. The
retail decal remains in other views and during ray-scene fallback. The garage
draws its underglow pool above the retail shadow.

`BOOT_DIAG_LOOK_AB=carshadowoff,carshadowon` redraws both settings at the same
pose. `carshadowflat` disables the contact term and `carshadownofade` keeps the
retail alpha. `carbloboff` removes only the retail car decal and
`carblobnorays` also removes vehicle casters from the ray lights.

The game draws each car's shadow strips before any car part, so strip pixels
under a car body would trace their rays and then be overwritten. The ray
strips are recorded and replayed after the opaque draws that follow them
(`car_shadow_defer.h`); those draws set stencil bit 0x80 and the replayed
strips skip marked samples, which keeps the game-order picture where a part
lies between the strip and the road. They are replayed before the first draw
that blends, uses the game's stencil, masks a colour channel or batches trees,
and before the encoder ends. `carshadowdirect` holds the game's order for a
same-pose comparison; with `BOOT_DIAG`, `events.log` has a
`car_shadow_defer: strips= covers=` line every 240th frame.

### Diffuse probe bounce

Set `NFS_RT_BOUNCE=1` with `NFS_RT_WORLD=1` and `NFS_RT_VEHICLES=1` for diffuse
bounce in the primary single-player view. It starts Off and uses the live clock,
street lamps and tunnel lamps. Metal ray tracing support and complete scene
generations are required. The optional G-buffer supplies depth-matched
diagnostic samples.

At Present the renderer refreshes up to 24 cells in a world-aligned 9 × 9 × 4
ring with 4 × 4 × 1.5 m spacing. Six short placement rays classify new probes.
Each updated cell traces 16 directions. When the set has four emitters or
fewer, it tests each contributing emitter against the world and vehicle
scenes. Larger sets use importance sampling. It stores diffuse radiance in six lobes
with directional blocker depths. The next frame blends the covered receivers
from their ambient or fixed car fill into the gathered light. Coverage uses the
corners on the visible side of the receiver, with further rejection for
occlusion and stale probes. A covered probe can contribute black. The grid
keeps the overlap as the car moves, refreshes the nearest cells first, and
rejects stale history after 350 ms. Both street-lamp profiles enter transport
in the shared night illuminance units. The first diffuse hit applies 1/π.
Carbon's car shaders carry the replacement through the RGB lighting input and
the separate luminance input for paint and vinyl.

`BOOT_DIAG_LOOK_AB=rtbounceoff` holds a scene with the forward replacement
bypassed. `rtbouncenolamp` mutes the nearest emitter in the probe update for
the run. `rtbounceproof` writes a GBF2 scene-luma capture on requested full-size
shots where a lamp pass can read the G-buffer for the forward colour and depth
attachments. Each pixel contains two packed surface words, raw depth and
pre-tone Rec.709 Y. Compare parked crops
with `runtime/rt_bounce_test.py --sill ON.gbf MUTED.gbf X Y WIDTH HEIGHT`.
Add `rtbounceflip` to mute the nearest lamp after the first GBF2 capture.
Space the remaining captures at least 350 ms apart to let the grid refresh,
and schedule visual Off/On shots at distinct simulation times from GBF2 shots.
The offline fixture checks the white box, sealed room and muted emitter through
the direct and recorded Metal command paths.
