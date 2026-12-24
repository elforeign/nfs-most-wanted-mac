# Particles

F10 World > **Particles: Retail / Physical / PC / X360**,
`NFS_PARTICLES=retail|physical|pc|x360`, applies live. Physical is the default
(a saved Retail, PC or X360 stays). Retail uses the X360 shading and size clamp when its data is available. Without that data the X360 choice runs them, on the port's own shadow half 0.5 and clamp 1.0 (`x360_shader_lits.py`), and is the default there; Retail and Physical keep the PC shading and size. PC and X360
retain their original shading and size behavior in saved settings, environment
overrides and live changes. Physical adds fading and lighting to the X360 style.
PC/X360 look presets restore their respective style with Physical disabled.

Physical uses the existing textures and vertex colour/alpha. Standard alpha
blended smoke, dust and spray get a 0.6 m fade against linear opaque scene depth,
with the existing near-camera exception. Opaque depth uses the nearest MSAA
sample. Native post replays ordered particles into a 1x layer and composes it
with the existing AO pass; the fallback snapshots depth before particle draws.
Both split-screen player views use that fallback, each with its own viewport,
inverse view-projection and depth camera. Shadowless t0 uses fully lit shadow
visibility; t1/t2 retain their existing shadow samples.
Rain streaks and additive sparks retain their authored lighting. In the single-player
Physical late pass, the pink glow around sparks (`FX_GLOW01_ADDITIVE`) fades to zero
where its camera-facing quad meets opaque geometry. The shader uses smoothstep over
the existing depth range (0.6 m by default). It leaves the individual spark sprites
alone. There is no light radius or scenery-object selection for this effect.
`NFS_SPARK_FADE=0` restores the hard intersection. For held simshots use
`BOOT_DIAG_LOOK_AB=sparkold,sparknew`.

[Tunnel scrape, old and new](../../run_shots/spark-glow-wall.jpg) uses race 10.2.1,
no opponents, dry noon, 60 Hz lockstep, full throttle and `sim:11.5,padaxis:lx=0.45:30`.
At sim 12.95 with PC scenery lights, two glow quads had sizes 1.3119 and 1.5292
and packed colours `32C28885` and `3DD7999C`. Replaying the same particle commands
over the same opaque frame, toggling only the glow flag, reduced the largest
adjacent red step from 108 to 1 (3440×2160, y=1320, x=2150–2189). The full-size
pre-treatment pairs at sim 12, 12.50 and 14.80 had zero differing RGB pixels.
Held redraws with the default half-size layer gave 54 and 2 at the same edge.
Redraws include temporal variation even with unchanged settings.

The car ground shadow
(CARSHADOW strip, `decal_depth.m`) uses the particle shader but lies on the road, so it skips the depth fade;
check `runtime/carshadow_check.sh <dir>` (one guarded race; the old code fails it, 17.3 levels). These are
cards with single scattering, without volume density or multiple scattering.

### Light on tyre spray and smoke

F10 > World > Tyre spray (live, `NFS_TYRE_SPRAY`) picks it: `natural` uses the light described here (default, owner
12-24), `bright` keeps the brighter first version (his 12-23 default), `original` is the PC game's spray and light.

**Proven in code.** At each emitter draw the renderer follows the group to
its attribute collection and parents. This works after a wheel releases its
effect. The wet asphalt group (98C0D7AC) and its children use water optics.
Other terrain driving groups (parent 0AEE9EE6) use the aerosol proxy below.
The texture alone is ambiguous. Both water and dry effects use FX_SMK06_BLEND.
Race flares and other unrelated groups retain their original 4π phase scale
and texture gain. The speed option still controls only rolling spray.

**Proven in code.** The old shader could double unscaled world light
with texture × vertex colour. The second version estimated the card with
the road's baked vertex light, .27 in the open and .13 in shade. The
road and the sky are authored independently. In a rainy 17:00 probe
near 20 s, world ambient was (.850, .892, .969) before the .27 factor.
That gives a green channel of .241 before direct light. The upper half
of the reflection cube includes the warm dome, buildings and trees.

**Sky estimate.** The sharp car reflection already builds a mip chain.
Every six rendered frames the renderer copies the six 16×16 mip faces
to one shared buffer. A completion callback marks the buffer ready.
If it is busy we keep the last estimate. There is no GPU wait or new
screen pass. The face table set up at 006CEFA0 orders the views as
1, 3, 4, 5, 0, 2. The world Z row of each 90° view-projection gives the
height sign of each sample ray. Take only positive heights, inverse
sRGB the filtered face colours and weight by `(1 + u² + v²)^(-3/2)` on
each face. Encode the mean RGB back to the scene's display space.
A missing or stale capture (24 frames) uses the clock's mean sky and
haze colours. The camera cube samples the player's surroundings. It
cannot see the sky from each rival, and includes objects above the
horizon. Mip filtering happens before linearization. Fast turns,
staggered face updates and passing under structures can change the
estimate even when the weather holds.

**Local light.** The [roof map](rain-cover.md) samples both ends of a
batch and four points 3 m away along the horizontal axes at each end.
The uncovered fraction times the existing shadow lookup estimates
openness. Shadowless draws assume an open canopy. We scale sky RGB
from .34 in full shade to 1 in the open, leaving about .12 of open
energy as indirect fill. Direct light scales with openness. The clock's
night blend removes the opposing moon key from the solar beam and
limits full-night sky RGB to .13 before shelter. These are estimates.

**Water in sky mode.** The shader keeps the original ambient and sun
alongside the sky estimate. It evaluates the original source, including
texture, vertex tint and lamps, and the dense water source at each pixel.
The latter uses .88 of local sky energy plus the dense beam term below,
clamped to sky per channel before headlamp light. In display RGB the
ratio of original to dense Rec. 709 luma gives x, with a minimum of 1
and a cap of 8 at night (sky luma at or below .13).
After depth fade, replace alpha a with 1−(1−a)ˣ. Thin spray on black
approximates the original contribution. Overlap approaches the dense
colour. A bright road reduces contrast because it is attenuated too.
Held redraws use `sprayold` for original light, `spraynew` for the
previous sky model and `sprayd` with sky enabled for this version.

**Previous sky model and held comparisons.** For a horizontal ray, half the normalized
Henyey–Greenstein phase sees a uniform upper sky. Thin water starts
at .525 of sky energy including ground return. Multiple scattering
fills dense water toward .88, capped at .94 after coverage correction.
The droplet intercepts a low beam even when a horizontal card receives
little direct light. The forward factor is π times the normalized
phase, capped at one. The available beam energy is the smaller of
local direct energy and half of sky energy per channel. The dense
diffuse fraction returns at least .12 of that beam. Thus even a full
forward response stays within 1.44 times local sky, and a rear sun
within 1.0. These fractions are model choices. They are not measured
droplet transport coefficients.

For smoke and dust the sky fraction runs from .56 to .80. We use the
larger of the bounded forward phase and a diffuse response from .56 to
.68 times the horizontal sun term. The horizontal card caps the sum at sky² + beam² × max(0, sun.z).
The old road-card comparison still uses the original additive code
values. Scattering and lamp energy use the scene's gamma-2 approximation.
The diffuse fraction is 1−(1−α)³² from the fragment's faded opacity.
Source-over blending in display code gives energy A² over black for a
stack with coverage A. We estimate A from eight layers, apply up to 2×
energy correction, and taper that correction to one at thin edges.
This approximates the effect of the 19–61 sampled quads before rejection.
Albedo and texture detail still apply after the energy ceilings.
Alpha, emission rate, contact fade and blending are unchanged.

**Texture measurement.** Top mip of PC InGameB.bun, decoded as DXT3.
For each texel we averaged RGB in code values. The bright reference is
the 95th percentile where alpha reaches half the texture maximum.

| Texture | Size | Alpha-weighted mean | Core median | Bright reference |
| --- | ---: | ---: | ---: | ---: |
| FX_SMK06_BLEND | 32² | 1 | 1 | 1 |
| FX_WATER02_BLEND | 64² | .563 | .558 | .648 |
| FX_SMK01_BLEND | 32² | .718 | .697 | .995 |

With a .5 vertex and .6 texture, the earlier 2× product left .36 of
linear energy. The new texture detail multiplies linear light by
.90 + .10 × clamp(texture / bright, 0, 1). Vertex alpha still controls
coverage. The mineral proxy's .93 further scales the result.

**Optics.** Water uses g=0.85 and single-scattering albedo rounded to 1,
a shortwave liquid-cloud approximation from [Heus et al., section on
cloud optical properties](https://gmd.copernicus.org/articles/3/415/2010/gmd-3-415-2010.pdf#page=12).
Road droplets need not have the same size distribution. For tyre smoke
and dust, g=0.682 and albedo=0.93 remain a mineral aerosol proxy.
The 550 nm laboratory asymmetry measurement for Arizona Road Dust is
0.682 ± 0.019 in
[Curtis et al., 2008, table 4](https://doi.org/10.1029/2007JD009387).
The green-wavelength ambient pure-dust albedo median of 0.93 is from
[Teri et al., 2025, section 3](https://acp.copernicus.org/articles/25/6633/2025/index.html).
[Bennett et al., 2011](https://eodg.atm.ox.ac.uk/eodg/papers/2011Peters1.pdf)
measured aircraft landing smoke and found mixed coarse material and fine
thermal-degradation aerosol; that paper does not supply a transferable
tyre-smoke g/albedo pair. HG itself is an approximation; measured smoke phase
functions can differ from it, as discussed by
[Ahern et al., 2025, section 3.1](https://doi.org/10.1029/2024JD042091).

Up to eight current-frame front lamp submissions provide world positions,
directions and effective lamp state before camera-facing flare attenuation.
The two front marker keys are identified by their left/right headlight state
branches in the game's car flare renderer. Mirror/reflection/environment views,
stale lamps and other flare types are excluded. Headlights use the same phase
function, a white emitter, a 15°–35° smooth cone, an 8 m attenuation scale and
60 m range. These beam parameters and the white emitter are approximations,
not photometric measurements. Headlight occlusion is not implemented; the
world shadow map describes sun visibility only.

`NFS_SOFT_SMOKE=off` retains the diagnostic bypass, but cannot enable Physical
under Retail. Held `BOOT_DIAG_LOOK_AB=softoff,softon,softbroken` captures Retail,
Physical, and Physical with depth fading disabled. `BOOT_DIAG_SOFT_SMOKE=1`
adds same-command raw scene proof images, including an unfaded control and a
lighting-disabled control; exclude that flag from cost runs.
`BOOT_DIAG_SOFT_SMOKE_COST=1` with GPU pass diagnostics adds batch counts,
scene light inputs, lamp counts and held-frame pass costs. Diagnostics are
inactive outside BOOT_DIAG.

Offline proof: `particles_physical_test.py` executes the production phase
function, selector, inverse transform and lamp capture contracts, plus native
Metal lighting. `soft_smoke_test.py` compiles all six actual shader variants,
checks 90 fade cases, and executes the actual draw selector. Broken phase,
stale-lamp, inverse and Retail-fade controls must fail. `particles_review_test.py`
checks saved style compatibility, viewport reconstruction, P2 draw selection
and shadowless t0, with all four regressions failing on the pinned original.
Mirror/reflection aerosol lighting and calibrated tyre optics remain unproven.

Captured proof: [Retail/Physical and lighting control](../../run_shots/physical_particles_retail_physical.jpg)
and [depth control](../../run_shots/physical_particles_depth.jpg). At the captured
start-line burnout, the fixed road/car contact-gradient counts fall by 8.11% /
28.33%; the lighting-disabled control differs at 259,808 raw pixels by more than
3 levels. These are scene-specific observations, not moving-camera acceptance.

[Shadowless split-screen comparison](../../run_shots/physical_particles_review_split.jpg)
shows both player views at a held frame with Physical Off, On and lighting
disabled while fading remains enabled.

Shared diagnostic run: nine held Off/On pairs at sim 6, 15 and 25 s give an all-pair median GPU pass-sum delta of
+0.107 ms (first pair cold, +6.768 ms). Retail particles share the main scene encoder, so their cost is not isolated.

**Half-resolution smoke** (default; `NFS_SOFT_SMOKE_HALF=0` selects the full-resolution layer for A/B;
`soft_smoke_half.m`): off-screen particles after Cantlay, "High-Speed, Off-Screen Particles", GPU Gems 3
ch. 23. The late lists replay into a layer of half the width and height (viewports and scissors scaled at replay,
`rt_render_list_replay_scaled`) against a half-size copy of the opaque depth keeping the nearest of each 2x2. The AO
multiply (without AO, its own pass) blends it back with nearest-depth upsampling: bilinear where the four texels
lie within 10 % of the pixel's view depth, else the texel nearest in depth. Thin rain streaks in the layer soften.
`soft_smoke_half_test.m` runs the production downsample and upsample on a 64x32 edge fixture: 0 wrong pixels;
plain bilinear 97 (holes), farthest depth + bilinear 92 (halo). `BOOT_DIAG_SOFT_SMOKE_HALF_AB=1` (with
`BOOT_DIAG_GPUPASS=1`) replays each frame's lists again at the other size and once with the depth fade off.

The late shader skips fully transparent alpha-blended smoke before shadow taps and scattering. Compare live
with `BOOT_DIAG_SOFT_SMOKE_HALF_AB=reference`, or use `BOOT_DIAG_LOOK_AB=smokehalf,smokeref,smokeredraw`
with a simshot to compare the old shader against two redraws of the current one.

At the race 15.1.1 sim-5 held pose (3840x2160, 2x AA), replaying the same draws took 4.90 ms at full resolution
with or without the depth fade. The half layer took 1.27 ms, plus 0.04 ms for the depth copy and 0.07 ms for the
AO pass upsample, for 1.38 ms total (28 %). Earlier in the start sequence, overlapping smoke covers much more
of the screen, particularly with three opponents. The busiest seconds of the original run reached 71-72 fps
(max 15.1 ms) with the full layer and 96-102 fps (max 10.8 ms) with the half layer.
[Half-resolution still](../../run_shots/softsmoke_lowres_on.jpg), [full-resolution still](../../run_shots/softsmoke_lowres_off.jpg).

### Tyre light comparisons

The first table and its image record the previous single-scattering version.

**Proven in held redraws.** [Before and after, with headlight control](../../run_shots/tyre-light.jpg).
Replays at 3840×2160 used the full graphics registry, 2× AA, traffic 50,
autodrive, Physical and the day/night clock. The Highlands run used
15.1.1 at noon, the chase 15.2.1 at 14:00 with police and pursuit 5,
and the city 21.1.1 at 18:00. Rain was forced to 1 except in the dry
control. The night control repeats the chase at midnight. These are
reproductions. The recordings start about a second into the simulation.
The original Highlands recording used new-player defaults. Rival colours,
traffic and the exact second of a collision vary across runs.

Each value is the patch mean of linear display Y relative to white,
using the sRGB inverse transfer on each channel before Rec.709 weighting.
Before and after are the same simulation frame. PC is a held PC particle
redraw, including its original size, with Physical and speed spray off.
The card is a temporary shader control replacing visible tyre fragments
with opaque horizontal unit diffuse reflectors in the same place, using
local sky and sun. It excludes headlights. Sky and road are adjacent
references, not exposure targets. A dash means no usable sky in view.
The table measures the finished picture, so background transmission,
rain streaks, bloom and temporal variation remain.

| Case, sim seconds | Before | After | PC | Sky | Road | Card | Before/card | After/card |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| E13 Highlands grid 6 | .5812 | .0376 | .6924 | — | .0537 | .2302 | 2.52 | .16 |
| E13 Highlands rival 80 | .4381 | .0233 | .0218 | .0436 | .0180 | .0752 | 5.83 | .31 |
| E10 chase grid 13 | .2115 | .0313 | .2706 | .3204 | .0608 | .1287 | 1.64 | .24 |
| E10 pink rival 29 | .5637 | .0335 | .0663 | .1007 | .0444 | .0906 | 6.22 | .37 |
| E13 countdown 8 | .3381 | .0529 | .4690 | .1039 | .0517 | .1859 | 1.82 | .28 |
| E12 underpass 45 | .3029 | .0074 | .1682 | .0554 | .0064 | .0282 | 10.74 | .26 |
| Dry Highlands grid 6 | .4916 | .0258 | .3523 | — | .0532 | .4185 | 1.17 | .06 |
| Midnight grid 14 | .4475 | .0233 | — | .0139 | .0340 | .0722 | 6.20 | .32 |

**Proven in temporary draw traces.** Sample rectangles use left, top,
right and bottom on a 320×180 grid, multiplied by 12 for native pixels.
Overdraw counts nonzero vertex-alpha quads covering the centre before
texture transparency, depth rejection and contact fade. They include
interpolated quads. ARGB is a peak-alpha example from the most numerous
group and texture. A means FX_SMK06_BLEND (0384C271), B means
FX_WATER02_BLEND (A8F05A25), C means FX_SMK01_BLEND (82A192AC).
A wet group can use A on a stationary spinning wheel. The two engine
slip inputs and the driving effect all used the same wet collection.

| Case | Rectangle | Overdraw | Main source | ARGB | Ambient RGB | Direct RGB |
| --- | --- | ---: | --- | --- | --- | --- |
| Highlands grid | 70,96,100,112 | 45 | Rival wet slip A, also driving mist | 39CEDBDD | .941,1.001,1.090 | .311,.279,.264 |
| Highlands rival | 209,92,219,97 | 22 | Rival wet driving A+B, one slip quad | 4DDEEAEB | 1.014,1.067,1.134 | .042,.038,.036 |
| Chase grid | 88,146,111,162 | 20 | Player wet slip A+B | 39CFDCDE | .977,1.034,1.112 | .179,.158,.145 |
| Pink rival | 173,100,179,103 | 51 | Rival wet driving A+B | 40DEE9EA | 1.006,1.060,1.129 | .070,.062,.057 |
| Countdown | 90,149,109,164 | 19 | Player wet slip A+B | 39CFDCDD | .954,1.013,1.098 | .262,.235,.223 |
| Underpass | 214,158,228,171 | 27 | Player asphalt skid D2F8D5BA, C+A | 1F797E88 | 1.592,1.520,1.508 | 0,0,0 |
| Dry grid | 48,104,65,117 | 61 | Asphalt slide 7790C105, C | 1F7F848E | .880,.947,1.054 | .532,.477,.452 |
| Midnight | 188,108,194,114 | 54 | Rival wet slip A+B | 39D0DDDE | .383,.431,.567 | .225,.202,.191 |

**Proven by light controls.** With only the sky term on the particles,
the same patches in table order gave .0337, .0232, .0310, .0333, .0523,
.0073, .0136 and .0149. No daytime headlight submissions were present.
Under the elevated road, wetness was 1, speed 0.18 m/s and the skid
batch's roof fraction 1. Four lights from the player and the car ahead
pointed away from the sampled rear plume. Disabling them gave .0073.
At midnight eight lights were submitted. Disabling just the particle
beams gave .0161 versus .0233 with them. The highest-alpha A sprite
centre lay 1.9 m into the adjacent rival's beam (direction cosine .990).
Some B centres also lay in the player's cone. This identifies candidates,
without attributing every fragment to a particular car. The red track
flare at Highlands 71 s stayed at .2821.

**Limits.** Dry smoke changed by a mean absolute 144.7/255 per RGB
channel in the patch. Its previous light exceeded the card and the same
scattering correction applies. In some views the cloud darkens a brighter
background. Density, slip and wheel motion are unchanged. The [NBS tyre
mechanics survey](https://www.govinfo.gov/content/pkg/GOVPUB-C13-a7834d3283458a60b7655045e305bd2d/pdf/GOVPUB-C13-a7834d3283458a60b7655045e305bd2d.pdf#page=70)
describes water escape, sliding and rubber heating. It gives no conversion
from the game's wetness value to smoke emission at standstill. No such
curve was applied.

For a held comparison use
`BOOT_DIAG_LOOK_AB=sprayold,spraysecond,spraynew,particlespc` with
simshots. Only the emitter light changes between the first three.

### Sky lighting in held redraws

[Original, second version, sky lighting and PC particles](../../run_shots/tyre-sky.jpg).

**Proven in these frames.** Each row uses one held simulation pose, the
full graphics registry at 3840×2160 with 2× AA, Physical particles,
autodrive, traffic 50 and the day/night clock. The PC redraw switches
particle style and size. The first three columns keep the same draws.
Values are means of linear display Y after inverse sRGB, including the
background seen through the mist. Sky is a nearby visible patch. It can
differ from the entire hemisphere. Card uses the new local horizontal
white reference with alpha forced to one above .001, excluding lamps.
The last five columns are ratios. Comparisons across separate runs can
differ in traffic, rival colour and position, and camera.

| Case, sim seconds | Original | Second | New | PC | Sky | Road | Card | Original/card | Second/card | New/card | New/sky | New/road |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Highlands grid 6 | .5957 | .1464 | .1174 | .7699 | — | .0765 | .2120 | 2.81 | .69 | .55 | — | 1.53 |
| Highlands rivals 18 | .3357 | .0583 | .0582 | .3393 | — | .0275 | .1154 | 2.91 | .50 | .50 | — | 2.12 |
| Chase grid 13 | .3069 | .0626 | .0542 | .4136 | .3192 | .0635 | .1025 | 2.99 | .61 | .53 | .17 | .85 |
| Chase, yellow rival 29 | .5189 | .0601 | .0640 | .2776 | .0785 | .0291 | .0822 | 6.31 | .73 | .78 | .81 | 2.20 |
| Highlands countdown 8 | .3595 | .1078 | .0975 | .4520 | .1001 | .0500 | .1628 | 2.21 | .66 | .60 | .97 | 1.95 |
| City underpass 42 | .1165 | .0317 | .0236 | .0178 | — | .0378 | .0721 | 1.61 | .44 | .33 | — | .62 |
| Sheltered skid 54 | .0373 | .0092 | .0064 | .0218 | — | .0136 | .0040 | 9.33 | 2.30 | 1.59 | — | .47 |
| Dry Highlands grid 6 | .5729 | .2881 | .3845 | .4068 | — | .1404 | .4800 | 1.19 | .60 | .80 | — | 2.74 |
| Midnight grid 14 | .3323 | .3244 | .3058 | .5373 | .0133 | .0341 | .0107 | 30.96 | 30.22 | 28.49 | 22.99 | 8.98 |
| Dusk, wall trail 20 | .3099 | .0373 | .0548 | .0645 | .1220 | .0202 | .1268 | 2.44 | .29 | .43 | .45 | 2.72 |
| Dusk, red rival 20 | .5439 | .0552 | .1079 | .1362 | .1220 | .0202 | .1266 | 4.30 | .44 | .85 | .88 | 5.35 |
| Dusk, blue rival 32 | .6523 | .0439 | .0858 | .0844 | .1127 | .0358 | .0659 | 9.89 | .67 | 1.30 | .76 | 2.40 |
| Noon, white rival 30 | .2273 | .0571 | .0638 | .0885 | .0979 | .0365 | .1027 | 2.21 | .56 | .62 | .65 | 1.75 |
| Noon, purple rival 40 | .4708 | .0527 | .0728 | .0909 | .0575 | .0458 | .1162 | 4.05 | .45 | .63 | 1.27 | 1.59 |

Rectangles on the 320×180 grid use left, top, right, bottom. Multiply
by 12 for the 4K pixels. Speed is the player car at the nearest logged
sim time. It does not measure the opponent.

| Case, sim seconds | Plume | Sky | Road | mph |
| --- | --- | --- | --- | ---: |
| Highlands grid 6 | 70,96,100,112 | — | 71,141,85,153 | 0 |
| Highlands rivals 18 | 129,96,138,101 | — | 193,110,205,116 | 65 |
| Chase grid 13 | 88,146,111,162 | 131,21,151,34 | 64,132,78,143 | 0 |
| Chase, yellow rival 29 | 160,97,165,101 | 192,23,214,36 | 208,105,226,111 | 101 |
| Highlands countdown 8 | 90,149,109,164 | 126,11,140,30 | 245,121,257,130 | 0 |
| City underpass 42 | 254,115,261,122 | — | 195,113,203,121 | 127 |
| Sheltered skid 54 | 201,155,217,167 | — | 60,139,76,151 | 13 |
| Dry Highlands grid 6 | 48,104,65,117 | — | 58,143,73,157 | 0 |
| Midnight grid 14 | 188,108,194,114 | 131,22,150,34 | 77,126,88,136 | 14 |
| Dusk, wall trail 20 | 115,99,130,103 | 186,38,201,58 | 68,118,81,126 | 101 |
| Dusk, red rival 20 | 182,101,189,106 | 186,38,201,58 | 68,118,81,126 | 101 |
| Dusk, blue rival 32 | 151,94,157,98 | 101,47,132,64 | 92,113,104,120 | 170 |
| Noon, white rival 30 | 229,95,242,101 | 125,30,166,48 | 210,110,223,117 | 137 |
| Noon, purple rival 40 | 83,100,99,109 | 130,23,152,37 | 90,121,100,132 | 172 |

**Proven in the 17:00 replay.** On 21.1.1 at 20 s, the world ambient
green channel of .891 would give .241 after the old open prelight.
The live cube gave .363. The second version used less than half as
much ambient energy in that channel. The red rival's right plume
recovered from .055 to .108. The blue car's thinner trail along the wall
still gave only .45 of the adjacent sky. At 32 s the two pairs of
trails were visible against the
barriers beyond the overpass. The blue rival gave .086 against .113 sky.
This is a rainy, partly sheltered view. The solar disc is obscured.
Nine samples at 0.1 s intervals from 31.6 to 32.4 show the tracks
separate as a rival passes the barrier. No hard white edge was visible.

**Controls.** The production Metal fixture composites 64 white sprites
at .25 alpha in a float target. In .085 dusk sky without a direct beam
the second-version road card gives .0337 and the new shader .0799.
The unbounded original gives 3.4596 before clipping in the forest
control against .1152 with sky lighting. With the same .085 sky and
a low key at elevation sine .2, facing the key gives 1.44 times sky
and facing away gives 1.00. The direction checks isolate the phase
function, without exposure or foreground geometry. They do not establish
a clear-sun screen ratio. An upper hemisphere with green sides, blue
zenith and red below gives linear RGB (0, 2/3, 1/3).

**Noon rain.** At 137 and 172 mph in 21.1.1, the white and purple
rivals left visible grey trails. Their patches gave .62 and .63 of the
local white card. The direct RGB peaks were .067 and .051, so the card
was dominated by the hemisphere. Against the selected patches of cloud
the same trails gave .65 and 1.27. At 129 mph another sample gave .067
against a .048 central cloud bank (100,23,220,50). The model does not
keep the ratio within .6–1 against every cloud in view. A single sky
patch can be darker or brighter than the diffuse source.

**Shelter.** On 21.1.1 at 18:00 the player was already beside the
retaining wall at 44 s. The rival plume at 42 s under the elevated road
measured .0236 with the beams and .0235 without. A slower skid under
the road at 54 s gave .0064 either way. Neither showed the old white
mist. The reference excludes lamps and replaces the background.
A translucent edge over a brighter road can exceed that reference.

**Midnight.** On 15.2.1 with police and heat 5, the original 14 s
rectangle spans the tyre and the lighter pavement behind the mist.
With just the particle beams disabled it gave .0210, .0010 above .02.
The same rectangle at 13 s gave .0166. Inside the 14 s tyre patch
(190,108,194,112), the unlit mean was .0102 and the lit mean .3054.
The entire 14 s rectangle rose to .3058 with beams. The held control
keeps the road's headlight pools and the normal background transmission.
The unlit source in the midnight fixture stays below .02. The
composited picture also contains the brighter pavement.

**Dry control.** The 15.1.1 burnout used the negative rain override
(`dry`). The game reported weather zero but some residual road wetness
in this run (.194 at frame 2701, after the frame 2609 capture). The
smoke was grey against the rival and gave .80 of the local card. Adding
sky and sun before squaring had made the smoke blue-white in a previous
run. The revised model adds their energies separately.

**Routes and controls.** The Highlands grid, countdown and rival use
15.1.1 at noon. The chase grid and yellow rival use 15.2.1 at 14:00,
police on and pursuit 5, repeated at midnight. The city uses 21.1.1
at 17:00, 18:00 and noon. Rain override 1 except for the burnout.
The M3 led at both 66 and 80 s on the Highlands lap, so the rolling
rival replay uses the Punto as the player car. No emission, collision
or driving code changes. For the same card and no-beam redraws append
`spraycard,softhdoff` to the comparison list.

**Highlands.** The green rival at 18 s left grey mist through the
trees. The old white streak is absent. The countdown keeps two diffuse
trails beside the car. Both the grid and the rolling rival stayed below
.15, and the chase rival at 101 mph left a visible trail against the
darker road. The race times identify the captures, not fixed positions.

### Earlier dense plume redraws

[Prior lighting, single scattering and revised model](../../run_shots/tyre-diffuse.jpg).
These are held redraws at 3840×2160, full graphics registry with particles
enabled, Physical, 2× AA, autodrive and traffic 50. Routes, weather, hours
and measurement space match the first table. Prior uses the sprayold
lighting bypass on this checkout. The wave21 shelter filters were absent,
so this is not a wave21 comparison. First restores the previous phase,
texture and vertex product on the same draws. Each card forces alpha one
above .001 for the measurement only. Sky and road use the revised image.

| Case, sim seconds | Prior | First | Revised | Sky | Road | Card | Prior/card | First/card | Revised/card | Revised/sky | Revised/road |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Highlands grid 6 | 0.5816 | 0.0302 | 0.1301 | — | 0.0782 | 0.2302 | 2.53 | 0.13 | 0.57 | — | 1.66 |
| Highlands rival 66 | 0.4986 | 0.0323 | 0.0582 | 0.0721 | 0.0249 | 0.0837 | 5.96 | 0.39 | 0.70 | 0.81 | 2.34 |
| Chase grid 13 | 0.2744 | 0.0313 | 0.0581 | 0.3182 | 0.0658 | 0.1285 | 2.14 | 0.24 | 0.45 | 0.18 | 0.88 |
| Chase rival 29 | 0.3380 | 0.0289 | 0.0515 | 0.0608 | 0.0307 | 0.0905 | 3.73 | 0.32 | 0.57 | 0.85 | 1.68 |
| Highlands countdown 8 | 0.4010 | 0.0492 | 0.1152 | 0.1042 | 0.0518 | 0.1859 | 2.16 | 0.26 | 0.62 | 1.11 | 2.22 |
| City underpass 44 | 0.3023 | 0.0110 | 0.0230 | — | 0.0090 | 0.0327 | 9.25 | 0.34 | 0.70 | — | 2.55 |
| Dry Highlands grid 6 | 0.5780 | 0.0350 | 0.1482 | — | 0.0976 | 0.2601 | 2.22 | 0.13 | 0.57 | — | 1.52 |
| Midnight grid 14 | 0.4040 | 0.0335 | 0.3836 | 0.0132 | 0.0324 | 0.0722 | 5.59 | 0.46 | 5.31 | 29.03 | 11.82 |

The midnight card excludes the lamps. Turning off just the particle beams
gave .0530 (.73 card), compared with .3836 lit. A card without those beams
cannot test the combined incident-light ceiling. Under the elevated road
the dense area moved to 201,127,215,140 at 44 s. Its original rectangle
was on a thin edge (.0100 against .0282). The road reference moved to
60,139,76,151. The revised dense patch stayed at .0230 with beams disabled. The replayed chase rival was dark instead of pink.
The original Highlands 80 s rectangle contained no plume in the new
replay (.0098 on all arms). At 66 s the blue rival ahead near the fuel
station was moving at 53.6 m/s. Its right plume uses 148,94,157,99,
sky 132,25,142,32 and road 113,102,124,107. This is the same race and
weather with a different vehicle pose. The other rectangles are as above.

**Visual review.** The wet and dry grids show grey mist tapering across
the rivals' rear panels. The countdown, chase and rolling trails have
less contrast against wet pavement. Car outlines remain readable through
the thin parts. The midnight headlight cones have a bright patch between
the cars. These stills show no obvious hard rim. They do not establish
an exposure match to real spray.

**Photographic comparison pending.** The available index describes
[wet highway spray, slide 10](https://www.rpug.org/download/2-1-Bob%20Orthermeyer.pdf#page=10),
[a wet test road, slide 12](https://nmfv.dk/wp-content/uploads/2012/06/braking_distance_cph_may_2009.pdf#page=12)
and [car park burnout smoke, slide 7](https://conversionhotel.com/archive/ch2021/slides/10-Kevin_Anderson-Expanding_Experimentation.pdf#page=7).
The images could not be retrieved for exposure or pixel checks. The
ratios above are measurements of the game only.

### City overhead signs

**Proven in the recording and code.** The original 69.016 and 69.272 s
frames show the purple rival about 25–27 ft ahead. This rules against
the 60 m camera cutoff. The distance on the HUD measures race progress.
The native rain check (00744C70) also checks Rain+234 or +238, which
Rain::Update copies from +234 at 00757D8B. The earlier build already
faded a rival's roof-map response over .4 s. At most .375 of that
continuous fade can occur in the reported .15 s.

**Proven in a location replay.** At the divided road by the glass towers
approaching the overhead signs, the original route log passes (499,
−634). A 21.1.1 replay with ambient traffic disabled to avoid the
underpass pile-up crossed (504, −632) at about 65 m/s. The two shelter
flags and wheel cover stayed zero, rain and wetness one. At 61.656,
61.673, 61.698 and 61.706 s, wheels 0, 1, 3 and 2 respectively had a
null driving group at TireState+D4 with the same wet key at D0.
All four had replacement groups at 61.731. Matched native quads and
extra interpolation quads fell from 126 and 135 at 61.531 to 4 and
0 at 61.731, recovering to 124 and 160 at 63.065. These counts exclude
detached effects. The render extension needs an active group and two
source particles. It cannot maintain interpolation through the reset.

**Inference.** The native emitter reset is the likely cause at the signs.
The replay traced the player on the same stretch. It cannot establish
the original rival's exact wheel state or the reason the game released
each group. No change to the emitter or the shelter fade.

## Rolling tyre spray

**Proven.** The PC game already sprays water from rolling tyres. On wet
asphalt and concrete, the speed ramp reaches full intensity at 5 m/s
(11.2 mph). A wheel then makes about 52 particles per second. At 30 mph
that gives about 3.9 births per metre of travel, at 160 mph only 0.73.
Both paths still submit spray at the high-speed bends. The port keeps
the PC emitter and its rate by default.

**Proven in code.** CarRenderConn::UpdateTires (00746750) passes the
magnitude of velocity to TireState::DoFX (007457D0). The third effect
(+0xCC) runs independently of the two slip inputs. Ground contact,
a valid surface and car visibility matter. CheckForRain (00744C70)
tests positive rain at Rain+0x28C, distance under 60 m from the view and
the authored shelter flags (+0x234 for the player and cars within 10 m,
+0x238 for other cars). The 60 m cutoff is
a distance test. Road wetness (+0x36A0) controls reflections separately.
The [roof map](rain-cover.md) can hide rain without changing tyre effects.

SetSurface (00738D50) selects the surface's driving effect and its two
speed thresholds. On wet asphalt, asphalt_no_leaves and concrete the
traces show `fxtd_dr_asphalt_wet` (98C0D7AC) at 1–5 m/s. On grass_shoulder
the same key can have a 0–0 range. UMath::Ramp (00401AE0) returns zero
for that range. On dry asphalt the driving key was zero. The sampled
system totals peaked at 817 or fewer out of 1,024 in the four initial
60 Hz forest and city comparisons. Sampling cannot exclude brief peaks.

### Speed-dependent spray

On by default with Physical particles (owner 12-23). `original`
turns it off. Retail, PC and X360 particles always keep the original.
Cost in 4K city rain (12-23, 17:30, owner settings, two or more runs each): original
9.0 ms GPU per frame, natural and bright 10.8. This affects the main view. The wheel must
have the wet asphalt driving group. Road wetness scales alpha, and a dry
surface, the player's authored rain shelter or a covered wheel on the
[roof map](rain-cover.md) suppresses spray, fading over 0.4 s so that
branches and signs overhead do not blink the trail. Disabling that map leaves
the game's shelter tests. The new mist uses the same particle material,
texture, vertex colour and light response as its source. Use Physical
for headlight illumination and depth fading.

With `natural` the wheel instead dries over 20 m of
covered travel using a smoothstep, and reloads on exposed wet pavement.
The distance is an estimate. Each native sprite and its copies retain
the wheel film at first draw. The pool address, emitter, group and
remaining lifetime identify the sprite after the wheel releases the
group. A draining batch uses its surviving sprites without adding any
new ones. This cannot extend a batch after the game retires it.

**Proven in code.** The simulation still emits the same particles. At
render time, `tyre_spray.h` fills the space between consecutive sprites
of each mist emitter. Above 40 mph the mean extra samples per eligible
gap are 1.4 × (mph / 40 − 1), capped at eight. The factor compensates
for tiny drops left single and gaps near the tail. From 40 to 160 mph
the extra mist's visible lifetime grows from 90 to 155 ms, its near
radius increases by 14% and peak vertex alpha scales up to 1.97×.
The cloud spreads outward and rises over the first six metres. The
player's plume fans out up to another 0.75 m on each side to keep the
rear readable in bends. The original sprites keep their simulation
lifetime. Each frame reserves all original particles first. When the total reaches 1,024, later
interpolated samples are dropped in render order. No new draw calls.

**Curve rationale.** [US DOT report, p. 62](https://rosap.ntl.bts.gov/view/dot/753/dot_753_DS1.pdf#page=62)
summarises Maycock's measurements 9.2 m behind a truck. Spray density
grew roughly as speed to the power 2.8 from 45 to 75 mph. Cloud length
grew roughly as speed squared. **Guess.** Increasing sprite rate with
speed and increasing coverage per sprite approximates that trend. The
car, high-speed extrapolation and visibility tradeoff are artistic choices.

**Proven in a 4K chase replay.** BMW M3 GTR, downtown 21.1.1, no rivals
or traffic, autodrive, 60 Hz lockstep, full detail, Physical particles,
rain override 1 and hour 18. Each pair is Off / Speed. The density column
counts rendered samples per metre per wheel, including interpolated
samples at birth. Simulated births remain the Off number in both modes.

| mph | Samples/m | Mean vertex alpha /255 | Added luma /255 |
| ---: | ---: | ---: | ---: |
| 30 | 4.48 / 4.48 | 35.79 / 35.32 | 16.67 / 16.48 |
| 60 | 1.97 / 3.13 | 36.36 / 35.33 | 8.48 / 11.57 |
| 100 | 1.16 / 3.10 | 35.85 / 37.44 | 3.64 / 19.51 |
| 160 | 0.71 / 3.11 | 36.12 / 45.02 | 0.95 / 17.15 |

Wheel telemetry uses ±5 mph, exposed wheels with wetness over 0.95,
one sample per simulation tick. The trace preceded the final lateral
offset, which moves vertices without changing count or alpha. First
appearance or a life reset counts as a birth. The short launch bins cover 11.6 and 44.7 wheel-metres.
The 40 mph reference is 52 / 19.29 = 2.70 samples/m. The 100 and
160 mph windows cover 179 and 294 wheel-metres. Alpha averages all
submitted quads before lighting. Signed Rec. 709 luma uses the lower
centre of the frame (x 700–3139, y 1400–2159, 4× box reduction) against
a held redraw hiding the wet groups. Temporal effects vary between draws.

[Downtown climb at 100 mph](../../run_shots/tyre_spray_100.jpg),
[downtown chevrons at 160 mph](../../run_shots/tyre_spray_160.jpg) and
[the sheltered elevated road](../../run_shots/tyre_spray_shelter.jpg)
show held poses at noon, dusk and midnight. Vehicle speeds were 101,
161 and 175 mph. Use the following dusk sequence for the full sweep.
The other hours used just 17.60, 23.90 and 39.03. Repeat with
`BOOT_DIAG_SIMSHOTS=14.25,15.12,17.60,23.63,23.68,23.73,23.78,23.83,23.88,23.90,23.93,23.98,24.03,24.08,39.03` and
`BOOT_DIAG_LOOK_AB=sprayoff,sprayhide,sprayon` in Speed. At 160 mph the
added luma was 14.26, 17.15 and 8.50 respectively. At the shelter all
four wheels had zero spray alpha.

**Rear visibility proxy.** At 160 mph, compare Speed with spray hidden.
After reducing to 960×540, 2.58%, 2.46% and 0.28% of the rear changed
by more than five luma levels at those hours. The hand-drawn mask
uses vertices (370,420), (379,383), (425,315), (520,315), (566,380),
(575,417), (565,458), (380,458). This measures visible change including
redraw noise. It cannot separate every translucent droplet. The highest
reading across the eleven dusk shots from 158 to 163 mph was 7.30%.
In a separate ten-shot sweep of the same bend (omit 23.90 and use
`sprayhide,sprayon`), moving the player's wake outward reduced the peak
from 26.12% to 3.07%.

**Estimate of plume height.** At the downtown chevrons, the upper mist
edge was about 1.64 m above the wheel path 4–9 m back. This is the median
of 42 rear-wheel frames at sim 23.75–24.10. It uses interpolated particle
centres, lift and one scaled sprite radius above the nearest previous
wheel height. Sprite rotation, transparent texture edges and road camber
make this a geometry estimate.

**Off comparison.** A temporary same-input check replayed the original
quad clamp and the default path on 804,864 quads in the three-opponent
race. All 96 bytes per quad matched, including every RGBA channel.
Independent launches varied, so this verifies the draw inputs only.

### Individual drops in sky light

**Proven.** The wet driving group also emits texture `C9678BA8`. A
single 0.0325-radius card contains two round highlights. This draw uses
SrcAlpha/One, so it originally skipped the lighting applied to the
SrcAlpha/InvSrcAlpha mist. The PC particle look also shows the dots.
Speed spray can move them out from behind the body and boost their alpha.

Only Physical with `natural` reshapes these drops. The
billboard edges define the view plane. Project the particle velocity
(+0x10 through +0x18, UpdateParticles 00508C30) onto it and sweep a
tenth-scale card over 1/80 s. Scale alpha by the ratio of the reduced
card area to swept area. Each bright core spans about a quarter of the
card. Keep a one-pixel sampling footprint for the core, compensating
in alpha, and fade smoothly below half a pixel. The additive draw
uses the same sky and lamps as the water, with 2% reflection in place
of the mist overlap correction. **Estimate.** This approximates a clear
water surface at normal incidence. Exposure and drop size are estimates.

The mist raises its cover to keep the thin plume's brightness, by at
most 1 + 3 × sky (luma of `k[8]`), at every hour. More cover drew flat
grey sheets at dusk and from 16:00 to 17:30. The plume is lit up to
3 × the mean sky, 4 × at midnight, for the bright horizon and lit
road. **Estimate:** all factors, tuned by eye at 12:00, 16:00, 17:00,
17:30, 18:00 and 0:00.

For held shots with sky enabled, bracket each draw with the same look
without drops. Use `pcmask,particlespc,pcnodrops` for PC particles,
`oldmask,sprayold,oldnodrops` for the default and
`skymask,skydots,skynodrops,skyfixed,skyblank` for the original and
new sky drops. The `wetdrop` events give the projected corners for
each pose. `sprayhide` also hides the mist.

### Wheel counts at dusk

**Proven in replays.** Births per wheel per simulation second, grouped
within 5 mph of the heading, on asphalt or concrete in 21.1.1 with traffic
50. PC is a control in the port. It uses PC particles, data, road target,
ripples and glint with roof cover, water film, car ground correction and
ray-traced road reflections off. Current uses the default Physical path.
The result column repeats the default with speed scaling off.

| mph | Wet open PC | Current | Result | Authored shelter PC / current / result | Dry PC / current / result |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 30 | 49.3 | 48.0 | 48.0 | 0 / 0 / 0 | 0 / 0 / 0 |
| 60 | 48.8 | 51.2 | 51.2 | 0 / 0 / 0 | 0 / 0 / 0 |
| 100 | 52.0 | 52.3 | 52.3 | 0 / 0 / 0 | 0 / 0 / 0 |
| 160 | 49.5 | 51.4 | 51.4 | 0 / 0 / 0 | 0 / 0 / 0 |

Wet open samples required rain above 0.99, wetness above 0.8 and the
authored zone clear. Current also required the wheel roof sample clear.
Combined wheel exposure ranged from 1.0 to 23.6 seconds in those bins.
Shelter means the game's flag was set. A roof visible ahead is insufficient.
The city dry controls had zero rain, wetness and wet asphalt group
selections across 178,113 PC and 154,612 current wheel samples, including
other cars. In a separate 15.1.1 dry run, mean wetness still read 0.10
at 30 mph and 0.08 at 60 mph. Rain was zero in those bins and neither
path produced spray. All comparisons used autodrive, 3840×2160, full
detail, particles and rain enabled, lockstep 60 Hz, day/night on and a
rain override of 1 or dry. Opponent motion and lane choice varied.

A temporary trace followed the driving group at TireState+0xD4 through
its emitter lists. A new address, a gap or an increase in remaining life
counted as a birth. Counts estimate births visible to the trace, including
possible re-entry after culling. A 96-byte advance at PlatAddParticle
(006C1160) counted a submitted quad in view 1. In city second 16, another
car's front wheel at 78.2 / 77.3 mph (PC / current) produced 52 / 52
births and averaged 29.9 / 30.1 submitted quads per frame. Its mean
alpha-weighted vertex luma was 31.5 / 31.8 out of 255 before shading.
An additional roof sample alone did not stop the effect. With the game
zone clear but the map reporting cover, current still recorded 49.1
births per wheel per second in the 160 mph bin.

### Where the trail is visible

**Proven in replays.** Mean live and submitted counts agreed for the
player in each window. Both rain and road wetness rounded to 1.00.
The downtown approach beside the chain-link fence was between authored
shelter zones. Neither path required a slide there or at the parking sign.

| Location | PC / current mph | PC / current quads per wheel | PC / current alpha-weighted vertex luma |
| --- | ---: | ---: | ---: |
| Elevated roads, fence approach | 98 / 77 | 27.7 / 30.0 | 32.6 / 31.7 |
| Parking sign by the airport turn | 192 / 184 | 29.8 / 29.7 | 32.1 / 31.8 |
| Forest chevrons, 15.1.1 | 140 / 143 | 28.1 / 26.4 | 31.7 / 31.5 |

[Noon, dusk and midnight at the forest chevrons](../../run_shots/wheel_spray.jpg)
show the BMW M3 GTR at sim 18.2. The middle column hides only the wet
asphalt group's quads by zeroing their vertex colours on a held redraw.
The right column uses PC particle shading on the same scene. At each
hour all four wheels produced 52 births each from sim 17 to 18.

**Proven on held frames.** Mean signed luma added by spray, in levels
out of 255, from x=700…3139 and y=1400…2159 reduced 4× by box averaging.
The car was travelling at about 29 mph and 138–142 mph respectively.
Each shading path is differenced against itself with spray hidden.
An unchanged Physical redraw measures variation between passes.

| Hour | Physical at 10.6 s | PC at 10.6 s | Physical at 18.2 s | PC at 18.2 s | Repeat difference at 18.2 s |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 12 | 15.69 | 17.42 | 1.36 | 1.77 | −0.09 |
| 18 | 17.59 | 17.10 | 1.66 | 1.82 | −0.05 |
| 0 | 12.27 | 21.55 | 1.29 | 2.28 | −0.003 |

**Guess.** The wider spacing at speed and low contrast explain why the
trail is hard to pick out in the recordings. Physical lighting further
reduces the midnight contribution in these frames. The recordings lack
wheel telemetry, so exact particle counts for the recorded frames are unknown.
