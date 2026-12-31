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
camera-independent order. Most Wanted also includes world-space terrain
from paired sections because they can contain unique geometry. Carbon
uses the far-detail section when the full-detail section is absent.
Tunnels, global scenery and nonresident sections enter the same catalog.

Unchanging single-use placements share a section BLAS. Repeated models and
override-controlled placements use object-space BLAS instances. The scenery
load hooks and the later game's loaded-section list verify native identities.
The native override table supplies group activation and mirrored placements.
Most Wanted checks overrides at Present each frame when no build is pending.
Changed rows that affect membership or mirroring start a background TLAS
build and compaction. Rays keep using the previous generation until Present
publishes the replacement. That same Present checks the latest flags, so
changes during a build collapse into one follow-up snapshot. After a build
the next starts at least 0.25 s later, so a burst of hits costs at most four
(3-4 ms of GPU each). The later game
keeps its one-second sampling interval. Decode, allocation, or native-binding
failures withhold readiness.

Each bulb derived from a Most Wanted scenery mesh retains its section and
placement ordinal. The game's AssignOverrides copies the disabled bit into
that placement. While it is set, the street pool and car lighting list omit
the bulb and the flare renderer skips its glow. Clearing the bit restores
all three without reloading the section.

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

### Most Wanted override cost

In `rt-world.log`, `override` measures the render thread from snapshot check
through dispatch. Match its serial to `generation` for publication at the
end of that frame. The next frame uses the new shadow. `transition_ms`
measures background build time. In the old 3-new60 control, only generations with
zero GPU time built on the render thread (75 changes, median 4.829 ms,
maximum 8.054 ms, **FAIL**). The shared lampoff2-60 run measured 86 changes
(median 0.0309 ms, maximum 0.0517 ms, **PASS**). Check the midnight BMW replay with

```sh
../tools/.venv/bin/python -I - "$diag/rt-world.log" <<'PY'
import statistics, sys
rows = [dict(item.split("=", 1) for item in line.split()[1:] if "=" in item)
        for line in open(sys.argv[1]) if line.startswith(("generation ", "override "))]
times = [float(row["render_us"])/1000 if "render_us" in row else float(row["transition_ms"])
         for row in rows if "render_us" in row or row.get("gpu_ms") == "0.000"]
assert times, "no override measurements"
ok = max(times) < 0.3
print("PASS" if ok else "FAIL", len(times), "changes, median %.4f ms, max %.4f ms" %
      (statistics.median(times), max(times)))
sys.exit(int(not ok))
PY
```

## Most Wanted local light shadows

Most Wanted defaults to ray-traced night headlamp and street-lamp shadows on
Apple9 and later Metal devices that support ray tracing from render shaders.
With their switches unset, the static world scene, dynamic vehicle scene and
G-buffer follow this default. MW car lamp reflections also enable the G-buffer.
Street lamps use its rasterized normals and keep the existing lamp colours and
beam optics. Other Macs use raster
visibility. Set `NFS_RT_SHADOWS=off` and restart to restore raster visibility
on supported Macs. On macOS 15 and older both ray-traced shadow defaults are Off, because the
world acceleration build crashes the M4 graphics driver there; `NFS_RT_SHADOWS=1`,
`NFS_RT_SUN_SHADOWS=1` or the F10 rows turn them On. `BOOT_FAKE_MACOS_MAJOR=15` tests that default.
Explicit `NFS_RT_WORLD`, `NFS_RT_VEHICLES` and `NFS_GBUFFER`
values override their local-shadow defaults.

### Diffuse ray cost diagnostic

`BOOT_DIAG_RAYCOST=1 BOOT_DIAG_GPUPASS=1` measures a 1920×1080 compute
dispatch in the primary Most Wanted race view. Use the live day/night
clock, the ray scenes, and the G-buffer (`NFS_DAYNIGHT=1 NFS_GBUFFER=1`).
The switch defaults Off. The dispatch writes only diagnostic storage.

Each pixel sends one cosine-distributed ray up to 100 m. Valid depth
samples start from the visible surface using the G-buffer normal, with a
depth-derived normal where the surface record is missing. Sky pixels
start on the near plane and sample the upper hemisphere. At the nearest
hit the shader fetches average texture colour and the triangle normal,
then traces one sun or moon shadow ray up to 200 m. Vehicle triangle
normals use the source mesh and the current instance transform.

`gpupass.log` labels the trace as `ray cost trace`. The `rt-raycost` rows
in `events.log` give raw trace nanoseconds, the number of primary and shadow
rays, and the hit counts with simulation time and car position. Divide
trace nanoseconds by primary plus shadow rays and divide hits by primary
rays. The hit-count reduction runs in a separate encoder. Use
`BOOT_DIAG_RAYCOST=cars` for the cars-only control, where the probe omits
the static scene and moving scenery. Use guarded solo runs for timing.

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

Headlight rays use the directional shadow mask even when sun shadows are
off. In Most Wanted, distant scenery (`PAN_`, `Panorama_`) and reflection
meshes (`RFL_`) stay in the full scene but do not block these rays. At the
Downtown crossing on race 21.1.1, the reflection wall intersected the beam
across the open road. The nearer concrete pillars still cast shadows.

The receiver plane normally moves 2.5 cm toward the lamp for the depth
comparison. On a slope, the extended plane can pass within 2.5 cm of the
lamp. In that case each tap compares its blocker depth directly with the
receiver depth. This preserves a nearer crest without rejecting every tap
when the offset plane reaches the lamp. The ray origin and range are unchanged.

The GPU fixture in `rt_scene_test.m` measures transmission to the road
10 m ahead beside a wall. Including reflection and panorama geometry gave
0.000. Filtering it gives 1.000, with 0.000 through the wall. In
`headlights_test.m`, a grazing receiver 12 m away was dark in 16,384 of
16,384 samples per lamp. The direct comparison leaves zero dark samples
and zero leaks to the receiver at 40 m behind the wall.

Five dry midnight drives at 3840 × 2160, full detail, traffic 50 and
30 Hz lockstep compared both filters and a no-shadow control at the same
road fragments. The temporary capture averaged the player beam's added
luma in 100 one-metre cells 6–26 m ahead and 5 m across. Empty cells
counted as zero. From simulation second 13.35 to the end of each capture,
a frame counted if luma fell below half its peak in the preceding 0.1 s.
The open-road column excludes windows where the corrected maps' central
rays hit a vehicle or non-terrain solid within 26 m.

| Race | Frames | All drops, old → new | Open road, old → new | Hidden panorama or reflection shadow, old → new |
| --- | ---: | ---: | ---: | ---: |
| 21.1.1 | 4,071 | 78 → 50 | 49 → 32 | 17 → 0 |
| 16.2.1 | 1,967 | 82 → 72 | 50 → 40 | 10 → 0 |
| 15.1.1 | 2,748 | 99 → 99 | 81 → 80 | 0 → 0 |
| 12.2.1 | 2,274 | 133 → 133 | 90 → 90 | 0 → 0 |
| 10.2.1 | 2,581 | 99 → 98 | 47 → 46 | 0 → 0 |

Of the 288 remaining open-road drops, 282 also occurred without shadows.
Three were on the grass beside the Highlands road with only 4–24 cells
of pavement. Two straddled the raised campus median, with pavement only
in the outer columns. One during a pitch change retained 92% of unshadowed
light. At the Downtown crossing, all 100 cells received both beams for
15 consecutive frames. At 1,144,723 samples where both visibility values
were unchanged, the maximum difference in added luma was 0/255. This
measurement precedes post-processing.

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

### Traffic beam shadows

Most Wanted reconstructs other cars’ light on visible surfaces in the lamp pass.
With an active ray scene, each view projects up to eight cones into a single
R16Float atlas. Each 160 × 96 strip stores forward metres to the nearest
world hit through the directional mask, including the same cutout test as the
player. This leaves Panorama_ and RFL_ proxies out. Moving cars and props
do not block these rays. Testing the vehicle scene as well would add up to
15,360 more intersections per cone, 122,880 per full view, before handling
self intersections. The player pair uses 393,216 rays before vehicle tests.

Ranking uses cone gain, distance to a point 11 m down the beam and a feather
at the view edge. Shadow strength eases to zero as a cone approaches the
first excluded score, and over the last 12 m before 60 m from the camera.
Four depth comparisons blend across the silhouette. Coverage eases from
20% to 80% so a lone grazing tap cannot dim the entire footprint. The sample footprint
moves up 1.2 rows to keep grazing pavement lit. The first 16 cm behind the
surface remain lit, with full occlusion at 45 cm. The mirror uses its own
ranking and projection. Disabled ray shadows or an unavailable scene retain
the unshadowed traffic pass.

With BOOT_DIAG_TRAFFIC_BEAMS=1, held wallold and wallnew draws use the same
poses and gains. BOOT_DIAG_LOOK_AB=wallbase skips traffic maps for the whole
run. GPUPASS reports traffic depth separately for the main view and mirror.
The composite cost remains part of the lamp pass.

#### Midnight traffic captures

The five 3840 × 2160 runs used the full graphics registry, particles off
for comparisons, traffic 50, autodrive, 30 Hz lockstep and the hood camera
after the start. Counts begin at sim 14 s. A row is one admitted beam in
one view in one frame with the nose within 60 m. The temporary diagnostic
sampled visible depth at 480 × 270 in the main view and 256 × 64 in the
mirror. It used surfaces within 20° of horizontal and 0.12–1.6 m below
the beam axis as a road proxy, excluding car pixels where material data
was available. Curbs, grass and some other surfaces can pass this test.
Each sample compares the isolated traffic contribution before post effects,
including the contact term and shoulder, with and without the map on the
same frame. The cutoff is strictly above 10/255.

A reference ray ends 45 cm short of the sample raised 4.5 cm. The wider
obstruction count requires this ray and three more to hit, one 18 cm higher
and two 7.5 cm higher and 24 cm either side. This tests the interior of a
shadow. It cannot identify mesh categories. Narrow posts and soft edges
can affect the single-ray count. Each column counts a beam once if any
qualifying sample exceeds the cutoff. The last column counts individual
samples behind wider obstructions.

| Race | Beam-frames | Lit | Single ray, old → new | Wider obstruction, old → new | Samples, old → new |
| --- | ---: | ---: | ---: | ---: | ---: |
| 21.1.1 | 3,393 | 1,847 | 207 → 109 | 132 → 11 | 2,873 → 180 |
| 16.2.1 | 9,778 | 5,393 | 427 → 302 | 162 → 24 | 303,015 → 411 |
| 15.1.1 | 2,434 | 1,254 | 167 → 139 | 37 → 2 | 1,738 → 2 |
| 12.2.1 | 5,065 | 2,797 | 215 → 130 | 46 → 5 | 248 → 7 |
| 10.2.1 | 4,339 | 2,705 | 245 → 200 | 19 → 2 | 61 → 2 |
| Total | 25,009 | 13,996 | 1,261 → 880 | 396 → 44 | 307,935 → 602 |

Wider obstructions in the main view went from 365 to 35 and in the mirror
from 31 to 9. Of the 44 remaining, 17 were in the 48–60 m fade.
For open road, all four rays had to miss at every lit sample. Matching the
connection index to the main log by WorldID and checking range within 1 m
gave 8,765 four-frame windows. The sum of light across the samples fell
below half its peak over the previous 0.1 s in 772 windows in each version,
with no added drops. The first filter had one added crossing in 7,934
windows on separate drives. Among the 56 final windows with unshadowed
sums steady within 1%, the largest mean loss was 0.087/255. Two samples
of 261 in frame 3349 on 10.2.1 lost more than 1/255, at most 19.34/255.
A steady sum does not guarantee a stationary camera or identical coverage.

The [main view](../../run_shots/mw-traffic-main.jpg) and
[mirror](../../run_shots/mw-traffic-mirror.jpg) pairs use controlled cones
in held game frames to put the same light behind the obstruction. These
temporary fixtures placed two full-strength emitters 9 and 13 m to one
side, 9 and 24 m ahead, 55 cm below the camera, pointing across the road.
Only normal traffic contributes to the counts above. The original dusk
collision did not replay at the same time.

### Ray-traced quality mode

`NFS_RT_QUALITY=1` (or `on`) selects diffuse probe bounce in both games,
wet-road ray reflections in Most Wanted, and directional and contact ray
shadows in Carbon. The mode defaults to Off and requires a restart. Most
Wanted ships with ray shadows enabled on supported hardware.
The quality mode caps the road trace grid at 1280×720 while preserving the
planar capture and output resolutions. Carbon keeps raster shadows through
the first vehicle scene's acceleration builds, at up to 12 new parts per frame.
Use `NFS_RT_ROAD_REFLECTIONS=0`, `NFS_RT_SUN_SHADOWS=0`, or `NFS_RT_BOUNCE=0`
to override members. A saved Bounce light choice of Off or Screen in Most
Wanted, or Off in Carbon, overrides the probe-bounce default. Player paint
reflections have a separate opt-in switch.
The effects require supported hardware and ready scenes in the primary race view.
For a dry Most Wanted test, `NFS_TEST_RAIN=dry` selects the game's exact zero
rain path and lets road wetness decay to zero.

### Most Wanted player paint reflections

`NFS_RT_PAINT_REFLECTIONS=1` enables reflection parallax on the local player's
opaque body paint in the primary single-player race view with the X360 paint shader
and shadowed car techniques. The paint shader traces
from the paint surface into the static world and samples the existing cube at
the hit's projection. A second ray from the stored cube-face camera must see
the same instance at the same distance within 15 cm. Misses and uncertain hits
retain the original cube sample. The correction fades near face boundaries and
is limited to 0.125 per RGB channel before the paint material weight. The draw's
queued light material and diffuse texture identify eligible body paint.
`BOOT_DIAG_LOOK_AB=rtpaintoff,rtpaintmask` captures a held native-cube redraw
and highlights paint samples whose computed RGB correction exceeds half an
8-bit step before the paint material weight.

### Path tracing

`NFS_PATH_TRACE=1` or `on` enables the experimental 4K SDR mode in the primary
single-player race view of Most Wanted and Carbon. Disable MSAA. The mode
defaults to Off and requires a restart, macOS 26, Metal ray tracing, and the
MetalFX temporal denoised scaler. The games use raster rendering while the ray
scenes load or when the view or output is unsupported.

The ray grid uses 1920×1080 samples from depth, diffuse colour, normals and
motion. Most Wanted renders the primary raster at that size. Carbon samples
the 4K primary raster and supplies the reconstructed scene to its native post
chain. Each pixel samples the clock light and the nearest facing street lamp,
then traces two diffuse paths against world and vehicle
geometry. Hits interpolate the triangles' UVs and sample their diffuse textures
through Metal argument buffers. The renderer lifts baked shadows on prelit
materials and takes local emission from the streamed street flares and auxiliary
lights. In Most Wanted, an additional ray reflects the scene in paint, glass
and wet roads using a roughness and Fresnel response for each class. Glass
keeps its own depth in the surface record and traces transmitted light through
the pane. Carbon keeps the forward vehicle colour because its primary car
diffuse maps omit body paint.
Opaque fragments whose primary shader exposes no diffuse sample keep their
forward colour and receive shadow-tested street lights through the forward
receiver response. Their geometry still participates in shadow, bounce and
reflection rays from other pixels.

MetalFX denoises and reconstructs indirect lighting at 3840×2160. The
compositor blends in history where motion reprojection agrees with the previous
depth, normal and colour. It adds direct light before the existing post and HUD
passes.

With `BOOT_DIAG`, `BOOT_DIAG_PT_HOLD=<sim second>` holds the race for matched
captures. The diagnostic output names the Off, denoised and 256-sample reference
frames in one run at the same pose and exposure.
The score uses a fresh live frame 96 frames after the reference stops
accumulating.
The error check compares 4K Rec. 709 luminance before post and HUD, using RMS
error relative to the reference RMS luminance. The bypass bilinearly resizes the
current frame's two raw paths and uses the same reference.

`BOOT_DIAG_PT_CONTROL=pt2` selects the average-colour diffuse estimator for
matched captures. `hits` dumps the live held frame's primary car and glossy hit
IDs. `omit-cars` dumps the same record with vehicle geometry omitted from glossy
rays. Compare the two files with `runtime/rt_path_hits.py`.
`lighting` exports the live held frame's separate lighting terms to
`pt4_lighting_<frame>.bin`. The file starts with four little-endian uint32s
(magic `0x34305450`, width, height, frame), followed by seven RGBA half-float
records per pixel in row-major order. In order, the records hold albedo and
path material, primary raster RGB and surface class, world normal and height,
sun contribution and trace validity, lamp contribution and wetness, emission,
and accumulated indirect RGB and history length.
`runtime/rt_path_stills.py noon|lamp <frame.png>` checks the 4K Rosewood proof
crops.

### Directional ray shadows

`NFS_RT_SUN_SHADOWS=1` enables directional shadows and short-range
contact rays in the primary race view of both games. It defaults On in Most Wanted
(owner 12-05; `0`/`off` disables; Off by default on macOS 15 and older) and Off in Carbon, and enables
the static and vehicle ray scenes unless explicitly overridden. Most Wanted uses
the clock vector shared with its directional map. Once the ray path is ready it
retires the directional caster pass and the primary view's screen-space contact
pass. The ray mask excludes panorama terrain and Carbon's player-only track
barriers and reflection blockers. Carbon uses the live direct and ambient light to weight the visibility
and contact terms before local lamps and grading. Its receiver coverage requires
the packed forward surface buffer. Carbon's Neutral D65 preset includes a
directional moon term. Unsupported devices and split-screen views retain their
raster paths.

Most Wanted's casting wheels take the pose the game draws (`car_wheel_pose.h`): tyre
radius and width, drawn track, side turn and camber on top of the connection's
matrices, whose track reads zero once the game has drawn the car.

The composite scales only the diffuse share of a pixel, so the forward road and
normal-map shaders take the shadow out of their own sun glint: they read the last
frame's mask (`rt_sun_last_mask`), static casters reprojected and vehicle casters
at the same pixel (`road_glint.h`). `NFS_ROAD_GLINT=original` turns this and the
road's per-pixel eye direction off.

In Most Wanted a receiver that belongs to the vehicle scene (a vehicle triangle
at the visible surface, or vehicle glass between the surface and the eye) takes
fixed light directions and the static casters only, with no contact term. Five rays span the same disk the road's
jittered ray covers over time, nine where the five disagree, so a leaf edge is soft on the paint without history (one ray shows the leaf card's texels).
([before and after](../../run_shots/tree_shadow_grain.jpg), forest race 15.1.1 at noon).
Most Wanted reprojects only static caster visibility. Moving casters use the
current frame's directional and contact tests, which prevents a vehicle's
previous poses from leaving shadows on the road. The directional vehicle ray
uses four additional finite-sun rays, unless `NFS_CAR_GROUND_SHADOW=off`, when it passes within 4 metres of the
player centre up to 32 metres along the ray. The extra rays start at 0.32 metres of separation
from the body floor plane and blend to full weight by 0.85 metres. Those hits bypass the directional
filter and retain the central ray for forward glint. Elsewhere the nearest
hit distance projects a 0.53° sun onto the trace grid to size a 3×3 filter.
Contact uses a fixed direction per cell, averaged over the same neighbourhood.
Only the filtered copy combines vehicle and static visibility. The history
retains the static terms. The composite scales attenuation by the fraction
of non-sky depth samples at MSAA edges. This approximates coverage because
the treatment has already averaged the colours. Reconstruction divides
relative to the eye and accounts for the scene target's raster shift.
`NFS_TEST_RT_SUN_OLD_EDGES=1` restores the previous Most Wanted edges,
contact directions and reconstruction after restart. For held comparisons use
`BOOT_DIAG_LOOK_AB=rtsunoldedges,rtsunnewedges` with default edges enabled.
Vehicle glass alone carries instance mask bit
0x40 (`RT_VEHICLES_GLASS_MASK`), and other vehicle parts carry 0xbf.
A vehicle receiver is traced even where its depth-derived normal faces away
from the light: it cannot hit itself, and the composite blends it into nearby
pixels that still face the light. The composite weights each grid cell by depth
and normal agreement. A pixel on a crease that agrees in normal with no cell
takes the cells at its depth. Most Wanted traces on a 960×540 grid at 1080p
and 4K, checks each tap against the receiver plane, and uses the live direct
and ambient terms with the directional strength when compositing the result.
With the Most Wanted clock active, daylight shadow strength is 0.90 above
11.5 degrees and fades with light height to zero at the horizon. The lamp
fade still applies at dusk and dawn. Moonlight retains its 0.72 cap before
the lamp fade and uses the same horizon fade. With the clock off, the game
controls shadow strength up to 0.72.
Cloud (game value 0..1) softens it: a quarter is left under full overcast; night is unchanged.
Both games reconstruct alpha-tested foliage visibility from nearby trace cells
with matching receiver depth and normals. A caster is foliage when its draw is alpha tested and its model is a tree (`XT_`) or, in
Most Wanted, uses the tree effect: the redwoods draw their leaves with the plain world effect. The foliage filter excludes opaque
blockers and vehicle shadows. The filter runs at trace resolution
before the full-resolution composite. For diagnostics, `rtsunleafraw` uses the
raw grid for a held redraw and `rtsunleafbase` uses it for the full run.
The receiver normal is built from the clip-space step to each neighbouring
pixel, so it stays exact on near surfaces far from the world origin.
`BOOT_DIAG_LOOK_AB=rtsunraster,rtsunnobody` redraws a shot with the raster path
and with the receiver test disabled.
The Rosewood motion regression uses `runtime/rt_sun_test.py` against
lossless diagnostic frames. Its `--capture-settings` output supplies the
guarded-run arguments. The original build shows two bands at both poses
against one in each held, cars-only redraw.
`NFS_TEST_RT_SUN_BASELINE=1` restores the original Most Wanted ray-sun pass
for guarded timing comparisons.

#### Stadium freeway bend

**Proven.** Most Wanted loads both 902 and 942. The former supplies the
pavement and the latter supplies the concrete above and beside it.
The world loader treated 942 as a replacement to discard whenever 902
was available. Across Rockport the rule excluded 12,254 draws of
world-space terrain (`TRN_` with flag `0x200`).
The original Metal census covered 118,442 of 130,696 draws. The revised
one covers all 130,696, with zero extra or unresolved draws. Static BLAS
storage went from 165,047,376 to 193,690,384 bytes. This affects every
consumer of the shared world scene. Carbon retains its section rule.

[Before and after at three crossings](../../run_shots/underpass-sun.jpg).
Race 15.2.1 at 58.90 s, owner graphics at 3840×2160, 2× MSAA, shadows 2,
road reflections and world detail 3, particles on, no opponents, dry
autodrive, 60 Hz lockstep. For each pixel in the [rain study](daynight.md)
patch, reconstruct its world point from held AOZ2 depth and the inverse
view-projection matrix. Use all rows and columns, forward 8 ± 0.8 m,
right 2.5 ± 1.25 m, height below 1 m, absolute vertical slope below 0.3.
The following table groups pixels with the same hit result. Distances
are metres to the first visible static triangle along the clock vector.
The two GPU counts are pixels whose 4×4 trace cell hit a static caster.
Display values are median Rec.709 Y in codes out of 255. The last
column shows the after capture with ray shadows disabled.

| Hour | Direction to sun (world XYZ) | Traced hits / 39,470 | First hit | GPU before → after | Display before → after | Raster | Rays open |
|---|---|---:|---:|---:|---:|---:|---:|
| 09:00 | +0.747116, −0.238207, +0.620545 | 39,470 | 6.77–20.09 | 0 → 39,470 | 35.28 → 18.14 | 10.07 | 35.21 |
| 12:00 | +0.066144, −0.474841, +0.877583 | 39,470 | 16.33–16.42 | 0 → 39,470 | 48.99 → 21.36 | 8.86 | 48.99 |
| 14:00 | −0.437936, −0.480207, +0.760009 | 39,470 | 18.85–18.96 | 0 → 39,470 | 43.78 → 20.28 | 8.14 | 43.78 |
| 17:00 | −0.939569, −0.256163, +0.227135 | 39,470 | 20.50–24.00 | 0 → 39,470 | 11.00 → 11.00 | 13.42 | 16.21 |

A temporary probe exported the world triangles before material filtering.
The independent two-sided trace omitted reflection and panorama proxies,
baked shadow overlays and race markers. The only discarded companion
section with bounds intersecting the segments to the first hits was 942.
We decoded its indexed LOD A triangles directly from the track. The blockers
are opaque. At 09:00, 37,994 rays hit placement 24 draw 4 and 1,476
hit 24/5. At noon all hit 24/5. At 14:00, 35,830 hit 20/3 and 3,640 hit
24/5. At 17:00 all hit 20/3. At 14:00 the corrected GPU reports
942:20:3 at 18.875 m for pixel (2306,1426). The deck lies well inside
the 2.5 cm to 220 m ray interval after the 3.5 cm normal offset.
At 17:00 the vehicle-only redraw also gives 11.00 and the corrected
world-only redraw gives 11.07. The car had hidden the missing world shadow.

The held raster path uses the same direction and scales both lighting
terms. With rays ready the game retires that caster pass. The road shader
reads the previous ray mask for glint. The current composite estimates
the direct share with a scene-wide 0.27 ambient multiplier and retains
fill. The road's actual baked multiplier here is 0.034. The two paths
therefore need not give equal brightness even when both see the deck.
No lighting coefficients changed.

**Scope check.** A first pass admitting every companion prop also
introduced a redwood shadow at 25 s on 15.1.1 (646:5:0, 8,487 of 9,146
samples). Restricting the change to world-space terrain keeps alternate
trees out. The rerun gained zero shadows in the same 9,146 samples.
The Metal test checks both that exclusion and the three
stadium casters. With the original filter it fails at 942:20:3.

For route counts use the same patch on alternate rows and columns,
except Downtown uses the ten [crossing midpoints](underpass-daylight.csv).
A temporary held control excluded the added instances by ray mask,
keeping the same camera and scene. Count clear-to-blocked static rays
at the trace cell serving each sample, before vehicle shadows and
filtering. Across six routes, 5 of 37 sampled patches gained blockers
(21,507 of 229,863 samples).

| Race | Simulation seconds | Patches with new blockers | Newly blocked / sampled |
|---|---|---:|---:|
| Stadium 15.2.1 | 58.90, 59.90 | 1/2 | 9,866 / 18,903 |
| Downtown 21.1.1 | 26.85 through 78.20, as linked | 2/10 | 160 / 2,005 |
| Coast 10.3.1 | 10.50, 20, 25, 30, 35, 40, 44, 48, 52 | 1/9 | 10,418 / 77,421 |
| Rosewood 15.1.1 | 12, 18, 25, 32, 39 | 0/5 | 0 / 45,748 |
| Highlander 10.2.1 | 12, 14, 18, 25, 32, 39 | 1/6 | 1,063 / 52,732 |
| Fire hall route 8.1.1 | 12, 18, 25, 32, 39 | 0/5 | 0 / 33,054 |

The new blockers at 14:00 include the coast tunnel at 25 s and a
chain-link fence on Highlander at 32 s. Downtown gained 159 samples at
26.85 s and one at 77.40 s. The open-road check used every pixel in
the same near patch beyond the stadium (59.90 s), on the coast (35 s)
and in Rosewood (12 s). Both masks were clear throughout all three
patches (36,141 + 33,696 + 39,265 pixels).

**Limits.** The 14:00 and 17:00 bend captures, Downtown and coast
used the first pass. Independent triangle tests confirmed that the
changed road rays hit terrain retained by the final filter. The two
Downtown before views use the held exclusion, so other scene consumers
and previous-frame glint can differ from a full baseline launch.
The bend before view is the original build. The 09:00 and noon bend
runs, Rosewood, Highlander and the fire hall route used the final filter.
The temporary capture code is absent from the shipping path.

### Vehicle contact shadows (Most Wanted)

Vehicle contact shadows are On in the primary race view (owner 12-02);
`NFS_CAR_SHADOWS=off` disables them and requires a restart. With the directional ray path ready,
the visible surface under the player receives a soft footprint using the
rendered body transform and the same model bounds as the retail shadow.
Clearance from the lower face broadens its edge and fades the core between
0.12 and 1.15 metres. Above the road the car also blocks diffuse sky
light, approximated by a disk of equal area. This broader term fades with
height and remains at the horizon when the clock gives zero direct light.
The visible surface includes raised kerbs and roads that clip the game's strips. The trace grid stores current
vehicle visibility and contact in RG8 outside the static history. Following
headlights pass through the outer 20% of contact strength and fade to near zero at the core. Between 3.25 and
4 metres from the player the original strips fade back in. On those
strips three short vehicle rays control decal opacity. When only local ray
lights are ready their coverage sets the blend with the retail shadow.
The retail decal remains in other views and during ray-scene fallback. The garage
draws its underglow pool above the retail shadow.

The primary ray view also darkens the visible road just outside the
sill and bumper. It holds at every hour and
darkens the sky's share of the road's light only: 0.28 of open road beside the
car under the moon and in a wall's shade by day alike, while direct sun keeps
its own ray. Until 12-24 it ran only at low sun; since the strips step aside
near the player, cars had no visible contact at midnight or in noon shade
(1.00). `BOOT_DIAG_LOOK_AB=contactlow` is that version
([pictures](../../run_shots/car_contact_hours.jpg): old strips, low sun only,
now). The existing direct ray still
tests both buildings and cars. Its penumbra grows with blocker distance.
Sky contact uses the ambient share of the forward lighting, so it survives
zero directional strength and does not need a strip on the receiver.

When the vehicle up vector drops below 0.96 vertically, contact blends
from the floor to the nearest part of the model bounds. The blend completes
at 0.80. The bounds taper toward the roof to approximate a cabin. Each road
sample uses its own separation from the body, including on the side or roof.
Contact fades between 0.04 and 0.95 m vertically and twice as fast
horizontally beyond the silhouette. The weight falls from 0.85 at the
sill to 0.60 at the roof. This controls player and low-sun contact, attenuates
the mesh-tested strips and reduces diffuse ray reach over the lifted side.
The directional shadow still comes from the mesh. For solo timing,
`BOOT_DIAG_LOOK_AB=rollbaseline` compiles out the tilt calculations for
the entire run. Compare with a separate default run.

The player and up to 31 other live car connections within 72 m share the
same model bounds, including rivals, traffic and police. A 10 m grid selects
nearby bounds for each receiver. The strongest footprint wins where they
overlap. Contact fades with clearance and between 52 and 70 m of view depth.
`NFS_DUSK_GROUND=off` at launch restores the previous low-sun picture.
`BOOT_DIAG_LOOK_AB=duskold,dusknew` compares it with the default on a held
frame. Raster-only views keep the game's projected shadow and strips.

This is on by default. `NFS_CAR_GROUND_SHADOW=off` keeps the previous point sun, strip contact
and unattenuated traffic beams. 4K solo pairs on 2026-12-22: midnight 15.56 to 15.75 ms GPU, noon 6.00 to 6.00. Use
`BOOT_DIAG_LOOK_AB=cargroundold,cargroundnew` for held comparisons.
With `BOOT_DIAG_GPUPASS=1`, `carbenchold,carbenchnew,carbenchnew,carbenchold`
holds each arm for 24 redraws and records command times in `tree_gpu.tsv`.
Both arms share the RG8 attachment.

`BOOT_DIAG_LOOK_AB=carshadowoff,carshadowon` redraws both settings at the same
pose. `carshadowflat` disables the contact term and `carshadownofade` keeps the
retail alpha. `carbloboff` removes only the retail car decal and
`carblobnorays` also removes vehicle casters from the ray lights.

The Metal test in `rt_sun_test.m` measures **rival sky contact alone** on
a flat road at the horizon, with no mesh or strip. Darkness is 255 minus
the rendered channel value. Lift is clearance of the lowest corner of
the 4 × 1.8 × 1.25 m bounds. The probes lie 0.2 m in from each lateral
edge of the lower face, projected onto the road. At 90° those projections
coincide, so the probes use the side panel centre and a point 0.55 m
beyond the floor. At 0° and 180° both probes are level. Small differences
between matching edges come from the trace grid.

| Roll | Lift (m) | Low old | Low new | High old | High new |
|---:|---:|---:|---:|---:|---:|
| 0° | 0.0 | 155 | 155 | 160 | 160 |
| 0° | 0.3 | 153 | 153 | 157 | 157 |
| 0° | 1.0 | 50 | 50 | 51 | 51 |
| 45° | 0.0 | 138 | 150 | 95 | 0 |
| 45° | 0.3 | 93 | 102 | 54 | 0 |
| 45° | 1.0 | 12 | 0 | 0 | 0 |
| 90° | 0.0 | 0 | 154 | 102 | 0 |
| 90° | 0.3 | 0 | 122 | 54 | 0 |
| 90° | 1.0 | 0 | 0 | 0 | 0 |
| 135° | 0.0 | 0 | 106 | 0 | 0 |
| 135° | 0.3 | 0 | 64 | 0 | 0 |
| 135° | 1.0 | 0 | 0 | 0 | 0 |
| 180° | 0.0 | 0 | 110 | 0 | 110 |
| 180° | 0.3 | 0 | 88 | 0 | 88 |
| 180° | 1.0 | 0 | 0 | 0 | 0 |

                
                                                                          
                                                                           
                                                                       
                                                                        
                                                                            
                                                           
                 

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

#### Low-sun measurements

Dry 10.3.1, 3840×2160, red BMW M3 GTR and one rival. Each cell gives
**under / 2 m to the side**, previous → enabled, in 8-bit luma. Lower
is darker. The two sites are the waterfront by the Ocean Hills sign
(race +6.00 s) and the open gap before the tunnel (+14.94 s), where the
sun is in view between the crossbeams. The latter has striped shade.
The samples follow the projected rear edge, half a metre wide, with a
lateral reference on the player's left and the rival's right. Road paint,
reflections and other shadows can affect the reference. Compare the same
patch across each pair. These are held clock samples with the same weather
and camera per pair, not exposure-settled drives at each hour. The second
group from 18:30 uses the next pose 0.05 s later.

| Hour | Waterfront player | Waterfront rival | Approach player | Approach rival |
|---|---|---|---|---|
| 16:00 | 51/41 → 39/41 | 48/66 → 39/63 | 60/65 → 45/62 | 59/136 → 57/135 |
| 16:30 | 46/37 → 30/37 | 47/56 → 35/51 | 56/59 → 36/61 | 58/144 → 55/142 |
| 17:00 | 42/33 → 26/33 | 42/50 → 31/46 | 52/54 → 32/54 | 57/146 → 55/144 |
| 17:30 | 50/38 → 27/38 | 45/71 → 29/63 | 75/63 → 41/63 | 59/145 → 55/141 |
| 18:00 | 57/43 → 30/43 | 41/80 → 22/72 | 85/74 → 45/74 | 59/130 → 54/128 |
| 18:30 | 38/29 → 23/30 | 41/59 → 29/55 | 49/58 → 29/58 | 99/119 → 95/117 |
| 19:00 | 39/29 → 21/29 | 32/71 → 17/66 | 61/57 → 31/57 | 81/97 → 71/94 |
| 19:30 | 24/18 → 13/18 | 20/42 → 12/39 | 33/31 → 17/31 | 45/56 → 38/54 |
| 20:00 | 22/16 → 13/16 | 19/39 → 12/36 | 30/28 → 16/28 | 39/49 → 33/48 |

At +6.00 s the 17:00 vertical component was 0.227, above the 0.20
threshold for full strength. Cloud was 0.396 and directional strength
0.633. World visibility on both sides of the player measured 1.00.
The old contact mask averaged 0.058 at the rear edge at +5.20 s even
though the player already blocked sky. The new mask averaged 0.355.
The old footprint faded almost entirely inside the bumper.

At sim 13.50 s, 380×30 rear road patches averaged 12.751 → 12.751 at
noon (8.1.1) and 18.714 → 18.810 at midnight (10.2.1, speed-reactive
chase camera). The low-sun weight was zero in both. These are patch
means. Individual pixels vary between redraws.

At 17:00 on 8.1.1, the rear contact mask averaged 20.08% over 1,201
consecutive frames (sim 50.804–60.806 s, 120 Hz). The largest adjacent
change was 20.231% → 19.382%, or 4.20% relative. The sample followed
visible receivers 8–24 cm behind the model bounds within 55 cm of the
centreline, reconstructed from the trace depth and inverse view projection.
The interval was selected for uninterrupted road coverage. A screen-space
box around the projected bumper also sampled bodywork during camera moves
and was not stable on the tunnel descent.

### Diffuse probe bounce

RT Quality enables diffuse probe bounce in the primary single-player view.
To enable it separately, set `NFS_RT_BOUNCE=1` with `NFS_RT_WORLD=1` and
`NFS_RT_VEHICLES=1`. Bounce uses the live clock, street lamps and tunnel lamps.
Metal ray tracing support and complete scene generations are required. The
optional G-buffer supplies depth-matched diagnostic samples.

At Present the renderer refreshes up to 24 cells in a world-aligned 9 × 9 × 4
ring with 4 × 4 × 1.5 m spacing. Six short placement rays classify new probes.
Each updated cell traces 16 directions. When the set has four emitters or
fewer, it tests each contributing emitter against the world and vehicle
scenes. Larger sets use importance sampling. It stores diffuse radiance in six lobes
with directional blocker depths. The next frame blends the covered receivers
from their ambient or fixed car fill into the gathered light. Most Wanted
world surfaces retain the forward ambient floor because probe rays model
local bounce and contribute zero when they miss the scene. Coverage uses the
corners on the visible side of the receiver, with further rejection for
occlusion and stale probes. A covered probe can contribute black. The grid
keeps the overlap as the car moves, refreshes the nearest cells first, and
rejects stale history after 350 ms. Both street-lamp profiles enter transport
in the shared night illuminance units. The first diffuse hit applies 1/π.
Carbon's car shaders carry the replacement through the RGB lighting input and
the separate luminance input for paint and vinyl.

`BOOT_DIAG_LOOK_AB=rtbounceoff` holds a scene with the forward replacement
bypassed. `runtime/rt_sun_test.py --probe-bounce --capture-settings` selects
the Rosewood pose where the old probe replacement drew three dark road
bands. Run the same test with `--probe-bounce` and the captured diagnostic
directory to count the bands. `rtbouncenolamp` mutes the nearest emitter in the probe update for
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

### Raster ray GI (Most Wanted)

`NFS_RT_GI=1` enables diffuse bounce and sky occlusion in the primary
single-player race view. It defaults to Off, requires a restart, and can run
with `NFS_RT_QUALITY=1`. Selecting Screen or setting `NFS_RT_GI=1` overrides
RT Quality's probe-bounce default. It defaults both ray scenes to enabled
and needs the live clock. To compare the two techniques, run Screen with
`NFS_RT_BOUNCE=0` and World probes with `NFS_RT_GI=0`. The separate path-tracing
mode takes precedence.

The raster output stays at its configured resolution. The GI pass samples
depth and available G-buffer normals on a 960 × 540 grid at 4K. Each sample
traces one diffuse ray up to 100 m through the world and vehicle scenes.
At a hit it evaluates the material average and one shadow-tested light.
Misses retain the raster sky contribution. Near upward hits reduce the
raster fill according to their sky occlusion. Temporal reprojection and
depth- and normal-aware filtering smooth the estimate before a depth-aware
composite into the raster scene ahead of visual treatment.

`BOOT_DIAG_LOOK_AB=rtgioff` takes a held redraw with the GI pass bypassed.
`rtginolamp` in the look list mutes the street lamp nearest the player in GI.
`BOOT_DIAG_RT_GI_MUTE=x,y,z` selects the one nearest a world receiver instead.
Direct lamp rendering is unaffected by this control. Set
`BOOT_DIAG_RT_GI_PROOF=10,16` to capture full-size stills and `gi_*.bin` at
those simulation seconds. Use `@x,y,z,radius` in place of the time list to
capture `gi_pose.bin` when the player enters that world-space sphere. The
binary has a 32-byte little-endian header
(`GIP1`, width, height, frame, player XYZ, simulation time), followed by
48 bytes per sample (four floats for world XYZ and view depth, four floats
for Off/On Rec.709 Y, ray distance and sky direction Z, and four integers for
one-based hit instance, geometry and two reserved words). Append
`:x,y,width,height` to resolve nearby overhead hits in that full-size
screen rectangle to authored caster IDs in the event log.
`BOOT_DIAG_RT_GI_OMIT=<section>:<placement>[,...]` removes those authored
casters from GI diffuse rays. The ordinary ray scene remains available to
quality-mode shadows and reflections.

### Wet-road ray reflection (Most Wanted)
`NFS_RT_ROAD_REFLECTIONS=on` enables the wet-road effect. It defaults to Off and requires ray shadows.
`nocars` drops the vehicle scene from reflection rays as a diagnostic control.
`rt_road.m` runs at the main view's StuffScenery (00723FA0), after view 4's planar capture: one primary and
at most one reflection ray per planar-target texel (half the back buffer), opaque world and vehicle scenes, surface
normal from neighbouring hit distances, reflection only on up-facing world hits. The radiance proxy reads
the same planar image the native shader samples where view 4's camera sees the ray's hit. A 3x3 depth- and
normal-weighted filter writes the replacement for the main view's wet worldreflect sampler. Wetness, ripples
and Fresnel stay the road shader's own. The planar pass keeps running.
Diagnostic runs log `ray_road:` events and write up to eight `rt_road_ids_<frame>.bin` files on
`BOOT_DIAG_SHOTS` frames, or every 240 frames without a shot list. The header has the magic, width, height
and frame. The RG32Uint texels carry the reflection hit ID, primary ID and packed normal, followed by a
table of the vehicle instances' guest owners.
