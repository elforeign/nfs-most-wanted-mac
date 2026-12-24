# Day and night

`NFS_DAYNIGHT=on` enables a full sun orbit and night lighting in the original
world renderer. It is **On by default** in both games, read at startup; `0`/`off` disables it. Off calls the original
advance and lighting blend through one branch in each wrapper. The native pause
Video > Time Of Day slider remains the daylight control while paused.

`NFS_TEST_DAYNIGHT_HOUR=0..24`, together with On, freezes an hour for comparison.
12 is noon, 18 is dusk, 0 (or 24) is midnight. This test override takes priority
over the clock mode and slider.

## Palmont water (Carbon and Combined)

**Palmont water** is **On** under the default Port look in standalone Carbon
and Combined. Toggle it live under F10 → Picture, or launch with
`NFS_CARBON_WATER=off` to start with the retail material. It covers the
verified Palmont ocean, harbour, dam channel and lakes using the native WATER
shader pair. The default Day-night lighting supplies sun and sky inputs.
Turning Day-night lighting Off, or choosing the PC retail look, uses the
retail water material.

The shader keeps the two native PCA wave samples and adds rotated, mip-filtered
detail. Water reflects the clock's sky with Schlick Fresnel (index 1.33).
A recent complete car cube and valid native planar reflection add local detail.
The shore tint uses a baked distance field from the indexed water boundaries.
Rain broadens GGX roughness, strengthens detail ripples and reduces sun glint.
The same ocean meshes supply native section 999 and combined section 1940.
The highest sample count is six.

With `BOOT_DIAG`, `BOOT_DIAG_WATER=mask` marks visible WATER draws magenta.
`BOOT_DIAG_WATER=planar` displays the native s2 projection on that geometry
whenever s2 is safe to sample, including the retail placeholder. The WATER
event records the candidate variant, solid ID, s2 handle, size, capture
freshness and rain. `BOOT_DIAG_WATER_WEATHER=dry`
or `rain` fixes the native weather target for matched captures while leaving
the native wetness integrator active.
For matched lossless stills, start with `NFS_CARBON_WATER=off` and use
`BOOT_DIAG_LOOK_AB=wateroff,watermask,waterplanar,wateron` on a diagnostic
shot. Carbon holds the simulation for these renders even with lockstep enabled.
Append `water18warm,water18off,water18on,water00warm,water00off,water00on`
to capture 18:00 and midnight at the same pose. The warm renders let the
native lighting update before each pair. Start another run for rain so the
native weather integrator reaches the new target.

`NFS_CARBON_MOON_ORBIT` moves Carbon's moon disc along the clock's opposing
solar orbit in ordinary lighting. It is **On by default** (`off` or `0` keeps the
native fixed disc),
requires day-night lighting and a restart, and preserves the native
`c11=(.99,1,.92)` disc tint. Neutral D65 already uses the orbit and retains
its neutral disc luminance. The switch changes position only; world lighting
and reflection geometry retain their existing contracts.
The private day-night test measures midnight bearing error .000001909 degrees
(limit .1); the fixed-c5 and restored D65-only upload controls both give
93.748743585 degrees. The sky test compares the moving disc against literal
relocation with native tint: 2,399 checks, 432 Metal comparisons, zero failures.
Forcing D65 tint outside D65 fails four outputs, maximum RGB error .0263468027.
The matched midnight visual comparison remains pending. Four guarded On
surveys reached native play and Photo Mode, but did not frame the moon; the
configured four-run limit prevented an Off control. No comparison JPEG was
produced. Photo Mode was reached with `ESCAPE`, then two `RIGHT` steps and
`RETURN` from `FePauseMain.fng`. Scripted right-stick rotation left the photo
view unchanged while zoom responded; a verified camera input is still needed.


`NFS_DAYNIGHT_SHADOWS` moves Most Wanted's X360 shadow-map fit into the
clock's unclamped sun/moon direction. It is **On by default** (`off` or `0`
restores the retail elevation clamp), read
at startup, and applies with `NFS_SHADOW_FIT=x360`. The existing horizon fade
and opposing moon lighting remain in place. Nearly parallel view/light
directions use a finite orthographic fit with the same caster depth allowance.
Casters and receivers share the resulting projection. Other shadow fits and
ground shadows retain their existing behavior.

`runtime/daynight_shadows_test.py` measures the caster-to-receiver ray from
the production camera hook. At 17:00 and orbit tilt .5, console-tuning bearing
error is 0.0000021 degrees (limit .1), versus 22.5796183 with the original
0.7 clamp. The sweep covers dawn through dusk, horizon handovers, moon-lit
night and both parallel view directions. Restoring the clamp or omitting
the parallel fallback fails the check; Off preserves the existing fit.
Console and public tunings each pass 23,191 finite fits, including exact
parallel and antiparallel views. It also checks that the sun object and player
camera remain byte-identical across each caster fit.

The flare disappearing with the switch was a query-read race, not a write to
the shared sun direction. `006D0350` reads `(next + 3) & 3` of its four queries:
the previous frame, which can still be on the GPU. Its `006D0405` GetData caller
ignores S_FALSE and consumes the zero-initialized pixel count. GPU workload
therefore changed glare visibility. That caller now returns the sun's last
completed depth-tested pixel count when the previous frame is pending, without
a GPU wait. The deferred query is harvested on the next read: Present already
completed that older frame. A completed zero under a roof replaces a visible
count; fallback results never overwrite a query's actual result. Other query
callers and Carbon keep their existing asynchronous reads. BOOT_DIAG counts
fallback frames in `render: sun query fallback frames=...` events; the counter
and event cost nothing when diagnostics are off.
`sun_glare_query_test.py` runs the production reader and GetData with an
unfinished real Metal query: sun-box mean absolute RGB difference is 0/255
against the completed result, versus 33.042968750/255 for the original no-wait
control. Both paths perform zero waits. Open sky gives 1024 pixels; a completed
roof count remains zero while the next query is pending.

The refreshed [17:00 off/on still](../../run_shots/daynight-shadows-17.jpg)
shows the Mustang GT on race 15.1.1 at sim 25 seconds, with road/car shadow
details and sim-8 sun insets. Both launches use the same full-detail settings.
The live sim-8 sun box (1300,600)-(1750,980), on 3440x2160 source PNGs, has
mean absolute RGB difference 0.828378168/255 with the nonblocking fallback;
glare is present in both. Separate launches retain scene drift, so this is
not an exact-byte live equality claim. The deterministic offline test above
isolates the pending-query rule and retains the original failing control.
One BOOT_DIAG Off run logged 3,067 fallback frames through frame 8,447,
including 1,347 returning a completed zero. Counter events include the source
completion serial (8,445 for that last fallback), so a reused answer can be
traced to its actual query. The switch remains Off for visual review.

`NFS_WORLD_LIGHTING=neutral-d65` selects the startup Neutral D65 lighting
profile and enables the clock in both games. It preserves linear luminance
when setting direct, specular and ambient light to D65. In Carbon, the night
blend uses the existing vertex bake's luminance and adds the live moon from
the opposing orbit. The in-game car keys and fills follow the profile through
the existing rig adapter. `NFS_TEST_DAYNIGHT_MOON_ONLY=1` with `BOOT_DIAG`
suppresses the generic world vertex bake at full night to isolate its live
moon. Setting the diagnostic to a frame number greater than 1 delays isolation
until after that frame, allowing both variants to be captured in one run.
The explicit D65 profile is off by default and requires a restart.
It selects the neutral setting in both Most Wanted treatment chains.
In Carbon it bypasses the colour LUTs in the plain and enhanced programs
across both cities and all hours. Bloom and exposure still run. Fog keeps
its luminance and distances, with the dome taking the same horizon fog.
SDR and EDR share the existing D65 output primaries.
The grade and output transfer have separate offline proofs. In both Palmont and
Rockport, plain and enhanced treatment preserve an equal-channel D65 reference
at day weights 0/.5/1 (chromaticity error <= .003); multiplying bypass blue by
1.10 fails at .02623448. This is a code-value grade test using the reference
sRGB EOTF for chromaticity, independent of the presenter's implementation.
MW's ordinary Neutral noon is a warm direct/cool ambient mixture: its 18% card
is checked against the computed source-white, luminance and ambient reference,
not required to be D65. The explicit Neutral D65 profile is a separate mode.
`runtime/hdr_output_test.m` tests presenter transport without either game's
post chain: sRGB code .5 becomes linear .21398926 in FP16 (reference .214041,
error .00005188 <= .001); missing decode yields .5 (error .285959), rejected.
Carbon routes the native treatment output through a float backbuffer at EDR
headroom above 1 and applies the shared shoulder before the HUD. Its native
grade and optional float world storage are independent of the output transfer.
Display PQ/HLG transport and measured panel white remain unverified.

In Carbon, the clock's daylight reads Most Wanted's own time-of-day records:
Carbon ships all eight Most Wanted PC lighting layouts byte for byte, and the
X360 overlay replaces the visual-treatment quartet's colours unless
`NFS_LIGHT_DATA=pc`. With `NFS_DAYNIGHT=on`, the default applies Most Wanted's
Neutral transform to that record. `NFS_WORLD_LIGHTING=original` (Retail Most
Wanted, read at startup) keeps the authored colours, as Most Wanted's Original
world setters do, for the world, glass, Rockport roads, facades and trees in
both cities. The night record, car rig, sky and fog are the same in both profiles.
The optional Most Wanted colour grade below applies only to Retail Most Wanted in Rockport. With the clock off, Carbon stays retail.

The clock lives for the process, seeded once from the game's phase. Free roam
advances by `dt/150` hours (60 real minutes per day), holds while paused and
wraps at 24. Every race holds its first frame's hour. Returning to free roam
restores the roam hour, including across loading and replacement lighting
objects. A changed phase while paused sets the hour through the native slider;
other native writes do not reseed the clock.

In Combined, entering the new career's opening Cross chase (`1.cross`)
seeds the clock at 00:00 and holds it through the chase. Free roam starts from
that midnight seed and resumes the normal cycle. Existing careers loaded into
free roam start from the same native phase as before.
Retail's `race_bin_santafe/1_crosschase` inherits the no-override value
(`-1`) from `basicrace` and uses the night scenery in `STREAML5RA.BUN`.

Carbon F10 Day-night mode and Fixed hour apply live while the startup Day-night lighting master is enabled.

`NFS_DAYNIGHT_MODE=game|cycle|fixed` selects the policy (default `game`). In
`game`, ordinary career events use their authored retail daylight hour, held throughout
the event; the roam hour returns afterward. `cycle` holds the clock's current
hour in career events as in any race. `fixed` uses `NFS_DAYNIGHT_HOUR=0..24`
(default 12). Mode and fixed hour are hidden saved preferences,
`gameplay.daynight_mode` and `gameplay.daynight_hour`; there is no F10 row.
They are read at the hook after the settings registry loads saved values, with
environment overrides taking precedence. The native menu row and wider slider
range are a separate change.

Test-only `NFS_TEST_DAYNIGHT_START=0..24` replaces the initial seed;
`NFS_TEST_DAYNIGHT_RATE=<positive seconds per game hour>` replaces 150.
Both require the feature On. Invalid values use the normal seed/rate.

The later image uses the same clock step and environment mode/hour/start/rate
settings, with the test-hour override retaining priority. Its decoded race flag
holds the hour, simulation state 4 pauses it, and loading/object replacement
preserves the roam clock. Career mode is not decoded (neutral input), so authored
career-time handover is unproven there; hidden saved clock preferences remain
specific to the original image. `carbon_daynight_clock:` logs hour and inputs
once per wall second when diagnostics are enabled. The sanitizer fixture advances
5.000000000 h in 50 s at rate 10 (pinned old path: .333333333 h) and holds fixed 21.
Live fixed proof: 76 records at 21.000000000; frame 1800's clear sky box
(600,24)–(900,104) has mean Rec. 709 luma 14.502860/255 (limit 40).
Live cycle/rate 10: 9.045277779 to 15.049583464 over 60.129985 unpaused
wall seconds, advancing 6.004305685 h; 60.043056854 input-dt seconds / 10
agrees within 4.1e-10 h. Both runs have no crash/hang/stall artifact; this
verifies clock inputs and hour policy, without a performance claim.

`NFS_DAYNIGHT_TREES` (later image, On by default, `0`/`off` turns it off, only with `NFS_DAYNIGHT=on`):
the world converter tags source tree foliage `00060000` (loader effect 0); around
those draws only, VS c250/c251 carry the source treeleaves day contract
`2 x (.13 + 1.2 x D x min(max(N.L,0) + .24, 1))` with D = .6/.48/.22, blended by
the clock night as native colours are; all other draws see c251.w = 0 and the
unchanged day colour. Uses the mesh normal (tree bounds are not decoded).
`recomp/private_daynight_trees_test.py` checks the program tail.

### Palmont daylight

**On by default** (owner, 12-23). F10 > Picture > Palmont daylight, or `NFS_CARBON_DAYLIGHT=off` (or `0`), keeps the blue night grade by day. It needs Day-night
lighting and the default grade switch. Neutral D65 and the optional Most Wanted
source treatment take precedence. The clock still chooses the hour.

The effect fades in from 06:00 to 07:00 and out from 17:00 to 18:00 with
smoothstep. Outside those hours, outside active world rendering, before the
clock has blended the view, and on a converted Rockport camera row, the new
weight is zero. In Palmont at full weight the existing sun, sky and exposure
remain in use. The world shader gets 1.25 times the ambient RGB after moving it
70% toward equal channels at the same luminance. The treatment uses 20% of
the usual bloom and replaces the blue lookup with a neutral curve on each
saturated channel, `x + 2.05 x (1 − x)²`. This raises dark surfaces while
retaining black, white and highlight detail below white. Both retail programs
use the same curve. The ordinary pass adds bloom before the lookup and the
enhanced pass adds it later. Fades and vignette keep their native arithmetic.

Road signs use the car lighting programs. On effects 4 and 5, sign
textures (`SGN_`) with a diffuse range of (7, 7, 7) get that range
multiplied by one minus the same daylight weight. This fades the extra
brightness when a sign faces the viewer. The base diffuse lighting,
alpha, reflections and fog stay intact. Each draw restores the shared
effect vector and commits it before the next material.
See the [held sign measurements](../../run_shots/carbonsigns.md).

The native scene flare pass scales the glow above bend warning lamps (type 29)
and on road studs (type 14) by one minus the Palmont daylight weight. The
yellow arrow, bulb mesh and road surface still draw. The street-light clock
(type 13), car flares and race markers keep their own rules. See the
[Palmont tour](../../run_shots/carbonlook.md#palmont-daylight-tour).

### Rockport grade

`NFS_DAYNIGHT_GRADE` (later image, On by default with the clock, `0`/`off` restores the native LUTs):
Carbon's final visual treatment samples a 3D colour grade made for Palmont (a blue
cast: the Rockport noon road goes from R/B 1.07 before it to 0.84 after it, Most
Wanted shows 1.08). With the switch on, both treatment programs (plain and enhanced)
blend that grade toward neutral (`saturate` of its input) by pixel c31.z, uploaded
just before the treatment draw (hook 0071D4E0): the day weight 1 - night while the
camera visibility row contains imported section 2100 with an overlay, else 0 by default. With Palmont daylight Off, bloom, vignette,
desaturation and fades stay native; weight 0 runs the retail grade exactly.
Carbon’s native global dome, clouds and moon draw in both cities. The combined
writer omits the source dome, its scenery instance and cloud texture. The grade
region now comes from the camera row. The native alternate dome retains its
previous zero grade weight. The native dome’s day/night gradient,
cloud scroll and moon sampling are unchanged.
`recomp/private_daynight_grade_test.py` checks both programs and the native-dome/
camera-row scope independently. Neutral D65 uses weight 1 in both cities at
every hour, independent of the overlay, camera row and dome; its bypass omits
saturation to retain code values above 1. `0`/`off` restores the native LUTs
in this profile too. BOOT_DIAG logs
`carbon_daynight_grade: weight=... draws day=... zero=...` every 2 s.

`NFS_DAYNIGHT_MW_GRADE=on` (later image, **Off by default**, `1` also enables;
restart required) opts into Most Wanted PC's colour grade only with
`NFS_DAYNIGHT=on`, `NFS_WORLD_LIGHTING=original` (also `pc`/`0`) and
`NFS_DAYNIGHT_GRADE` enabled. Unset, `0` or `off` keeps the existing program
bytes and output. The new look uses the existing Rockport camera-row/native-dome
daylight weight; night and Palmont retain Carbon's native grade. The switch
has no effect in either Neutral profile, including the existing global D65
bypass. It does not change any existing option's default.

The initial look is zero-based record **3**, the fourth 0xE0-byte visuallook
at attributes offset 0x435F0, key EEC2271A (tint .88/.80/.44). The decoded MW
constructor 0074B8B0 binds it to the base instance +184. Normal-race UpdateHeat
0074BC20 at heat 1 with no triggered pursuit/heat transition has inactive
+1C8 effect (timestamp zero), hence effect weight 0 and base weight 1;
0073E090 reads the base from +184. This chooses the normal base record, without
inventing a heat mapping for Carbon or following transient MW effects.

`carbon_mw_grade.h` uses generated `gen/look_pc.inc`, builds the consumed R/G
channels of MW's 256x1 SPLINE (float-step cubic, clamp, x255, truncation), and
binds it POINT/CLAMP on s7. Detail B is unused by this grade and remains zero.
Pixel c26..28 carry the source luminance vector (.6125/.5154/.0721),
desaturation, black term, tint and colour intensity. Plain preserves the raw
scene before native bloom; enhanced preserves its native DOF scene and replaces
its additional desaturation. Bloom, vignette, exposure and fades remain Carbon's;
plain adds its bloom after the replacement grade rather than grading it twice.

**Luminance adaptation:** Carbon's final pass has no MW filter-alpha contract.
Carbon's decoded `screeneffect/DownScaleForBloom` averages incoming alpha,
rather than writing luminance as MW's `filter/p4` does. The new grade computes
dot(Carbon filtered bloom RGB, MW luminance vector),
independently of scene RGB; it does not reinterpret Carbon bloom alpha as MW
luminance. This is an adaptation of the auxiliary input, not exact MW blur or
whole-frame parity. Where matching MW filtered luminance is supplied, the
source grade arithmetic and quantized curve sampling match the original MW PS.
The offline original-bytecode check covers all five looks and both retail
Carbon programs with independent scene/luminance fixtures, max RGB error
<= 1/255 (measured 2.38418579e-7 across 300 pairs; 3328 assertions), and a
deliberately broken identity bypass (2060 failed assertions, maximum 2.17443228).
The grey/luminance-.8 broken fixture is .269565523 with quantized POINT curves;
the design's unquantized analytical control is .271808649. Off shader bytes
(10/10) and zero-weight output (300/300, also non-neutral tails) match the pinned
previous variant fragment. The selector passes 100 combinations; the resource
fixture checks retry/release, cached creation, sampler states and uploaded bytes.

For matched Rockport daylight stills, use the same combined-world overlay,
camera, car and graphics settings in both runs, with
`NFS_CARBON_SKIPFE=1 NFS_CARBON_SKIPFE_TRACK=5000 NFS_CARBON_SKIPFE_CAR=viper
NFS_CARBON_WORLD_PROBE=0 NFS_DAYNIGHT=on NFS_WORLD_LIGHTING=original
NFS_DAYNIGHT_GRADE=on NFS_TEST_DAYNIGHT_HOUR=12 NFS_LIGHT_DATA=pc
BOOT_AUTODRIVE=1 BOOT_DIAG=1 BOOT_DIAG_SHOT_EVERY=600`.
Set `NFS_CARBON_TRACK_OVERLAY` to the current combined-world overlay and compare
`NFS_DAYNIGHT_MW_GRADE=off` against `NFS_DAYNIGHT_MW_GRADE=on` after reaching
Rockport (camera row contains section 2100); track 5000 alone starts in Palmont.
Use `BOOT_BIN` pointing at the new Carbon binary and `NFS_GAME` at its PC data.
For the maximum-detail stills, use the same resolution in both runs and:
`BOOT_REG=FirstTime=0,g_PerformanceLevel=5,g_FSAALevel=1,g_CarEnvironmentMapEnable=3,g_RoadReflectionEnable=2,g_MotionBlurEnable=1,g_ParticleSystemEnable=1,g_WorldLodLevel=3,g_CarLodLevel=1,g_RainEnable=1,g_TextureFiltering=2,g_VisualTreatment=1,g_ShadowDetail=2,g_ShaderDetailLevel=3`.
No new overlay or other `BOOT_` change is needed for this grade.

The chosen daylight interval is 06:00–18:00. The original phase maps linearly
from 0.05 to 0.95 over that interval and holds an endpoint outside it. Direction
comes from a continuous 24-hour orbit: sunrise and sunset are opposite horizons,
the sun goes below ground at night, and an opposing moon supplies the light
direction there. The free-roam clock advances forward through sunset.

Most Wanted uses `n = smoothstep((abs(T-12)-5)/2.25)` for the sky and world.
Here smoothstep(x) is clamped `x*x*(3-2*x)`. Daylight lasts from 07:00
through 17:00 and full night from 19:15 through 04:45. During twilight,
the dome grades from amber near the horizon to blue overhead. The sky tint follows
`smoothstep(n/0.25)*(1-n)`, leaving 26% at 18:30 and 05:30. The existing
ambient light takes a warm tint weighted by `1.4*n*(2-n)*(1-n)` so it
builds more gradually as direct sunlight fades. D65 skips the tint.
Lamp level and headlight exposure retain their original 05:00–07:00
and 17:00–19:00 ramps. Carbon keeps its original clock blend.

`NFS_DUSK_LOOK=0/off` (default on, read at start; F10 Lighting > Dawn and dusk colours) turns the Most Wanted dusk look off: `n` is
`1-smoothstep((T-5)/2)` over 05:00–07:00 and `smoothstep((T-17)/2)` over 17:00–19:00, with no warm
ambient and no dusk term in the sky shader.

For the picture check, capture race 15.1.1 at sim 12 with no opponents,
autodrive, 60 Hz lockstep and full detail. Run `daynight_test.py --dusk
18-18.png 00-00.png` on the two lossless captures. It compares whole-frame
mean RGB and red minus blue in the opening between the trees below the HUD.

After each original weather/low-sun blend, all 23 live scalar fields (sun,
ambient including its multiplier, specular, reflection/sky brightness, sky/haze,
fog scales/scatter/falloff) are mixed as `day+n*(night-day)`. Padding and other
object state survive; repeated views do not accumulate the mix. After mixing,
sun and specular RGB are multiplied by `w = min(1, abs(sunZ)/0.20)`. The chosen
height 0.20 fades the directional contribution to zero at each horizon, so the
sun/moon direction handover is continuous in its weighted contribution. Ambient,
sky and all other fields keep their mixed values. Phase at +8, tilt at +0x10
and the unit light vector at +0x180..+0x188 keep their existing meaning for the
sky. When the hour decreases on two advancing frames, phase must reset exactly .95 to .05, with n=w=1 on both sides, once per day.
That wrap is counted and logged separately; every other frame keeps the raw .075/h phase bound, while circular T, n and weighted light stay bounded throughout.
Existing world-lighting options still
read this block and apply their own colour treatment.

`NFS_DAYNIGHT_CARS`, together with the clock (On by default, `0`/`off` disables it, read at startup), makes
cars follow the hour. Every in-game car is lit by the fixed rig
ShaperLightsCarsInGame (.data 008F2E70: sun 0.85/0.90/1.00 x 0.83, fills x 0.40
and x 0.45), whose colours `elSetupLights` 00502130 copies to the light context
without reading the time-of-day block. After the original, for that rig only,
light 0 uses the Rec. 709 luminance ratio of the hour’s direct light to
clear daylight. Lights 1–2 use the same ratio for ambient light times its
power. Under cloud, the rig takes both inputs from the clear records in
00769580, retaining the low-sun blend. The numerator includes the night
mix and, for direct light, the clock weight. Weather still affects the world.
Noon gives exactly 1. At midnight the key stays at 0.423035 in clear and
overcast conditions. Dividing by the overcast sun used to give 5.334957.
The [held M3 GTR frame](../../run_shots/mw-cloudy-midnight.jpg) compares
the two calculations on the coast road at 44 s in race 10.3.1. Outside the horizon fade the rig retains its
authored directions and relative fill colours. Diagnostics add `daynight: cars sun= sky=`;
`BOOT_DIAG_LOOK_AB=carsoff` draws a shot's held copy with the rig unscaled (the
same frame Off).

The hook check’s normalized car/world night attenuation is 1. Restoring the unscaled default gives 2.363871 and fails. Headlight projection also defaults On; its separate night radiance conversion and road check are documented in [Rendering](render-4.md).

Matched M3 controls in race 15.1.1 use the full detail registry list and held `nightold`, `carsoff`, `headlightoff` variants. `nightold` reproduces the previous car/headlight defaults at the same hour and exposure; it is not a second advancing game. [Midnight](../../run_shots/mwnight-m3-midnight.jpg), [dusk](../../run_shots/mwnight-m3-dusk.jpg) and [noon](../../run_shots/mwnight-m3-noon.jpg) are labelled, 1920 pixels wide. The midnight body/adjacent-road/wall means are 8.489019/6.933107/3.492187 with car scaling and no beam, versus 28.133515/6.933107/3.492187 with the old rig. Their car/world contrast correction is .301740; a fixed-rig control is 1 and fails the .5 limit. This paired correction cancels the different paint/road reflectances; an absolute car/road limit of 1.5 had rejected a correctly scaled frame at 1.631915.

Actual scene-depth road measurements (Rec. 709 code luma /255, ±3 m across the lamp axis):

| Forward distance | Beams On | Beams Off | Pixels |
| --- | ---: | ---: | ---: |
| 5–10 m | 12.103063 | 18.558106 | 1179 |
| 10–20 m | 32.712391 | 20.497981 | 782 |
| 20–30 m | 34.757898 | 15.658106 | 449 |
| 40–60 m | 36.246419 | 8.878215 | 364 |

Close-road held passes differ on wet reflections; they are reported without treating the final image as a strictly additive-light oracle. The unchanged-noon controls also drift (native control pair mean absolute RGB difference .088472/255; branch/old-state pair .151271/255), so whole-image byte identity is not claimed. The actual hook fixture proves exact noon car-light inputs and zero daylight projection work. The 40–60 m visible-road check requires >=15/255 and rejects the no-beam control. The shader check independently rejects the original lamp-unit conversion, using a pinned original packing fragment.

Second-car live verification remains pending. A run using `porsche911turbo` failed before the race at `QuickGame::CreateCars+0x428` (006F4BC8, flow 5, null car object); the stock internal key is `911turbo`. The six-run budget was exhausted. This is not a second-car lighting proof. For a bounded repeat, use race 15.1.1 with `BOOT_RACE_CAR=911turbo`, `NFS_TEST_DAYNIGHT_START=0` and the held list `nightold,carsoff,headlightoff,ssaon`. The existing diagnostic `set:` command accepts integer slider units in this image, so `set:gameplay.daynight_hour=1800`, `set:gameplay.daynight_mode=fixed`, then `set:gameplay.daynight_hour=1200` capture dusk and noon in the same run. No test-hour override may be set for that live sequence. Carbon's implementation changes only its clock default and the matching F10 default; its native headlights and car lighting code are unchanged.

#### Car sky light at sunrise and sunset

In the Rosewood start lane at 06:00, the key weight is zero while the
ambient multiplier for the car is 1.882260. The two sun-relative fills
point away from the rear (world X components −.41 and −.57). Both
`saturate(N.L + .1)` terms vanish there. They also reverse with the key
at the horizon. The opposite heading loses its rear diffuse light at 18:00.

The world-space car rig now uses the same horizon transition as the key.
Let `w` be the clock's direct-light weight and `d = w²`. The two fill
directions become `(d L + .3 (1-d) up) / (3-2d)` and their colours take
the factor `3-2d`. Squaring makes the directional part and its slope
vanish where the light flips. At the horizon the PC vertex shader evaluates
`.3 (1 + N.up)`, the cosine-weighted fraction of a uniform sky hemisphere
scaled to preserve the original wrapped light's spherical mean of .3.
A downward normal receives zero. The material, vertex occlusion and shadow
treatment still apply. The normal-map shader retains its own .3 wrap.
`elRotateLightContext` rotates the vectors into each part without normalizing
them. Scenery that builds a local rig directly keeps the original directions.

The existing clock and car switches, in-game flow and rig checks still apply.
`NFS_DAYNIGHT_CARS=directional` keeps the previous fills for comparison in
Most Wanted. `BOOT_DIAG_LOOK_AB=rigold` selects them for a held render.
The shader and draw count stay unchanged. The CPU updates six direction
components per car context during the low-sun fade.

Both fills are blue in the shipped rig (blue / red 1.82 and 1.54). By day the
sun balances them. At the horizon they were the only light on many faces, so
white paint turned lavender beside a neutral road line (decoded blue / green
2.3 against 1.1). Their hue now moves to the world's ambient light with the
same `1-d`, at the fill's own luminance: noon and midnight are unchanged.
`BOOT_DIAG_LOOK_AB=fillblue` is the previous hue on a held frame.

The dome's overhead colour at twilight was the second cause of violet paint.
`(.10,.24,.56)` has plausible ratios for light, but the scene holds display
values; decoded with 2.2 it has 6.4 times as much blue as green. The reflection
cube now gets CIE daylight at 20 000 K (blue / green 1.8) at the same
luminance (.052). The visible dome keeps the colour the owner approved.
`NFS_DUSK_ZENITH=reflection|sky|off` (default reflection, read at start): `sky`
uses it for the visible dome too and waits for the owner's eye, `off` restores the first
colour everywhere. `BOOT_DIAG_LOOK_AB=zenithold,zenithsky`; the reflection cube
refreshes one face per frame, so compare its colour between runs.
Race 15.1.1 at 06:00, 18 s, bumper edge: RGB 70,25,55 to 91,28,40
([before and after](../../run_shots/dawnpaint.jpg)).

[Three matched dawn views](../../run_shots/dawncar-rosewood.jpg) show the
BMW M3 GTR at simulation seconds 8, 25 and 70. Race 15.1.1 used autodrive,
traffic 50, dry weather, 60 Hz lockstep, 3840×2160 and full detail with
particles disabled for comparison. AI and traffic can change the route
between launches. Each pair uses one held pose.

The tables give mean Rec. 709 code luma on a 0–255 scale, old → new.
One value means unchanged at the precision shown. At 05:00, 07:00,
17:00 and 19:00 the clock weight is already one, so both paths share
one measurement. The two poses have opposite headings relative to the
dawn key (view axis dot key −.99 and +.91 at 06:00).
The diagnostic sweep held the simulation and rendered each hour for six
frames to refresh the reflection cube. Sample centres and half-sizes
in 1000-wide image coordinates, multiplied by 3.84 and rounded at the edges,
were as follows.

| Pose | Plate | Boot | Bumper | Road |
|---|---|---|---|---|
| 8 s | 491,482 ±23,10 | 455,451 ±15,4 | 481,512 ±23,4 | 681,481 ±20,12 |
| 52 s | 523,449 ±20,8 | 489,431 ±12,4 | 523,475 ±20,4 | 333,450 ±17,10 |

**Toward sunrise, 8 s**

| Hour | Plate | Boot | Bumper | Road | Boot / road |
|---|---:|---:|---:|---:|---:|
| 05:00 | 44.0 | 13.5 | 11.6 | 33.0 | 0.41 |
| 05:30 | 85.8 → 56.2 | 25.3 → 19.9 | 30.9 → 26.0 | 38.6 | 0.66 → 0.52 |
| 06:00 | 0.1 → 58.5 | 10.3 → 20.1 | 26.7 → 34.0 | 37.9 | 0.27 → 0.53 |
| 06:30 | 50.5 → 64.8 | 19.7 → 20.1 | 29.1 → 33.1 | 33.9 | 0.58 → 0.59 |
| 07:00 | 131.0 | 31.6 | 47.0 | 35.2 | 0.90 |
| 12:00 | 66.8 | 15.7 | 70.8 | 72.5 | 0.22 |
| 17:00 | 66.1 | 17.6 | 33.0 | 53.4 | 0.33 |
| 18:00 | 114.0 → 58.5 | 29.1 → 20.1 | 50.8 → 39.2 | 37.9 | 0.77 → 0.53 |
| 19:00 | 51.6 | 16.3 | 12.8 | 19.8 | 0.83 |
| 00:00 | 29.6 | 10.0 | 11.1 | 31.3 | 0.32 |

**Away from sunrise, 52 s**

| Hour | Plate | Boot | Bumper | Road | Boot / road |
|---|---:|---:|---:|---:|---:|
| 05:00 | 52.4 | 17.2 | 13.3 | 48.5 | 0.35 |
| 05:30 | 38.3 → 56.3 | 23.0 → 26.7 | 21.9 → 25.4 | 64.7 | 0.36 → 0.41 |
| 06:00 | 109.6 → 60.6 | 42.9 → 32.8 | 51.6 → 40.2 | 78.0 | 0.55 → 0.42 |
| 06:30 | 89.0 → 62.0 | 37.7 → 32.5 | 41.3 → 39.5 | 54.5 | 0.69 → 0.60 |
| 07:00 | 57.9 | 20.7 | 18.9 | 29.7 | 0.70 |
| 12:00 | 65.1 | 30.9 → 31.7 | 69.4 → 75.5 | 87.7 | 0.35 → 0.36 |
| 17:00 | 132.7 | 48.5 | 61.4 | 44.1 | 1.10 |
| 18:00 | 0.1 → 60.6 | 23.6 → 32.5 | 45.2 → 37.0 | 78.0 | 0.30 → 0.42 |
| 19:00 | 38.5 | 13.8 | 11.2 | 48.8 | 0.28 |
| 00:00 | 28.1 | 11.3 | 11.1 | 60.9 | 0.19 |

At 25 and 70 s the dawn plates went from .2 and .3 to 56.4 and 58.6,
with the roads unchanged at 47.6 and 40.1. At 8 s the plate's 90th
minus 10th percentile rose from 1.0 to 60.5. On the
[white Fiat Punto and opposite-heading BMW](../../run_shots/dawncar-punto.jpg),
the Punto's 06:00 plate rose from .1 to 66.2 and hatch from 11.0 to 84.7,
road 37.6. All four Punto samples matched at noon and midnight.

On the original 8 s pose, turning off the fills, the local lights, the
headlights or the environment reflection separately kept the plate at .1.
Removing reflections dropped the boot from 10.2 to .1. Restoring the key
alone raised the plate to 116.4. At 45 s the lit plate fell from 69.6 to
7.4 without fills and to 62.3 without local lights. With day/night off
the original 8 s plate, boot, bumper and road were 67.7, 15.1, 71.7 and
72.8. The final build gave 67.8, 15.1, 71.6 and 72.7, with identical
held values to one decimal place. The hook fixture in
`daynight_test.py` measures the rear's share of the two fill colours.
It rejects the old response of zero and checks .3 on either heading,
.6 looking up and zero looking down.

A finer start-grid sweep sampled both sides of each handover. At
5.99, 6.00 and 6.01 hours the plate measured 58.3, 58.4 and 59.5.
At 17.99, 18.00 and 18.01 it measured 58.5, 58.4 and 59.3.
Boot/road was .53, .53, .54 at both crossings. At quarter-hour
intervals from 05:00 through 07:00 the ratios were .41, .41, .52,
.50, .53, .61, .59, .56, .90. From 17:00 through 19:00 they were
.33, .34, .46, .48, .53, .63, .65, .67, .83. These are final pixels
including moving shadows and reflections. Only the lighting coefficients
have an analytic continuity guarantee.

The 52 s sequence above changed the bumper by 6.1 at noon after jumping
from 07:00. To isolate that history, a separate run started at noon and
held midnight through another cube refresh. The 8, 52 and 60 s poses
matched to .01 on the plate, boot, bumper and road in both controls.
At 52 s the noon pair measured 58.91, 24.92, 55.18 and 23.62 in both
renders, and midnight measured 26.14, 12.14, 10.65 and 20.37.
The same control run at 8 s matched to .1 at 05:00, 07:00, 17:00 and 19:00.
The sweep used temporary hour overrides. To reproduce a single pair, set
`NFS_TEST_DAYNIGHT_HOUR` before launch and use
`BOOT_DIAG_SIMSHOTS=8 BOOT_DIAG_LOOK_AB=rigold,repeat`.

Race 21.1.1 used the rain override at 18:00. Under the elevated road at
78 s the plate was already legible. Its luma went from 122.9 to 66.7,
boot 30.0 to 20.4, road 17.4 in both. This heading had strong directional
fill before the change. The darker reported rainy pose was not matched.

#### Carbon car lighting

In Carbon's Rockport (`carbon_daynight_cars.h`, hook 00746A00), the same
`NFS_DAYNIGHT_CARS` with On (On by default inside Carbon, `0`/`off` turns it
off; Most Wanted also defaults On) replaces Carbon's fixed in-game rig
(00A6CC20/CCC0/CD60: three lights x .10/.15/.05, no clock read; Carbon zeroes
sun-relative kinds) by day. A private rig holds Most Wanted's three lights
above as fixed directions taken from the clock's light vector (key = sun
raised 10 degrees, fills 21 degrees below the horizon on the far side) and
runs through Carbon's own builder. Its harmonics (Carbon's car diffuse) keep
Most Wanted's rig; the light colours, which Carbon's car pixel shader uses only
for its pow-40 x8 specular lobes, become Carbon's own key colour on the key
and 0 on the fills, as Most Wanted's car shader makes one highlight from the
key and none from its rig colours. Day weight d = 1 - night: d = 1 builds from
it alone; between, colours and harmonics mix (1-d) native + d private and
directions by luminance; night, the front end and an absent clock keep the
native call alone. Diagnostics add `carbon_daynight: cars day= key= colour=`
once. Proof: `recomp/private_daynight_cars_test.py`.

`NFS_CAR_LOCALLIGHT` (On by default, `=0` restores Off; `car_locallight.c`, registered with the same hook and run after the hour
scale, only while the clock drives): in-range street flares from `night_lamps.c` add independent
`RGB * falloff * max(N.L, 0)` diffuse terms. Up to 19 lamps are uploaded per car with distinct directions
without altering the three-light rig. Both plain and normal-map car shaders evaluate the direction from the
lamp position to the shaded point in car-local space. The shared list includes street flares (type 13)
and imported tunnel lights at a tenth of a street lamp each. With lamp reflections enabled, the car
weights imported lights by their incidence on a horizontal surface at the car origin, using the same
3 m soft core for the direction. This keeps low points grazing the lane from flashing across upright paint.
At Highlander sim 14 (midnight, dry), `car_locallight_test.py --tunnel-proof` compares rear red with
the pavement on either side of the bumper and checks that wall and road levels stay near 40.

Lamp bounce in the single-player Most Wanted lamp pass is on by default;
`NFS_TUNNEL_LIGHT=off` disables it. Separate 4K runs measured +0.44 ms in the
Highlander tunnel at midnight and 0 in the open at noon. Restart after changing it. With no selected tunnel fixtures the resolve uses its ordinary
path. The coast uses the overpass and east roof planes to confine the lamp
response. Other tunnels use the game's smoothed fade (00982BA8). There is no
additive sky floor at any hour.

The road and lower wall keep the original lamp response. The coast upper wall
and soffit use the cool RGB of `TRN_CP_IT_Terrain_A_14_AUX08` in
`STREAML2RA_PERM.BUN`. The Highway 4, Campus and southern tube groups use
their local auxiliary colours. Highlander retains the warm 2700 K reference.
The shader estimates diffuse return from a horizontal road 1.7 m below the
chase camera, with 10% reflectance. For the cool groups the upper limit is 30%
of the modelled direct lamp contribution to a .06 road sample, using the same
shoulder as the road pass. The estimate excludes actual texture variation and
shadowing. Bright downward-facing surfaces are a proxy for strip emission.
Each frame the CPU computes the road hit under each selected fixture and
bins the spheres in two-metre camera-space XZ cells. The receiver still
evaluates incidence and falloff. The ray resolve shares the depth and normal
with the direct pass. Use `BOOT_DIAG_LOOK_AB=tunnelold,tunnelnew,tunnelrepeat`
to hold the view with bounce off, on and repeated. Check `tunnel arm=` in
`events.log`. All three use the same loaded scenery.

#### Local Rockport prelight

Most Wanted corrects local vertex colours when reading scenery. The Rosewood
shopping island uses 36/255 on 30 road-facing vertices. The red house retaining
wall at Point Camden Town Hall uses 28/255 on 27 vertices and the fenced wall
by the Frat House speed sign uses 32/255 on ten. Each value stays within the
lit side of the same object. Only the RGB bytes in the loaded copy change.
The usual time of day, headlights and street lamps still shade these surfaces.
The campus kerb keeps its original colours.

On the fenced bend after the coast tunnel (10.3.1), the upper edge of
the lower wall used vertex colours of 0–7/255. Across both sides of the
bend, 21 vertices now rise smoothly from 36 to 46/255 over 37 m along
the Y axis. The first panel spans two solids and both copies of its seam
use 36. The vertical concrete above uses 62–85/255. The wall foot
retains its original shading. The [bend comparison](../../run_shots/jump_wall.jpg)
includes the same race times and a separate close-up because the cars
reached the fence at different times.

At the west exit of the coast tunnel (10.3.1, zone 9 and the overpass
beyond it), two identity-placed A_13 solids use a distance curve on 173
wall, vault and arch vertices. Material--3289322 contributes 33 and
Material--3289331 contributes 140. The last strip meets wall and soffit
bakes near 100 and 82. Its light falls to 26 over 40 m, then the bake
rises to 32 over 20 m at the mouth. The outside retaining wall starts
at 32–39. These are vertex codes before texture and clock lighting.
The lamp switch does not change this correction.

Set `NFS_LOCAL_PRELIGHT=off` or `0` before launch to restore all original
colours. The default is `on`. Each model must match the retail solid at its
original stream offset. A mismatch leaves it untouched and logs once per key.
The correction is disabled in Carbon.

#### Highlands road split

On the approach to the yellow barrels under the bridge in Highlands, the
concrete island and its painted bevel have grey vertex RGB of 2–14/255.
At (-314.06, 4026.10, 241.88) the concrete triangle uses vertices
103–105 with codes 3, 2, 2. The lane at (-314.25, 4026.65, 241.80) uses
49–51 with 84 throughout. Both use the reflective road shader. The
ambient term multiplies these codes. At 06:00 and 18:00 the orbit is
horizontal, so the upward-facing surface gets very little direct light.
At midnight the opposing light is high and the direct term still shows
the texture. The nearest lit ground samples have a median code of 84.
Using 84 directly gave 68.67 on the concrete against 46.49 on the lane
in the dawn calibration patches. Compensate for the different material
response with round(84 × 46.49 / 68.67) = 57. Both draws take this
value in memory. Alpha, normals, material and archive stay intact.

All three draws belong to `TRN_CT_ROAD_HIGHLANDS_01_CHOP_F6_R5`
(`31e8cd09`). Indices are local to the indicated 60-byte buffer.
Offsets start at the solid header in STREAML2RA (484658324).

| Draw | Material | Diffuse texture and key | Buffer offset | Vertices |
|---|---|---|---:|---|
| 2, lane | SPEC_TRNS_All_LA_PavementA_YL_01 | TRNS_ALL_LA_PAVEMENTA_Y (4921de2e) | 5228 | unchanged |
| 4, concrete | SPEC_TRN_OldConcrete_simple | TRN_OLDCONCRETE_SIMPLE (032ea50d) | 5228 | 82–117 |
| 7, paint | SPEC_TRN_PaintedConcrete | TRN_PAINTEDCONCRETE (7e39544a) | 13420 | 0–167 |

The offline survey used all four scenery model slots, deduplicated per
instance, and transformed positions and normals. Of 19,295 distinct keys,
24 lacked solids in the stream. Across 235,400 placed draws with effects
0, 1 or 3, excluding SHADOW, SHD_, RFL_ and RN_ prefixes, 82,897 had an
upward vertex (normal Z above .8). Require a triangle with all three
normals above .8 and a whole draw with no RGB byte above 16. That left
27 draws before correction and 25 after. For each distinct position
look for an upward TRN_ neighbour within .35 m in 3D with all channels
at least 40. This spans the bevel but excludes remote surfaces. Require
coverage of every position before transferring the median. Two draws
qualified before and zero after. The table includes all candidates
with at least two supported positions. Partial matches retain their
original shading. This first pass considers whole draws.

| Solid / draw | Mean XYZ (m) | Supported positions | Result |
|---|---|---:|---|
| 31e8cd09 / 4 | -306.6, 4031.4, 242.0 | 14/14 | 36 vertices corrected |
| 31e8cd09 / 7 | -306.7, 4031.3, 242.0 | 42/42 | 168 vertices corrected |
| 5b8e9706 / 2 | 4671.8, 292.5, 14.9 | 7/13 | unchanged |
| 42d4875f / 0 | 3904.8, 1383.9, 54.4 | 11/33 | unchanged |
| d3670e04 / 0 | 4535.3, 260.3, 17.9 | 2/22 | unchanged |
| 4401a995 / 0 | 4569.7, 425.3, 25.6 | 2/6 | unchanged |
| f7ef4a88 / 0 | 4427.9, 477.1, 34.6 | 8/12 | unchanged |

A second pass checked 466 mixed-brightness draws with fully dark
triangles under the same normal and RGB limits. Grouping those triangles
at shared positions yielded five groups with full neighbour coverage.
Vertical intersections at their centres found covering geometry in
every case. These remain unchanged. This is a geometry check, not a
screen visibility test.

| Solid / draw | Mean XYZ (m) | Geometry above the sample |
|---|---|---|
| 77c1392a / 1 | 633.7, 4187.2, 197.1 | Frat House grass |
| 1f5f083f / 0 | -621.0, 3018.5, 217.2 | Field, 2.76 m above |
| d972e608 / 0 | 4546.7, 557.4, 22.4 | House F |
| f800d6a8 / 1 | 4414.0, 503.0, 42.8 | Shop block H |
| 0783c54e / 0 | 4575.1, 579.3, 9.6 | House DL over both triangles |

**Held controls.** Race 15.1.1, BMW M3 GTR, 3840×2160 with full graphics
settings and particles disabled for matching. Lockstep 2 at 60 Hz, no AI
or traffic, dry, simulation second 28, race clock 18.31. The diagnostic
held the frame and temporarily selected each hour at the clock input.
Compare displayed Rec.709 luma in 8-bit codes. Within rows 1300–1419
take paired pixels 48–95 px inward from the first concrete pixel and
the final adjacent left-lane pixel on each row. Require both material
IDs from the same GBF3 capture. This samples both sides of the yellow
stripe along its length. A fixed pair of 48×32 patches centred at
(1200,1363) and (768,1363) also serves as a calibration check. At 15:00
the bridge shadow splits those patches, so they measure direct sun
against shade.

On the uncorrected held 06:00 pass, island/lane was 2.59/53.33.
Omitting the clock's colour blend gave 3.04/30.39. The road draws used
`world_reflect_noshadow_2_0` with ray sun enabled, so no raster shadow
map was sampled. Forcing raster gave 2.39/53.46. Opening the sun rays
gave 3.15/53.59. Disabling local ray shadows gave 2.46/53.31.
Disabling the contact blob, contact rays, headlight projection or lamp
pools separately gave 2.47/53.32, 2.47/53.32, 2.31/53.31 and 2.47/53.32.
Opening local rays and disabling road film each gave 2.47/53.32.
Rain was already zero. Substituting lit neighbour RGB alone raised the
island to 67.44 with the lane at 53.33. The corrected values below
include the material compensation.

[Old and new at dawn, noon and dusk](../../run_shots/roadwedge.jpg).
All three captures share the same camera and depth at every pixel.
Original uses retail prelight, old uses the previous corrections and
new includes Highlands. Each cell gives island / lane (ratio).

| Hour | Original | Old | New |
|---|---|---|---|
| 0 | 27.30 / 36.54 (0.747) | 27.30 / 36.54 (0.747) | 40.08 / 36.54 (1.097) |
| 5 | 8.06 / 24.25 (0.332) | 8.06 / 24.25 (0.332) | 23.41 / 24.25 (0.965) |
| 6 | 2.50 / 53.48 (0.047) | 2.50 / 53.48 (0.047) | 45.96 / 53.48 (0.859) |
| 7 | 18.82 / 42.39 (0.444) | 18.82 / 42.39 (0.444) | 41.81 / 42.39 (0.986) |
| 9 | 46.17 / 69.85 (0.661) | 46.17 / 69.85 (0.661) | 73.91 / 69.85 (1.058) |
| 12 | 63.98 / 84.28 (0.759) | 63.98 / 84.28 (0.759) | 91.80 / 84.28 (1.089) |
| 15 | 43.52 / 54.29 (0.802) | 43.68 / 54.48 (0.802) | 69.69 / 54.29 (1.284) |
| 17 | 12.33 / 28.85 (0.427) | 12.33 / 28.85 (0.427) | 28.34 / 28.85 (0.982) |
| 18 | 3.61 / 54.25 (0.067) | 3.61 / 54.25 (0.067) | 46.69 / 54.25 (0.861) |
| 19 | 8.75 / 24.98 (0.350) | 8.75 / 24.98 (0.350) | 24.06 / 24.98 (0.963) |
| Off | 63.88 / 84.10 (0.760) | 63.79 / 84.03 (0.759) | 91.68 / 84.09 (1.090) |

A separate fixed 18:00 run with rain intensity 1 gave 2.57 / 53.32
(0.048) before and 45.87 / 53.32 (0.860) after. The held sweep uses
a 06:00 base and changes only the clock input per pass, so it retains
the base exposure history. With the clock disabled, full-frame RGB
mean absolute differences at simulation seconds 16, 25 and 33 were
0.450, 0.138 and 0.145 codes. Peak individual changes were 222, 29
and 66 codes. These are separate runs, not a pixelwise identity test.
Comparing both stream readers on all 532,663,556 bytes found exactly
612 differences, all in the two sets of RGB triples above.

The seam ratios span 0.859–1.284 in the ten dry clock settings.
The separate calibration boxes give 1.002 at both 06:00 and 18:00.
At 15:00 those boxes give 2.170 (75.95 / 35.00) across sun and shade.
The seam strips give 1.284 at the same hour. Across the sweep, mean
absolute RGB change outside the insert was at most 0.133/255 in the
upper half and zero in the right road patch (x 2550–2879, y 1300–1599).

#### Daylight under overpasses

**Proven in the field.** The [Georgia pavement measurements, tables 1 and
2](https://www.sciencedirect.com/science/article/pii/S2095756426000681)
give horizontal illuminance at 10 ft intervals. These are the field columns.
The last column divides the nearest centre reading by the first reading,
3.05 m inside. The [GDOT report, chapter 5](https://rosap.ntl.bts.gov/view/dot/72845/dot_72845_DS1.pdf)
explains why the variable portal readings were excluded.

| Structure | Width × height × length (m) | 3.05 m (lux) | 6.10 m (lux) | Near centre (m, lux) | Centre / 3.05 m |
|---|---|---:|---:|---:|---:|
| Langford rail culvert | 15.54 × 4.98 × 45.72 | 3275.5 | 1568.3 | 21.3, 103.3 | 3.15% |
| GA 20 under I-85 | 50.29 × 6.20 × 38.71 | 10882.3 | 5873.9 | 18.3, 531.7 | 4.89% |
| GA 70 at I-20 | 32.31 × 5.49 × 48.77 | 7032.1 | 3078.5 | 24.4, 387.5 | 5.51% |

The [FHWA Lighting Handbook, example 12](https://highways.dot.gov/sites/fhwa.dot.gov/files/2023-05/FHWA-Lighting-Handbook_0.pdf#page=231)
allows roughly 1.5 clear heights of daylight penetration per end and more
for open sides. This guides fixture placement. It gives no minimum daylight
ratio. [Zhengzhou field measurements, §2.2](https://www.mdpi.com/1999-4907/16/4/651)
found 5.16–8.20% and 21.29–25.99% of open park light under two viaducts.
The meter was 1.5 m above planting beds. Neither study establishes a
wet-asphalt limit. The [PTB imaging photometry examples](https://oar.ptb.de/files/download/681c53db53218de84f08e902#page=39)
give 3090 and 2843 cd/m² for the driver's 20° approach field. Dividing
interior road readings by these scene averages would mix different targets.
The [iCAM06 tunnel sequence, figure 4](https://www.rit-mcsl.org/StudentResearch/CIC15_iCAM06.pdf#page=4)
shows how two renderings of one HDR frame differ. It supplies no calibrated
unlit road pair from which to infer a correction.

**Guess for a matched diffuse surface.** For illuminance ratio r at fixed
exposure, equal reflectance and equal viewing geometry, a linear camera
gives r times the reference signal. Add one stop inside and it gives 2r
before clipping. In the port at colour filter 0%, `colour_filter` in
`x360_post.m` flattens both curves and cancels adapted exposure at zero
pulse. Away from glare, blur and vignette the composite therefore preserves
the input ratio. For example, 40 input codes at 3.05 m would predict
1.96 codes near the centre of the GA 20 span. This assumes the renderer's
input scales with illuminance. Texture encoding, baked vertex RGB, fog and
wet specular reflections can break that assumption.

**Proven on the freeway bend.** Most Wanted 15.2.1, 14:00, full-detail
3840×2160, no rivals, 60 Hz lockstep, autodrive. The game reported the
same zone 4 entry and exit at 58.466 and 59.533 s in dry and forced rain.
At 58.00 s, the overhead surfaces span roughly 22–65 m forward on the
sample line. At 58.90 and 59.90 s, compare the near road at the same
screen distance as the car passes through. The two poses see different
pavement. Each cell gives median pre-treatment Y / displayed Y in codes
and linear display luminance as percent of white assuming sRGB.

| Sample | Dry | Rain |
|---|---:|---:|
| 58.00 s, 6 m before | 61.0 / 60.9 / 4.66% | 40.6 / 40.8 / 2.20% |
| Edge, 0.5 m in | 68.0 / 68.0 / 5.78% | 34.5 / 34.9 / 1.67% |
| 3.05 m in | 61.0 / 61.1 / 4.68% | 31.5 / 32.2 / 1.46% |
| 5 m in | 60.6 / 59.9 / 4.52% | 29.7 / 30.0 / 1.30% |
| Middle | 51.7 / 51.9 / 3.42% | 12.1 / 12.9 / 0.40% |
| Underside above middle, codes only | 26.6 / 25.7 | 28.4 / 27.6 |
| 58.90 s, 8 m ahead under cover | 43.7 / 43.8 / 2.50% | 8.1 / 8.1 / 0.245% |
| 59.90 s, 8 m ahead outside | 69.5 / 69.9 / 6.11% | 43.6 / 44.4 / 2.56% |

Opening sun rays at 58.90 s leaves the 8 m patch at 43.8 dry and 8.1
wet. The same control at 58.65 s lifts the separate dry shadow 55 m out
from 32.1 to 70.1. The wet loss is present before the composite. The
underside in this view does not follow the loss on the road. The [rain breakdown](#rain-under-four-bridges) below isolates the
reflection and lighting terms.

For a paired material check use `BOOT_DIAG_ROADMASK=59.8` with
`BOOT_DIAG_POSTFX_AB=3` and `BOOT_DIAG_SIMSHOTS=59.8,60.6` in the
same rainy race with rivals. In the GBF3 frame at 59.816 s, binding
170 was reflective road. Within 0.5 m of 8 m and 22 m forward, 2.6 ±
0.75 m right, with depth agreement within 0.1 m, the input/display means
were 9.55/9.57 and 40.99/40.94. Binding IDs are local to each capture.

**Proven on ten Downtown crossings.** [All 80 observations](underpass-daylight.csv)
cover the stacked ramps, the Riverfront approaches, three enclosed walkways
over the road and the elevated interchange on 21.1.1. Each row below gives
the median of ten patch medians in percent of display white after inverse
sRGB per channel. The last column is the range of individual ratios, before
rounding. A bright stripe at one depth can push a ratio above 100%.

| Hour | Weather | Sun/shade counts | Sun | Shade | Edge | 5 m | Middle | Underside | Middle / 3.05 m |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| 9 | dry | 4/14 | 3.21 | 1.36 | 1.28 | 1.45 | 1.18 | 0.87 | 33.3–155.5% |
| 12 | dry | 10/10 | 4.77 | 1.55 | 2.67 | 2.14 | 1.31 | 0.90 | 10.5–124.0% |
| 14 | dry | 3/16 | 5.79 | 1.52 | 1.46 | 1.42 | 1.96 | 0.96 | 30.7–397.8% |
| 17 | dry | 8/11 | 2.41 | 1.04 | 1.04 | 0.82 | 0.95 | 0.79 | 37.0–162.4% |
| 9 | rain | 4/14 | 1.72 | 1.28 | 1.05 | 0.97 | 0.99 | 0.90 | 19.6–156.3% |
| 12 | rain | 10/10 | 1.75 | 1.35 | 1.14 | 1.01 | 1.00 | 0.95 | 17.9–153.6% |
| 14 | rain | 3/16 | 2.05 | 1.34 | 1.07 | 0.99 | 0.99 | 1.01 | 19.0–156.8% |
| 17 | rain | 8/11 | 1.14 | 1.47 | 1.09 | 0.98 | 0.99 | 0.73 | 19.4–171.4% |

**Method and limits.** Full graphics detail, 3840×2160, particles on,
`BOOT_RACE_AI=0 BOOT_AUTODRIVE=1 NFS_LOCKSTEP=1 NFS_SIMHZ=60`, fixed
hour, `NFS_TEST_RAIN=dry` or `1`. Use the CSV simulation seconds as
`BOOT_DIAG_SIMSHOTS` with `BOOT_DIAG_LOOK_AB=raw,rtsunopen,ssaodepth`.
Wetness reached 0 and 1 respectively. The median absolute depth difference
from dry noon rounded to 0.0000 m at every pose for depths 5–75 m.

Reconstruct forward distance z from AOZ2 depth d using near × far /
(far − d × (far − near)). Multiply normalized screen coordinates by z
and the absolute inverse projection scales to get right and up distances.
Sample alternate rows and columns from (0,0). Keep surfaces with absolute
vertical change under 0.3 times absolute forward change along the image
column. The CSV split height separates road below from roof above in
camera coordinates. Entry and exit approximate visible deck limits in
metres forward along the indicated lateral strip, not surveyed dimensions.
These include stacked decks and angled approaches. Use ±1.25 m laterally
and ±0.8 m forward around 6 m before, 0.5, 3.05 and 5 m in, midpoint
and 6 m past. On the underside use ±2 m forward at midpoint.

Input, display and rays-open columns are median Rec.709 Y in codes out of
255. Linear percentages use the displayed RGB. Neither is a lux meter.
The reference columns pool the two exterior samples per crossing by hour.
Classify as shade where opening sun rays in dry weather raises median Y by
at least five codes, as sun where the absolute change is at most one.
Omit ambiguous samples. These are proxies. Small changes can also mean
little direct light. Rain uses the same locations despite cloud cover.
The two ratio columns compare each middle with these group medians.
Depth selection can include markings, kerbs, reflections and haze.

| Comparison | Field | Port measurement | Corrected |
|---|---|---|---|
| Near centre / 3.05 m, two road spans | 4.89–5.51% horizontal illuminance | Freeway bend 73.1% dry, 27.3% rain in linear display light. Downtown minimum 10.5% | No change |
| Covered / open | 5.16–25.99% across two planted viaduct sites | Freeway bend near road 40.9% dry, 9.6% rain in linear display light | No change |

#### Rain under four bridges

**Proven at the freeway bend.** The large change comes from the original
weather blend removing most of the direct light. Dry pavement here still
gets direct light in the game even though it is below a deck. Its baked
vertex RGB admits very little ambient light. The open road gets much more
ambient light and gains a reflection.

At 14:00 the matched dry and rainy frames above give 2.50% and 0.245%
of display white under cover (10.2×), versus 6.11% and 2.56% outside
(2.39×). Turning off the wet-road additions gives 0.245% under cover.
The port's PC rain path gives 0.243% **before** treatment and 0.113%
after the original colour filter. No correction. The daylight field
comparisons above do not predict a rain/dry ratio.

[All road terms and controls](underpass-rain.csv) use the same patches
as the earlier measurements. The following values are percentages of
display white, with the transfer applied to each RGB channel before
computing Y. Intermediate values answer what the signal would look like
if displayed at that stage. The game combines RGB in shader space, so
the percentages do not add.

| Freeway bend, 8 m ahead | Dry 14 | Rain 14, additions off | PC rain |
|---|---:|---:|---:|
| Texture | 3.662 | 3.662 | 3.662 |
| Texture × baked RGB | 0.056 | 0.056 | 0.056 |
| Ambient alone | 0.053 | 0.059 | 0.059 |
| Direct alone, including glint | 0.687 | 0.049 | 0.054 |
| Ambient + direct | 0.775 | 0.108 | 0.113 |
| With reflection | 0.775 | 0.108 | 0.113 |
| With fog and the shader's 2× gain | 2.493 | 0.244 | 0.247 |
| Treatment input | 2.492 | 0.245 | 0.243 |
| Display | 2.499 | 0.245 | 0.113 |

The PC weather function at 00769580 blends records via 00768EE0 and
00769190. At both fixed hours the port clock's night fraction is zero
and its directional weight is one. At the bend the direct RGB constant
falls from Y 0.487 to 0.040 while ambient including its multiplier rises
from 0.941 to 1.060. These are shader coefficients. The baked multiplier
is 0.034 under cover and 0.259 outside. Opening the ray shadows leaves
the patch under the bend unchanged in both weathers. This test does
not explain why the dry sun reaches this particular spot.

The translated PC worldreflect vertex program multiplies vertex RGB
by c8.rgb × c8.w and passes vertex alpha through. The pixel program
multiplies texture RGB by this colour, adds the shadowed sun and glint,
then adds the reflection scaled by texture alpha, vertex alpha,
twice the red channel of the specular map and c1.w (wetness).
There is no separate wet darkening multiply. At the bend vertex alpha
is zero under the bridge and 0.498 outside. The [roof map](rain-cover.md)
can set the ripple input to zero before the lookup. It has no multiplier
on diffuse light. The PC rain control removes this map too.

**Dry divided by rain, linear display Y.** The bend uses the earlier
matched pair at 14:00. The last column is the native PC rain control
in percent of white, not a fixed-hour ratio.

| Site and simulation time | 09:00 | 14:00 | PC rain, input → display |
|---|---:|---:|---:|
| Freeway bend, 58.90 s | 7.97× | 10.20× | 0.243 → 0.113 |
| Open beyond bend, 59.90 s | 1.77× | 2.39× | 2.472 → 1.681 |
| Downtown, 26.85 s | 1.08× | 4.00× | 1.129 → 0.583 |
| Downtown, 38.70 s | 3.03× | 1.62× | 0.735 → 0.356 |
| Downtown, 44.60 s | 1.48× | 3.40× | 1.134 → 0.618 |

[Freeway bend stills at 09:00 and 14:00](../../run_shots/underpass-rain.jpg)
compare dry, rain and rain with wet-road additions off. At 09:00 both
rainy versions measure 7.07/255 under the deck. With no rendering change
there is no separate corrected image.

**How to read the CSV.** Rows identify the two routes by race and
simulation seconds. On 15.2.1, sample 8 m forward and 2.5 m right at
58.90 s (under) and 59.90 s (open), split height 1 m. On 21.1.1 use
the first three midpoint masks in the daylight CSV. The dry road can
still see cloudy weather. At 38.70 and 44.60 the game reports zero
wetness but the direct coefficient has already fallen from clear sky.

A temporary Metal probe recorded the road shader's texture sample,
interpolated colour, c8 and c0, RGB before and after reflection,
fogged output, wetness, post-cover ripple input and forward depth in
half precision on alternate rows and columns. For shader medians keep
the current frame and require depth agreement to half a screen pixel
of local slope plus half precision rounding (minimum 0.1 m, maximum
0.5 m). A fixed 0.1 m cut rejected the whole second Downtown patch
at 37.5 m. There the median depth difference was 0.133 m, and opening
the sun rays gave 50.1/255 versus 49.9 from the shader. PC uses the
dry frame's depth mask and independently checked fragment depths.

* `base`, `wet_base`, `baked` and `clock` isolate the texture, the
  unchanged diffuse term, texture times baked RGB recovered by dividing
  interpolated colour by c8.rgb × c8.w, and the unit clock scale.
* Weather selects separate `sun_Y` and `ambient_Y` coefficients. These and `prelight_Y`, `wetness`, `vertex_alpha`
  and `ripple_input` are shader numbers. A ripple value of −1 means
  the ripple program is absent. Zero can mean dry or sheltered.
* `ambient` includes weather and prelight. `sun_only` is the residual
  after subtracting ambient in shader RGB from `lit`. `reflection` is
  the sum after the lookup. `shelter` repeats that value because cover
  has already gated ripple input. `fog` includes gain, transmission
  and in-scatter. The two deltas are median per-pixel changes in
  linear percentage points when adding direct light and reflection.
* `input`, `display` and `open_rays` use the full patch, including
  later shadow and scene passes. The matched columns restrict them to
  the shader sample. Code columns use Rec.709 Y out of 255. PC has no
  ray control. Use the sample counts to distinguish the two masks.

**Capture settings.** Owner graphics at 3840×2160, road reflections 3,
2× MSAA, shadows 2, autodrive, no rivals, 60 Hz lockstep. Fixed 09:00
and 14:00, `NFS_TEST_RAIN=dry` or `1`, held
`BOOT_DIAG_LOOK_AB=raw,rtsunopen,ssaodepth`. The first bend capture
with particles disabled for comparison stayed dry despite requesting
rain. Its game log and shader report zero rain and wetness and it
reproduced the previous dry values. All other captures kept particles on.
The 14:00 bend rain probe started two ticks later (0.033 s, marked
in the CSV). Use the previous matched rainy still for the ratio and
the additions-off probe for the same-pose breakdown.

The `off` rain runs use PC ripples and road reflection resolution,
original glint, cover off, film off, ray reflections off and original
car reflection height. The `pc` control also disables the port clock,
local prelight and ray shadows, uses original lighting, fog, tunnel
shadows, shadow fit and fade, PC drops and post-processing, full colour
filter and no SSAO. It uses the native race time once per route because
PC has no fixed-hour selector. The held `BOOT_DIAG_POSTFX_AB=3` input
precedes treatment. This is the PC path in the port, not an independent
Windows capture.

#### Rockport baked-light survey

The table lists candidates from all 70 L2RA type-3 polygons in file order.
The scan used the first model key from each scenery instance, transformed
positions and normals, and counted draws with at least three nearly vertical
vertices (absolute normal Z below .4) inside the XY polygon with every baked
RGB byte at offset 24 at most 12. It resolved 17,094 of 17,099 model keys.
Counts include duplicate placements and overlapping zones. The second count
includes shadow, reflection and rain meshes (SHADOW, SHD_, RFL_, RN_).
A material hit can be a pillar, kerb or prop. These are candidates for visual
inspection, not proof of a black wall. This scan misses unzoned overpasses
and faces with vertices outside the polygon, including the west extension
of zone 9. In that extension Material--3289322 has 33 of 33 dark vertices.

| Zone | Centre X, Y (m) | Ordinary / all vertices | Example material |
|---|---|---|---|
| 1 | 4336, 1511 | 0 / 138 | `ARC_Overpass_001` |
| 2 | 3967, -229 | 45 / 45 | `OBJ_Wood01` |
| 3 | 3598, 2290 | 0 / 96 | `ARC_BrickWallOldA_Graf` |
| 4 | 3330, 1078 | 18 / 36 | `ARC_CondoWall01` |
| 5 | 3514, 1081 | 0 / 14 | `ARC_ParkWallB_LL` |
| 9 | 3614, 695 | 34 / 34 | `TUNL_ARC_Tunnel_Wall_B_MM` |
| 10 | 4018, 617 | 65 / 65 | `SPEC_TRNS_All_LZ_SidewalkA_01` |
| 11 | 2838, 324 | 10 / 20 | `ARC_OverpassRoofA_RB` |
| 12 | 4157, 2433 | 0 / 222 | `ARC_OverpassRoofB_RB` |
| 13 | 3227, 352 | 87 / 87 | `ARC_ConcreteSlabWall` |
| 14 | 4166, 2499 | 0 / 119 | `ARC_TunnelTilesLit` |
| 15 | 3229, 242 | 21 / 106 | `ARC_MetalRustA` |
| 16 | 3753, 1026 | 12 / 12 | `TRNS_All_LF_CliffA_01` |
| 22 | 166, 2048 | 0 / 56 | `OBJ_BarrierCONCRETE_01` |
| 23 | 174, 1988 | 11 / 85 | `CT_Mount1` |
| 24 | 2262, 2619 | 3 / 11 | `OBJ_IP_GRANCO_BS` |
| 25 | 1693, 2109 | 60 / 60 | `Drac_Organics10200` |
| 26 | 891, 3575 | 342 / 454 | `ARC_Campus_MBWall_Conc1` |
| 27 | 1549, 4380 | 234 / 579 | `ARC_Overpass_005` |
| 28 | 744, 3675 | 0 / 10 | `glassreflect` |
| 29 | 680, 3748 | 0 / 6 | `glassreflect` |
| 30 | 780, 3671 | 8 / 43 | `SPEC_TRNS_All_LZ_SidewalkA_01` |
| 31 | 735, 3706 | 0 / 23 | `glassreflect` |
| 32 | 767, 3757 | 0 / 14 | `glassreflect` |
| 33 | 786, 3728 | 0 / 9 | `glassreflect` |
| 37 | -21, 3161 | 3 / 3 | `Obj_CT_StoneWall` |
| 39 | 1457, 2202 | 87 / 96 | `ARC_LB_OldresWall.tga` |
| 42 | 2140, 3564 | 112 / 112 | `Drac_Organics10200` |
| 43 | 1844, -380 | 0 / 165 | `ARC_Tunnel_Wall_A_MM` |
| 44 | 1754, -212 | 0 / 63 | `ARC_Tunnel_Wall_A_MM` |
| 45 | 583, 8 | 4 / 4 | `Material #3220254` |
| 52 | 1521, -304 | 0 / 127 | `ARC_TunRoofLight.tga` |
| 53 | 1810, 941 | 0 / 15 | `OBJ_GuardrailSA` |
| 54 | 1623, 911 | 0 / 76 | `OBJ_GuardrailSA` |
| 55 | 1498, 501 | 0 / 42 | `SGN_Trafficlights_Pole_Lights10012` |
| 57 | 1827, -385 | 0 / 37 | `ARC_Tunnel_Wall_A_MM` |
| 59 | 2081, -261 | 11 / 11 | `Material #3298150` |
| 60 | 1090, -537 | 14 / 14 | `treeleaves` |
| 66 | 763, -913 | 0 / 95 | `ARC_Campus_MBWall_Conc1.tga` |
| 67 | 765, -963 | 0 / 257 | `ARC_Campus_MBWall_Conc1.tga` |
| 68 | 985, -962 | 0 / 259 | `ARC_Campus_MBWall_Conc1.tga` |
| 69 | 1049, -755 | 0 / 34 | `Material #3220772` |
| 70 | 787, 206 | 4 / 4 | `16 - Default1121` |

With `NFS_DAYNIGHT_LAMPS=1` the derived flares use RGB 182,215,240 and radius 22 m and come and go
with their pack. Without lamp reflections the weight is `0.75 * (1 - d2/R2)`, capped at 0.8 total
lamp luminance before applying the lamp level `L` below. Noon and Off upload zero lamp constants.
The entire rig and its specular stay. No lamp in range uploads zero constants; Off keeps the original shader source. Diagnostics: `night_lamps: sections= lamps= street= misplaced=`
when the list changes, `car_locallight: frame= cars= lit= lamps= nearest= added= level= car= closest= at= loaded=`
on captured frames and once a second; `BOOT_DIAG_LOOK_AB=carlightoff,carlightzero` holds a shot Off and with the
gathered colour zeroed. The lamp follows cloned body/wheel light contexts through `elRotateLightContext`;
its world position is transformed into each part's local space. Check: `runtime/car_locallight_test.py`
(`--proof` for one rectangle; `--street-proof ON.png OFF.png ZERO.png` for the fixed four-box street test).
The frozen native paint source and disabled builders are byte-pinned; GPU checks compare 983,040 FP32/BGRA8
bytes against the native shaders with zero RGB or facing-away normals (zero changed bytes), while facing
normals brighten. The frozen fill re-aim control fails preservation (0.1000 becomes 0.0000).

By default, diffuse street light on paint rolls off after night exposure. The
gain stays linear up to 0.12 and approaches 0.36 under close lamps. This leaves
the ambient paint level, headlight beam and lacquer reflection unchanged.
With the default light sum Off, `BOOT_DIAG_LOOK_AB=rolloffold` renders the
same frame again with the original diffuse response for comparison.

`NFS_CAR_LIGHT_SUM=on` (MW, default Off, restart required) replaces this roll-off. It adds warm street light and
headlight RGB on paint before limiting total luminance once. It uses the road's
texture gain and keeps the lacquer reflection separate. Requires night lamp pools
and `NFS_LAMP_REFLECTIONS`. With it On, `BOOT_DIAG_LOOK_AB=carsumoff` captures
the separate limits on the same held frame.

`NFS_LAMP_REFLECTIONS` (MW, default On, `=off` or `=0` turns it off, restart required) uses the
scene's surface buffer to keep cars out of the street-lamp pool pass. Car
materials use the same lamp colour, inverse-square falloff, reach, night
level and illuminance shoulder as the world pass. Paint receives diffuse
light according to its albedo and a small Fresnel lacquer highlight from each
lamp. Street fixtures fade out over the 4.2 m above the bulb, in addition to
their distance falloff. `BOOT_DIAG_LOOK_AB=lampreflold,lampreflnolobe` captures
the previous lighting and the new diffuse contribution with the lacquer lobe
disabled on the same held frame.
Held-frame `bmwm3gtre46`, midnight, 4 m beside one isolated lamp (11.09 m to its head): Off A/B/C/D
29.157/36.895/30.551/17.131; On 47.779/36.895/42.839/17.131; zero RGB equals Off over the whole frame.
A is 29.5% brighter than B; the zero control fails the A/C gains. See the labelled
[Off/On still and crops](../../run_shots/car_locallight_additive_street_lamp_4m_bmwm3gtre46.jpg).

Moon diffuse/specular RGB 0.025/0.035/0.055, ambient 0.012/0.018/0.035 × 4,
haze 0.012/0.020/0.045, haze scale 0.15, scatter 0.05, sky/distance scales 1,
and sun falloff 8 are chosen values for visual review. An optional excluded
palette supplies the dark sky and environment fields; the public source uses
a chosen fallback and builds without that include. The optional night sky is
described below. Lamps/headlight projection (J7–J10) and grading (J11) are not
implemented here. The horizon fade's appearance still needs visual review.

With diagnostics enabled, `daynight_clock:` reports once per wall second:
hour, mode, race flag, raw career mode, held state, cumulative valid `dt` and
frame count, wrap count, largest frame dt, largest single-frame circular hour change, raw phase change outside wrap frames,
night-factor change and weighted-light vector change, plus phase, n, w and
weighted light. Sampling is entirely behind `diag_on`; the existing
`daynight:` diagnostics retain their format.

`daynight_clock_test.py` compiles the production clock, hooks and settings
registry under address/undefined sanitizers. It covers 150 s / 3600 s roam,
600 s race hold, all nine mode/state combinations, pause/slider/native writes,
process lifetime, two-process settings persistence, full-day normal and 30×
sweeps with the real sky factor/moon at midnight, and eight broken controls
including noon-wrap and dusk-phase-reset variants.

Proof: `runtime/daynight_test.py` exercises the production mix/orbit/hooks under
address/undefined sanitizers and rejects separately compiled missing-ambient
and retail-swing controls. Game proof and Off comparison are recorded below.

## Car underside

Most Wanted's `NFS_CAR_UNDERBODY=on` adds diffuse light reflected from the
road by default. Set `NFS_CAR_UNDERBODY=off` or `0` before launch to restore
the original shader byte for byte. The fill requires the day/night clock and
the shadowed car paint shader. The effect is limited to the `CARBOTTOM`
texture. Its strength is at most 10% of the diffuse texel, weighted by how
far the face points down in world space. It fades as the clock brings up
the lamps and reaches zero at full lamp strength. It does not sample the
road or use a separate light source at night.

On the BMW M3 GTR, the 65 triangles of `BOTTOM` have 79 vertices with
51/255 grey. The three light directions above a flat downward face leave
all three wrapped diffuse weights at zero. The diffuse texture still
contains the exhaust and suspension. `BOOT_DIAG_LOOK_AB=bottomoff,bottomon`
with the option enabled captures the same pose without and with the fill.
`runtime/car_underbody_test.py` checks the daylight and night limits.
On the [held jump comparison](../../run_shots/jump_underbody.jpg) at
17:00, the first pose's projected underside averaged 0.22/255 with the
option Off and 4.16/255 with it On. The exposed road to the left in the
returning chase view averaged 55.95/255 (sim 36.50, x 700–959, y 1660–1799,
3440×2160). The new underside mean is 7.4% of that reference.

In held 1920×1080 jump frames at 17:00, the sampled underside rose
from 0 to 3.28/255 on the [police sedan](../../run_shots/jump_patrol.jpg)
and from 0 to 2.38/255 on the [taxi](../../run_shots/jump_taxi.jpg).
The sill samples changed by at most 1/255. The sheets also show the
chase view and the 23:00 starting grid. These comparisons use the raw
render before post-processing.

## Night balance (Most Wanted)
The night record is the PC retail values scaled by `DN_NIGHT_LIGHT_SCALE` 6.0 (diffuse, specular, ambient rgb) and
`DN_NIGHT_SKY_SCALE` 1.5 (sky, haze), applied after the private or exported palette, so both builds get it. The scale
is set on the presented frame: headlight pool over unlit road and verge 11-21x in shown light (2.2 display exponent),
real world 6-50x; scale 3.0 with the earlier pool curve gave 57-150x. Rain streaks follow the same light level. Carbon is
unchanged. `daynight_test.py` asserts the values and fails with the scale removed (`scale_broken`) or at 3.0
(`scale_old_broken`). Held `BOOT_DIAG_LOOK_AB=nightdim` redraws a shot at scale 3.0
([numbers](render-4.md#night-pool-colour)).

## Verification

The following J2/J6 measurements predate the process clock and horizon weight;
their recorded unweighted dusk colours describe that baseline.

Base: `7e70e79c`. Premise: the original world driver calls advance `00769360`
before the view-dependent blends `00769580` (decomp driver lines 6954, 6969,
7036, 7164). The blend fills the live block each time; no later writer prevents
holding a fixed hour through these two wrappers. The original light readers
temporarily adjust colours and restore the block. Neither reader was changed.
The first neutral baseline line was phase 0.445, sun 0.475/0.383/0.183,
ambient 0.199/0.247/0.320 × 4, sun Z 0.884.

All five runs used race 15.1.1, no AI opponents, autodrive, lockstep at 60,
the X360 post chain, simshots 12 and 25, and registry overrides
`g_RacingResolution=0,g_FSAALevel=2,g_ShadowDetail=2,g_RoadReflectionEnable=2,g_RainEnable=1`.
The tool supplied diagnostics, scratch profiles and guarded termination.
Requested budget used: 5 runs / 380 seconds out of 6 runs / 840 seconds.
No crash, hang or stall artifact was reported. These are visual checks,
with no frame-time or performance claim.

| Run | Fixed T | Phase | n | Sun RGB in the block | Ambient RGB × W | Solar Z / light Z |
|---|---|---|---|---|---|---|
| 3 noon | 12 | 0.500000 | 0.000000 | 0.600000 / 0.480000 / 0.220000 | 0.190000 / 0.240000 / 0.320000 × 4 | +0.877583 / +0.877583 |
| 4 dusk | 18 | 0.950000 | 0.500000 | 0.377500 / 0.257500 / 0.052500 | 0.081000 / 0.104000 / 0.197500 × 4 | 0 / 0 |
| 5 midnight | 0 | 0.050000 | 1.000000 | 0.025000 / 0.035000 / 0.055000 | 0.012000 / 0.018000 / 0.035000 × 4 | −0.877583 / +0.877583 (moon) |

The table gives the first in-game block in each run. Every diagnostic pair
(`daynight:` and `daynight: rest`) was checked, including all before/after
fields: noon 10 records / 230 scalar comparisons (max error 0), dusk 8 / 184
(max error 5.0e-7), midnight 10 / 230 (max error 8.9e-16). The logged weather
input varies normally; the result always equals `before+n*(night-before)`.

Run 2 Off versus run 1 unchanged baseline, both sim 12: `refs_compare.check`
with its chase-frame thresholds passed at **0.07%** changed blocks (limit 3%),
largest block difference 24.0, mean 0.05. Only the intended chase capture was
selected; no other reference type was substituted.

Matched sim-12 JPEGs, 1144 × 758 including the label strip; the red player
BMW M3 is visible in each:

- [Noon](../../run_shots/daynight-noon.jpg), 145,945 bytes.
- [Dusk](../../run_shots/daynight-dusk.jpg), 109,418 bytes.
- [Midnight](../../run_shots/daynight-midnight.jpg), 72,260 bytes.

Offline math: 2,323 mix scalar checks, maximum error 5.96e-8; 14,297 numeric
checks including orbit and actual wrappers, maximum error 1.20e-7. Missing
ambient fails by 0.00178000331; the retail swing control gives midnight
sun Z +0.137284 instead of −0.877583, error 1.014867. The exact production
source also compiles and passes with the private palette absent from the
include search path.

The impacted selection plus Brightness ran through the offline test tool:
**107 PASS, 0 FAIL, 3 SKIP**, including daynight, lighting options, Brightness,
switches, image isolation and publication checks. Skips: the nested-sandbox
scratch proof (nested sandbox unavailable), prebuilt-install and packaged
release-artifact checks (packaged Setup materials unavailable). Source registry
and build/suite registrations were added as directly required integration.

Both game runtimes and the public target build. The recompiler reports zero compile errors and
389 covered hooks/inline dependencies. The second-image link uses 42 units;
its isolation audit reports zero original-image reads/writes, forbidden
constructors or guest collisions. All 81 generated second-image C sources
retain their pre-build SHA-256 hashes. No second-image hook, source, or data
was edited. Visual approval of the chosen moon/ambient palette remains open;
lamps J7–J10 and clock policy/continuity J12 remain unproven.

## Night sky (J6)

With `NFS_DAYNIGHT=on` (the default; the sky reads the switch by the clock's
rule, on unless `0`/`off`), the Most Wanted sky base pass blends by the night
factor `n` toward the night sky recipe decoded from the later game's sky
effect; the two cloud-overlay passes fade their alpha by `1-n`. Noon keeps the
original base output and overlay alpha. Off uses the original shader sources
and makes no extra texture binds. The diagnostic-only solar polygon hook
forwards every sprite unchanged.

The optional source is `SKY_NIGHT_CLOUDS_02` (`bc6f56d9`), a 256×256 record
in `GLOBAL/GLOBALB.BUN`, TPK `GLOBALTEXTURESPC`, offset `0x63ed00`. It is
encoded data, three planes in one texture: **alpha = cloud density, red =
cloud shading, green = the moon's face** (blue is not read). The recipe, with
every constant as decoded from the effect's pixel program:

- dome colour falling to zero at the zenith: `(1 - z/7000) x night sky colour`;
- moon: green plane, projected flat about the moon position, times
  `glow^1.7`, `glow = min((d x 0.000477)^-0.57, 0.915)`, tint (0.99, 1, 0.92);
- clouds: density `a` = alpha x a fade toward the horizon, tiled 2.77 times
  and scrolled along (-0.14, -0.28); the sky shows through `1 - a`; cloud body
  `a x red^2 x 0.34 x (1 - glow)^4`; moonlit rim
  `smoothstep(glow x 0.357) x 200 x (a (1 - a))^3.07`.

The recipe needs the dome-local position, which the original vertex program
does not pass on. The base pass's vertex program therefore writes the view
ray (position minus `LocalEyePos`) and the game's cloud scroll into its unused
texcoord4. Four things are this port's choices, because the source dome mesh,
its clock rate and its tone chain are not decoded: the ray is placed on an
ellipsoid (height 7000, radius where the decoded cloud fade ends) with a
planar cloud coordinate; the scroll clock is Most Wanted's cloud scroll; the
moon stands on the lighting model's moon bearing at the decoded distance
(the source fixes it at (-50000, 60000, 30000)); the level is set so the
decoded dome colour equals the J2 night sky colour. The source's fog term is
not applied.

`runtime/build.sh` invokes the generator in `daynight_sky_test.py` before
checking build freshness. It writes pixels and a source/decoder digest manifest
only to `recomp/out/daynight_sky_private.inc` and `.json`. The texture is uploaded
once as RGBA8Unorm and bound directly to fragment texture/sampler **14**, with
`n`, the night sky colour, the moon position and the level in fragment buffer
**6** (two vectors). The renderer passes its Metal device explicitly; its
recording encoder does not expose a device getter. The texture/sampler binding
cache is invalidated for slot 14 after use. Binding and night-draw counting
require the selected shader to contain the replacement inputs, so a failed
replacement compilation retains the original fallback.

Missing source files or a missing named record remove the generated include.
Without it, and in every public build, the port draws the picture itself at the
first bind (`own_sky_pixels`, 256x256): wrapping noise for the clouds, and the
Moon's seas placed by their real latitude, longitude and size. Until 4.16.0 a
player's build had no replacement sky at all: no dusk colours, no moon. A stale
private include cannot enable the authored texture in a public build. The held
look variant `ownsky` shows a player's picture in a private build. No new switch is
introduced, and the second game runtime does not link this unit.

The solar producer at `00503830` queues only the two type-21 sprites. It now
returns without queuing either when the existing night factor exceeds .001;
Off and daylight delegate to the original producer. Other flare producers,
including lamps and headlights, and the shared render parameters are unchanged.
The `006BE750` hook counts submitted type-21 polygons; `daynight_sky_bind`
counts actual renderer draws within that context. These original counters
include **every view**, without any position test. Separate `moon_flare`
diagnostics count all flare types 0..31 whose polygon centres are within five
degrees of the moon ray in primary view 1. They count submissions/draws, not
visible fragments or texture alpha, and do not test oversized off-centre
sprites for overlap. Both counters log every 30 frames when a sky was drawn.
The bearing fixture accepts 2/2 aligned polygons (headlight type 3 and solar
21), rejects 2/2 opposing polygons, and rejects a broken cutoff (0/2 aligned).

The moon bearing uses the phase and the light's projection onto the orbit's
horizon bearing (azimuth at time-of-day offset .0c). Float phase can round to
an endpoint on either side of sunrise/sunset, so a Z threshold alone cannot
identify the light. The horizon projection distinguishes the sun from the
opposing moon at those endpoints. The 24 h sweep covers 432,171 samples with
fine steps at 05/06/07/17/18/19 h and adjacent representable hours, across
three azimuths and tilts. Maximum angular error is 2.83583403e-6 degrees at
1.657 h. Restoring the original flip decision gives 180 degrees and 18,000
wrong bearings just before 06:00 and after 18:00 (outer sampled hours
5.99999001 and 18.00000999). Disabling solar suppression also fails the
offline producer check; its 98 half-hour/diagnostic cases preserve the ABI
and the Off path.

Offline proof (`daynight_sky_test`): 2,441 orbit/diagnostic checks, maximum
factor error 5.52e-7; 36 Metal float comparisons per fixture at `n=0/.5/1`
against an independent reference of the decoded arithmetic, maximum error
1.47e-5 (limit 1e-4). Cloud density read from the green plane (the earlier
fault) fails by 0.074; a disabled base blend fails by 0.286; constant-one
cloud alpha fails by 0.5. Missing texture preserves the original shader and
makes zero binds. An encoder device-getter mutation is rejected.

Game proof: race 10.3.1, no opponents, autodrive, null audio, lockstep 60,
fixed hours, still at sim 30 s, sky box x690-775 y160-280 of 1144×720.
Luminance, mean RGB and standard deviation of the box; draws are sky /
night / sun-flare per frame:

| Hour | main | green-plane version | this version | draws (this version) |
|---|---|---|---|---|
| noon | 93.1, 81/96/102, 10.8 | same | same (0.00 % of blocks differ) | 12 / 0 / 0 |
| dusk 18:00 | 21.3, 17/22/30, 12.6 | 15.3, 11/16/25, 6.3 | 18.7, 16/19/24, 6.3 | 12 / 4 / 0 or 1 |
| midnight | 10.2, 10/10/10, 13.3 | 9.6, 5/10/19, 0.5 | 16.3, 16/16/18, 2.3 | 12 / 4 / 0 |
| Off | 88.4, 77/91/97, 10.7 | same | same (0.30 % of blocks, limit 3 %) | 12 / 0 / 0 |

Midnight now shows soft cloud cover with gaps instead of a flat fill; the
cloud structure is fainter than the original cloud band that main keeps
(std 2.3 against 13.3 in this box). Open questions for the eye: the level and
contrast of the night clouds, the moon's place, the dusk blend.

Open sky (race 21.1.1, still at sim 20 s, midnight, box x700-900 y60-230):
main 2.4, 2/2/3, std 2.9 (black sky with the original cloud band); this
version 9.5, 8/10/12, std 2.6 (soft cloud cover, blue gap band above the
horizon, brighter toward the moon's side).

At 04:30, race 15.1.1, no AI, autodrive, fixed hour, lockstep 60 and full
detail, the first 104 fixed-night samples at frames 180..3270 give:

| Counter (frames with a nonzero count / 104) | Suppression off control | Fixed |
|---|---:|---:|
| Original solar GPU draws, all views | 104 | 0 |
| Original solar polygon submissions, all views | 104 | 0 |
| Primary-view flare centres on the moon bearing, any type: GPU / polygons | 0 / 0 | 0 / 0 |

The producer's two exclude-view masks, `0x000000fe` and `0x00fc00f6`, both
exclude primary view 1 (`RenderSunAsFlare`, 00503830). The old all-view counter
therefore did **not** establish that a sprite covered the main-view moon.
This counter does not cover the independent screen-space SunInfo producer
`006D04E0`. Its four additive quads are now suppressed by a second night-only
hook (return plus one argument, `ret 4`). The 04:30 type-21 comparison alone
did not isolate this producer; the matched 04:00 draw sequence below does.
The earlier 45/104 count remains unreproduced. The fixed count run also sets
`g_OverBrightEnable=0`; the suppressed run with overbright on and a draw dump
has 0/93 periodic samples before entering a sky-free section. A menu-preset
run paused before its requested simshot and is excluded from the still proof.

**Washed face: decoded input and per-pass isolation.** In the sim-25 sky draw,
base pass `IDI_SKYBOX_FX/world/p0`, draw 4217966, the moon ray projects to
(1962.39, 663.34) in the raw 3840x2160 target. Drawshot 4217973 shows the disc
and upper face **before scenery and post-processing**. At (1930,640), the
shader equation predicts (0.94854, 0.95522, 0.93657); the capture is
(242,244,239)/255. The decoded cloud-rim term supplies 0.62822 of each
channel. At the nearby bright face pixel (1950,670), it supplies 0.68659;
total shader RGB is (1.05237,1.06009,1.03899), already clipped by the scene's
8-bit target. This is the moon, rather than a surviving solar sprite.

At the projected centre (1962,663), sky RGB is (249,251,246)/255. Its four
bilinear green texels are 249/251/250/254: **max 254, mean 251**; sampled green
is 0.98543 at UV (0.49620,0.49648). The complete green plane is 228..255,
mean 250.66884. The sampler reads encoded data as RGBA8Unorm, without an sRGB
conversion. The strong rim (0.63492 at the centre) and near-white face input
leave little face contrast. Evaluating only removal of that rim in the same
shader equation moves centre luminance **0.98250 -> 0.34758**; rim contrast
**0.20754 -> 0.17695**. This arithmetic isolation is not a rendered rim-off
run; it does not show a corrected face. The recipe, including the rim's gain
200, matches the decoded source; its emission level is the chosen night-sky
green / .04, which is 1 here, versus the source's nominal output level .5.
The previous shared emission level `.5 * night.sky[1] / .04` prevents this
clipping but leaves a dim moon. The current optional look separates moon
emission (`3.2 * night.sky[1] / .04`) from cloud/rim emission, which stays at
`.5 * night.sky[1] / .04` (equivalently `12.5 * dn[0].z` in the shader).
After cloud occlusion and rim addition, a hue-preserving sky-only shoulder
maps the maximum channel `p > .7` to `.7 + .25 * (1 - exp(-4 * (p - .7)))`,
then scales RGB by that value / `p`. It is continuous with slope 1 at .7 and
approaches .95, so bright configurations keep headroom in the unorm target.
This is a chosen port look, not an X360 night-moon recipe. Day-night remains
Off by default; Off forwards both solar producers, returns before texture
binding and preserves the original n=0 shader output byte-for-byte.

For the held post passes below, centre is (1962,663), rim is (1962,605),
Y = .2126 R + .7152 G + .0722 B in byte units, and rim contrast is
(Ycentre - Yrim)/(Ycentre + Yrim). Each variant holds the same sim-25 frame;
the equilibrium exposure override is 1.986 instead of 4.590 (`postfx.log`,
frames 1674..1685; `x360_post.m` builds exposure as
`2 * middle_gray / (adapted + epsilon)`).

| Held post pass | Centre Y / 255 | Rim contrast |
|---|---:|---:|
| Normal | 241.9278 | .069708 |
| Bloom removed | 255.0000 | .101264 |
| Tone curve removed | 255.0000 | .000000 |
| Adaptation replaced with equilibrium exposure | 99.9278 | .029906 |
| Entire composite bypassed (scene input) | 255.0000 | .057273 |
| Speed blur removed | 242.9278 | .047519 |
| Depth of field removed | 239.9278 | .086928 |
| Local curve averaging removed | 243.9278 | .044605 |
| Vignette removed | 243.9278 | .045730 |
| Fixed-pixel curve averaging | 237.9278 | .112041 |

Exposure produces the largest centre change among the rendered single-stage
post controls (**241.9278 -> 99.9278**, contrast **.069708 -> .029906**), but
flattens this rim measurement and does not restore face detail. Bloom removal
and the identity tone curve worsen saturation. With the PC chain, the registry
overbright comparison is **255 -> 254**, contrast **.306023 -> .140237**;
these are matched sim-time runs, not a held-frame pair, and the held X360
baseline itself drifts by 2 luminance bytes between runs. Overbright off does
not recover the face. These earlier 04:30 controls are confounded by the separate solar screen
stage in their scene input. No global post shader or exposure change is made.

**Final-frame moon proof (04:00).** Race 15.1.1, no AI, autodrive, fixed
hour, lockstep 60, full-detail registry and sim 25 s. The moon is wholly in
open sky above the hillside and between the trees. The 3440x2160 captures
have identical recorded sky projection, light vector and cloud scroll
(.499006); the projected centre is (1635.63, 462.44).

Draw 4162702 still contains the grey disc; by 4162745 the SunInfo screen
quads have covered it in yellow. The intervening `006D04E0` reads SunInfo and
SunTextures and draws four additive quads through `006D1260` (return site
`006D090F`), before the X360 composite. This identifies the dominant halo
producer; changing bloom threshold, sky haze or adaptation is unnecessary.
A first screen-suppressed capture with shared gain .85 was still dim
(inner-face mean Y 95.09 moving / 106.26 held), so the final gain separates
moon from clouds and applies the bounded shoulder described above.

Measurements use Y=.2126R+.7152G+.0722B in byte units, on the full-resolution
PNG, before JPEG resizing. The face projection gives radius
`rho = length(2 * (moon_uv - .5))`: face SD uses rho<.7 (6,611 pixels), disc
mean/clipping uses rho<1 (13,493 pixels), inner ring .85<=rho<.95 (2,433),
outer ring 1.05<=rho<1.15 (2,974). Edge contrast is inner mean minus outer
mean. The masks are identical before/after and contain no terrain or trees.

| Final-frame measurement | Shared gain .5 + screen SunInfo | Moon 3.2 / clouds .5 + screen SunInfo suppressed |
|---|---:|---:|
| Moving final: disc-edge contrast | 13.5175 | 19.0891 |
| Moving final: face SD(Y) | 27.6863 | 21.1028 |
| Moving final: disc mean Y | 143.3347 | 176.3977 |
| Moving final: inner-face mean Y | 148.2114 | 182.5226 |
| Moving final: clipped share (any RGB channel=255) | 0% | 0% |
| Held normal X360 final: disc-edge contrast | 15.5585 | 23.0910 |
| Held normal X360 final: face SD(Y) | 26.0031 | 9.9609 |
| Held normal X360 final: disc mean Y | 149.6157 | 190.6548 |
| Held normal X360 final: clipped share | 0% | 0% |
| Broken constant-white face SD(Y) | 0 | 0 |

The held normal view runs the complete X360 composite, with no stage
bypassed; it exposes the facial markings without the moving capture's
remaining temporal softness. The old high SD includes uneven solar glare
and is not evidence of better face detail. The JPEG includes **both final
views**, plus wider sky; no isolated pre-post image is substituted for a
final frame. [Before/after](../../run_shots/moonface-0430.jpg): 1920x1980,
376,531 bytes. Its retained filename refers to the previous 04:30 proof;
the current labels and measurements are 04:00.

Three guarded runs / 490 requested seconds were used. Capture-induced
warnings were retained: before hang_1/stall_1 at frame 1686, candidate at
1675, final at 1686; all resumed (last frames 11480 / 5652 / 7323). Current
hang stacks are PNG encoding / diagnostic GPU readback, not a new game
hang. The earlier main-gain and half-gain runs each had hang_1 and hang_2
beginning `hang: no frame for 5 s after frame 1673` / `...1675`, with
`frame 1673` / `frame 1675` next; their stall_1 lines were respectively
`stall: no frame for 500 ms after frame 1673 (528 ms since it)` and
`stall: no frame for 500 ms after frame 1675 (535 ms since it)`. Those
stacks are also in `diag_png` / `save_png` / PNG filtering. These are the
known heavy draw-capture stalls, present on main as well.


## Process-clock verification (J12a)

The clock fixture runs 1,116,283 numeric checks under address/undefined
sanitizers. A race holds exactly for 600 s; 150 s of free roam advances 1 h,
and 3600 s completes a day. Both 216,001-frame normal-rate and 7,201-frame
30× sweeps include the frame after midnight. Circular T, raw phase outside
midnight, n and weighted light stay within slope × step × 1.05 limits.
Each sweep has exactly one midnight reset with phase .949999988 to .050000001,
n=w=1 and real sky factor 1 at both endpoints. Real sky moon steps are
2.4334558 / 73.0130341, below 2.55543255 / 76.6629765 at 150 / 5 s/h.
All eight broken controls fail: no-freeze, no-weight, no-wrap, ignored-career,
event-identity, pinned-base-driver, noon-wrap and dusk-phase-reset. The last
two fail the phase rule itself: noon phase .949999988 to .500008285, n 1 to 0;
dusk raw phase step .899991632 exceeds 8.75e-6. The real settings registry
saves/reloads fixed 15.75 in two fresh processes.

The latest accelerated guarded run logs 29.343000592 h of advancement in
153 clock records, all race=0/career=2. It crosses both handovers and one
midnight with phase .949999988 to .050000001, n=w=1, and sky n=1 on both
bracketing records. Max T/phase/n/weighted-light steps are
.0108888894/.000604167581/.0034712553/.0125086108, all below the bounds
scaled by max dt=.0544444472. Whole logged sum_dt/wall=.999299049851.

The latest normal-rate sunset run has 127 consecutive held=0 records,
spanning 127.546759 s with rate error 3.4e-10 h against summed dt/150.
Its first interval of at least 60 s spans 60.133734 s, with error 2.53e-10 h
and sum_dt/wall=.968586511890. All step bounds pass, including 18:00.
Whole logged sum_dt/wall=.985070134154. Both runs have no crash/hang/stall
artifact. These ratios describe clock inputs; no performance claim is made.

Earlier guarded race proofs remain: Cycle has 41 records at T=11.304499626,
spread 0; Fixed midnight has 38 records at T=0 exactly, raw career mode 0.

Lapse stills use the nearest 300-frame captures; the footer reports approximate
interpolated time. The player BMW M3 GTR is visible in each:

- [Dawn, about 06:09](../../run_shots/dnclock-lapse-06.jpg).
- [Noon, about 11:55](../../run_shots/dnclock-lapse-12.jpg).
- [Dusk, about 17:45](../../run_shots/dnclock-lapse-18.jpg).
- [Midnight, about 00:03](../../run_shots/dnclock-lapse-00.jpg).

The earlier live no-freeze control drifts .227212966 h against a .2 h
rejection threshold. The latest noon-wrap control also fails as intended:
phase .949999988 to .500162482 and n 1 to 0 at the alleged wrap, while the
next sky record switches to n=0. Its largest circular T step is 11.9975 h.
Production source is restored byte-for-byte and rebuilt after the control.
The latest three runs use 690 requested seconds, with no crash/hang/stall
artifact. The four older lapse pictures remain reference captures.

Live career-event handover, online races, the other game, a 10-minute soak,
frame cost and visual approval remain unproven. The feature remains Off.

## Optional lamp bake

The combined-world builder also has an independent `--street-lamps` option,
**Off by default**. It appends Carbon-native type-6 position markers to the
imported Rockport lamp solids on every referenced LOD, including C. Markers
follow each LOD's bulb geometry and pivot; the wall lamp uses its globe mesh.
Solids without a named luminous draw use the existing upper-arm geometry recipe.
No native Palmont solid or lamp bytes change. Without the option the builder
keeps its existing output byte for byte.

The option also clears only bits 0 and 1 of the affected imported scenery
models' word at +60. Carbon's native eligibility function uses these as a
lazy marker cache; the source hash in that word can falsely cache "no markers"
(Cb: `925F2389`, repaired to `925F2388`). The checker rejects stale cache bits,
restores only their independently read source values, then verifies provenance.

Build a separate overlay with `tools_snapshot/worldmerge/c1_world.py
--street-lamps` and select it through `NFS_CARBON_TRACK_OVERLAY`. Keep the current
overlay for comparison. With `NFS_DAYNIGHT=on`, the existing scene-flare clock
suppresses the new lamps at noon and gives full strength from dusk. With the
clock off they follow Carbon's retail behavior. This adds native glow flares;
it does not generate road illumination or change lamp textures.

Independent coverage is 120/120 imported bulbs in coast row 1833, compared with
0/120 without the option, and 69 referenced LOD solids across 2,558 named lamp
placements. The densest imported row, 1203, has 265 imported and 365 total
C-LOD markers available before culling; the native scene allocator caps at 300.
That loaded-row upper bound is not a simultaneous flare count. The independent
checker validates marker identities, positions and LOD coverage before stripping
only their exact suffixes and running the unchanged world provenance checker.
The native marker producer/iterator/allocator and clock submission path have
offline missing-C, missing-pivot, daylight and capacity controls.

The [comparison sheet](../../run_shots/c3coast_rockport_lamps_sheet.jpg) shows
matched Rockport midnight Off/On near node 784, unchanged Palmont near midnight,
Palmont noon and Rockport daylight. The exact Rockport noon still is pending:
the sweep reached that city at about 16:00. No street flares were submitted
in either daylight city capture. Appearance remains under review, default Off.

`NFS_DAYNIGHT_LAMPS` (On by default; `off` or `0` disables; restart required) derives
Rockport street lamps from the player's track. It finds the bulb centre in
each lamp solid's luminous material, or the upper arm tip if the solid has
no luminous material. Each loaded lamp-post instance places that point using
its mesh LOD hash and scenery transform. The same point feeds the native
section flare, motion streak, and the car's local-light list. Flares unload
with their scenery section and fade with the day-night lamp level. Existing
authored section flares take precedence. Private packs remain a fallback for
sections with no derived pack. Public builds require only the player's track.
`BOOT_DIAG` reports `night_lamps: meshes= scan_ms=`, section placement costs,
and `daynight_lamps: lamp_drawn= level=` on sampled frames.

The Rockport source census matched all 2,558 bulb placements across 284
scenery sections and 69 referenced mesh LODs against the geometry recipe.
An isolated warm-cache extractor run took 21.26 ms to read the mesh anchors
and 8.21 ms total to place those sections (0.12 ms peak per section). These
times cover extraction and pack encoding with a fixture allocator.

In public race 21.1.1 at midnight, the original build drew zero street
lamps. The streamed list drew 16 at frame 2100 and supplied one car light
17.81 m away. At noon a frame with 58 queued street lamps drew zero and
the car light level was zero. The full-detail [Off/On still](../../run_shots/mw_streamed_night_lamps_off_on.jpg)
uses the same race at 30 seconds of simulation in the public build.

`NFS_DAYNIGHT_BAKE=/path/to/bake-folder`, with `NFS_DAYNIGHT=on`, enables
linear RGBA8 lamp colours on original static world buffers. Restart after a
change. The folder must contain a validated `index.json` and its DNBK section
files. An unset switch or unavailable index keeps the original shader sources
and buffer bindings. This option is Off by default.

The index generator validates mesh order, counts and position SHA-256 against
the original stream, then splits colours at native vertex-buffer boundaries.
Runtime verifies the section file digest, headers and indexed colour ranges,
and matches each buffer's position digest and vertex count. Missing, truncated
or mismatched data binds a zero stream. Linear RGB is added to the ambient-lit
colour after its day vertex-colour multiplication, scaled by the live night
factor and `DN_LAMP_STRENGTH` (initially 1). There is no occlusion.

Sections upload on first use and remain cached for the process; GPU colour
storage is exactly four bytes per vertex in those sections, up to the city
bake's full size. Buffer lookups are cached by Metal buffer identity and guest
write generation, size, stride and address. Diagnostic capture-frame lines
report bound/missing/mismatched draws; section lines report vertices, bytes and
cumulative bytes held. Production binding and the index parser have offline
order, key and truncated-file controls. A parked 21.1.1 capture with bake-projected
40x20 road rectangles measures 2.0835x midnight pool and pool/dark gain, unchanged
dark-road luminance, and 0% noon difference. A midnight zero-night-factor control
fails both gain thresholds. The material profile preserves wet-road coordinates;
unlit road interiors outside the rectangles remain pixel-identical. Appearance
remains under review.

## Car lamps (J7b)
Retail lights every car's headlights during ordinary racing (`PVehicle::OnTaskFX` 006703B0 turns them on every tick). With
`NFS_DAYNIGHT=on`, `daynight_lamp_level()` (`daynight.c`) gives L = min(1, 2 × lamp_night): 1 from 18:00 to 06:00, 0 from 07:00
to 17:00, 1 whenever the clock is not driving. `daynight_carlamps.c` (from `mirror.c`'s `f_00505380`, call site
0074323A only) scales the L/R headlight flares and the unbraked L/R tail flares by L and skips them at 0; braked tail
lamps, reverse and cop lights stay retail. See the start-grid exception below. The headlight projection (`headlights.m`) scales lamp strength
by L and prepares nothing at 0. Lamp textures stay `_ON`: none of the 92 retail car packs carries the
`<car>_KIT00_HEADLIGHT_OFF` / `_GLASS_OFF` textures (one `BMWM3_STYLE03_HEADLIGHT_OFF` only).
BOOT_DIAG: `daynight_carlamps: frame=N L= head_in= head_out=` on each captured frame; check
`runtime/daynight_carlamps_test.py --proof`.

With the clock driving at night, `NFS_HEAD_GLOW` (F10 Lighting > Headlight glow, default on,
`off` or `0` restores the prior sprites) reuses the two direct type-0 polygons for a bulb and glare.
`flare_streaks.c` dispatches the car call site to `daynight_head_poly` before
the world streak switch. Main and mirror use the marker direction, fading
from cosine 0.9 to zero at 60 degrees. The core is 15 cm across with a
2.6 projection-pixel minimum. The depth bias toward the camera is 8 cm.
The existing damage and visibility tests run first. The bulb uses the centre
of the existing flare texture. No vehicle material or road reflection changes.
`BOOT_DIAG_LOOK_AB=headglowoff` captures the prior sprites on a held frame.

Proven in a 3840×2160 midnight lockstep capture, race 15.1.1, frame 8556.
All direct calls below reached 00505380 from 00742950 at strength 1 with
on bits 7 and broken bits 0. Values are left/right, distances in metres,
angles in degrees. Widths estimate projected quad sides from the submitted
vertices and focal length before clipping. A zero means no visible colour.

| View and world ID (hex) | Distance | Angle | Retail result |
|---|---|---|---|
| Main player 1000001 | 1.81/1.86 | 147.47/145.16 | facing away, transparent black, 0 px |
| Main racer 1000002 | 170.16/170.10 | 176.90/177.32 | facing away, transparent black, 0 px |
| Main traffic 10000aa | 30.03/30.13 | 5.34/7.19 | both submitted, 60.2/60.1 px at alpha 0 and 25.3/25.3 px at alpha 86 |
| Mirror player 1000001 | 1.86/1.94 | 165.67/158.15 | behind camera, no submission |
| Mirror traffic 1000008 | 200.90/200.85 | 3.03/2.76 | beyond 200 m, no submission |
| Mirror traffic 1000049 | 287.35/287.58 | 169.40/169.16 | beyond 200 m, no submission |

Proven on that held pair, the 8.6 px cores and 43.1 px glare raised peak
8-bit grayscale around the markers from 155/148 to 208/207. At 10 m
(frame 8593) peaks rose from 192/141 to 222/236. At 60 m (frame 7328)
85/68 rose to only 123/118. Some other 30 m pairs also missed 200.
The first retail layer is transparent and the second is dim. The held pair
shows the existing draw path reaches the screen. The separate contributions
of depth, motion blur and exposure have not been measured.

#### Start grid

Proven in PC code. During a cinematic, 00742950 starts both headlamps
at zero and the unbraked tails at 0.5. It skips nonpositive strengths
at 007431BB, before the sprite code sees the marker. X360 824DF658
uses the same zero-initialisation branch, marker hashes and on/damage
overrides at +1630/+1634. Guess for an actual X360 grid shot: dark if
the cinematic supplies the same zero bits. No console frame was measured.

With the night clock and `NFS_HEAD_GLOW` on, the main scene uses retail
`ForceHeadlightsOn` during IntroNis01–10, identified by the scene hashes
at 00913F3C with stride 12. Preparation in `headlights.m` starts the
override before the existing player projection. The direct vehicle flare
pass ends it in `traffic_headlights.c`, even with traffic lighting disabled.
The next preparation clears a pending override if that pass was skipped.
Damage still wins. Automatic high beam stays reset during the intro as
on the original unlit grid. The existing direct sprites use full texture
coordinates, 13 and 34 cm widths and 14 cm bias for the close shots.
Their gain is smoothstep from cosine 0 to 0.70. The ordinary race and
mirror settings above are unchanged. `NFS_HEAD_GLOW=off` also restores
the original grid. For held comparisons use
`BOOT_DIAG_LOOK_AB=gridold,gridnew,repeat,headlightoff,trafficoff`.
Only `gridold` disables the grid change alone.

Proven in 4K 60 Hz lockstep, Highlander tunnel, 10.2.1 dry midnight.
IntroNis07 ended at sim 6.57 s in the baseline trace. All four cars
had +1620/+1624 = 0/0, so all eight direct calls were skipped. With
the override, all eight reached 00505380 at strength 1. All three
rival beams were already submitted. The player projection rejected
both unlit markers at +1620 and now admits both. At countdown and
after release, all four were 7/0 and submitted beams and direct calls.
The main camera sees the backs of the lamps there.

Proven trace samples below show the angles in degrees for the two markers
in list order. Parentheses count markers reaching the forward-facing bulb
edit after visibility tests, before depth testing. IDs are hexadecimal.
The camera mover changed from 894F70 to 894CC8.

| Frame / sim s | Player 1000001 | 1000002 | 1000003 | 1000004 |
|---|---|---|---|---|
| 1254 / 2.917 | 50.8/64.5 (2) | 45.2/14.2 (0) | 74.1/76.9 (2) | 80.5/81.7 (2) |
| 1302 / 3.583 | 44.4/60.4 (2) | 45.7/16.7 (0) | 72.0/75.3 (2) | 79.4/80.8 (0) |
| 1422 / 5.317 | 75.3/79.0 (2) | 32.9/53.7 (1) | 81.8/83.0 (2) | 84.3/84.9 (2) |
| 1464 / 5.867 | 70.2/75.7 (2) | 30.4/39.8 (1) | 79.9/81.4 (2) | 83.2/84.0 (2) |
| 1548 / 7.017 | 167.1/167.9 (0) | 147.7/156.1 (0) | 155.2/147.8 (0) | 136.2/130.8 (0) |
| 1776 / 10.717 | 168.5/169.4 (0) | 136.7/147.3 (0) | 160.1/153.7 (0) | 128.2/123.1 (0) |

Guess for missing forward polygons: the retail visibility test in
00505380 clips the near and far edges of the camera, including a
negative-depth marker on 1000002 at frame 1254. Individual rejection
branches inside 00505380 were not instrumented.

Proven on held pairs. The BMW's 21×21 grayscale means near 45° (sim 3.55,
1796,1131) and 70° (5.85, 1158,1057) rose from 4.5 to 239.4 and 1.6 to
233.5. The green rival at 2.95 (434,1175) rose from 56.5 to 203.4.
At 2.40 the lit road ahead (31×31 at 1120,768) rose from 142.3 to
194.7, with 142.2 without the player beam and 92.4 without rivals.
At 7.10 the road at 2096,1232 was 129.8 both ways. Tail samples at
1600,928 (2.40) and 2000,1072 (4.40) were unchanged at 35.2 and 17.3.
Whole images were not bit-identical. Mean absolute RGB differences
at race 7.10 and noon 5.32 were 0.0273 and 0.0172 of 255, versus
0.0271 and 0.0395 between unchanged repeats. Continuity across the
camera cut and GPU cost remain unverified. A separate 15.1.1 rival
shot used IntroNis01 and mover 894F70, also with zero bits, rear-facing
lamps and a visible change to the pool. That run used raster fallback.

Approximate clip matches by camera, with both halves from the same held
simulation frame: [1.8 s](../../run_shots/gridlamps-1.8.jpg),
[4.2 s](../../run_shots/gridlamps-4.2.jpg),
[6.0 s](../../run_shots/gridlamps-6.0.jpg).

In Most Wanted, automatic high beam dips for tunnels, street lamps and traffic.
Each signal holds the beam low for 1.5 s after its last detection. Once all holds
expire, conditions must stay clear for another 0.5 s before the 0.4 s rise begins.
The dip takes 0.2 s. See `runtime/autobeam_test.c` for the tunnel replay.

### Player headlight foreground in Most Wanted

`NFS_BEAM_NEAR=on` or `1` enables foreground fill after restart. Default Off.
The soft night beam uses the brighter of the existing projection and an
estimated dipped lobe inside 8 m. Both use the same horizontal rolloff,
incidence, attenuation, lamp colour, shadow filter and exposure curve.
Below the 15° shadow map the fill samples the last row. **Guess.** A low
obstacle visible only below that row can be missed. Widening the map instead
darkened a 53 m sample by 38.14% in the first trial.

**Proven on the held 4K frames.** [Centre strip by pass](../../run_shots/beamnear_terms.jpg)
uses depth and the lamp view, 0.5 m bins centred 0.65 m inboard of the first
lamp, ±0.55 m wide, normal alignment above 0.85. Gaps include the car in
chase view. The curves show display luma out of 255. Each removes or replaces
one term, so they cannot be summed. In bumper frame 2475 the mean rises from
61.86 to 99.46 between 3.5 and 4 m. At 4 m bypassing shadow depth gives 99.50,
fixing the cosine at 0.07 gives 69.41, removing spill gives 73.37, removing the
texture gives 70.09 and holding low beam gives 99.50. At that distance the
road is 0.665 m below the lamp, about 9° down. The 1900 cd reach lobe is
already zero. The painted spot and 50 cd foreground rise together, amplified
by incidence and inverse square attenuation. The realistic grazing correction
only operates below 0.07 incidence. Use `BOOT_DIAG_LOOK_AB` with
`ssaodepth,beamdepth,beamnormal,beamspill,cookiezero,beamlow,headlightoff`
to repeat the isolation and `beamoldnear,beamnear` for the held comparison.

**Proven in the Metal fixture.** With two lamps 1.3 m apart, the largest
absolute step per half metre divided by the original 2–12 m peak fell from
40.312% to 9.250% on low and 39.957% to 9.169% on high. Every 3–6 m sample
rose, by 0.090287 on average. Neither peak changed. The foreground stayed
below the 9 m level. Maximum gain from 6 m was 0.987%, with exact agreement
from 15–60 m. Restoring the previous 2.5–13 m fade gave small steps but lost
97.149% at worst and averaged −0.284629 over 3–6 m. Both controls fail.

**Proven on a held depth replay.** Bumper frame 3370, 3840 × 2160, race
15.1.1 at midnight. The Metal lamp output for default Off and main
9160467c7 matched bit for bit at all 8,294,400 pixels. On changed 1,188,575.
The replay reconstructed positions and normals from depth, used the held
unlit RGB as an albedo proxy and clear shadow maps. Full post-processed
Off captures vary even on repeat. Pixel identity of the composite is unproven.

**Held comparisons.** M3, midnight, 60 Hz lockstep, no opponents or traffic.
Subtract the beam-off luma in each visible bin for steps and peaks. Count
adjacent bins with more than 30 samples between 2 and 12 m. For percentage
changes in road brightness use total display luma. Chase view hides much
of the foreground. The plot shows each knockout relative to the beam
setting at startup, Off for chase and On for bumper and hood.

**Proven limits.** Across 21 held comparisons the largest loss at 2–60 m
was 1.42%. The largest absolute change from 6 m was 4.60%, and from 15 m
it was 1.16%. These limits cover bins with more than 30 samples. The plot
includes sparse bins too. Bumper 2609 rose from 94.52 to 110.54 mean luma
at 3–6 m, hood 3095 from 130.01 to 148.15. Five comparisons exceeded the
15% step limit. In bumper 3208 the beam contribution rose from 54.2 to
70.9 between 4.5 and 5 m (21.73% of the old peak). The peak there rose
from 76.73 to 80.17. At 6 m it reached 76.5 versus 54.6 at 9 m. The peak
and middle-of-pool limits therefore remain unmet on real surfaces.

| Camera | Road, Off → On step | Beside wall, Off → On step |
|---|---|---|
| Bumper | [39.82% → 11.79%](../../run_shots/beamnear_bumper_road.jpg) | [45.79% → 12.96%](../../run_shots/beamnear_bumper_wall.jpg) |
| Hood | [39.29% → 14.96%](../../run_shots/beamnear_hood_road.jpg) | [37.63% → 13.12%](../../run_shots/beamnear_hood_wall.jpg) |
| Chase | [5.51% → 5.51%](../../run_shots/beamnear_chase_road.jpg) | [4.71% → 4.14%](../../run_shots/beamnear_chase_wall.jpg) |

**Measured reference and limits.** [UMTRI-2004-23, Table 4 and Figure 1](https://deepblue.lib.umich.edu/bitstream/handle/2027.42/55198/UMTRI-2004-23.pdf%3Bsequence%3D1)
reports US low beams at 12.8 V. Median intensities on the vertical axis
at 2, 2.5, 3, 3.5, 4, 4.5 and 5 degrees down are 14705, 11790, 8905, 6773,
5157, 3939 and 2965 cd. For one level lamp 0.65 m high, interpolate candela
at atan(0.65/d) and multiply by 0.65/(d² + 0.65²)³ᐟ² for horizontal lux.
Figure 2 uses a vertical target, so its contours do not measure asphalt lux.

| Forward metres | 7.5 | 8 | 10 | 12 | 15 | 20 | 25 | 30 | 35 | 40 |
|---|---|---|---|---|---|---|---|---|---|---|
| Calculated lux | 4.66 | 4.60 | 3.92 | 3.17 | 2.29 | 1.25 | .71 | .43 | .28 | .19 |
| Relative to 10 m | 1.19 | 1.17 | 1 | .81 | .58 | .32 | .18 | .11 | .07 | .05 |

**Guess beyond 5° down.** Figure 1 extends to 10° but the deeper contours
were not resolved numerically. The assumed relative lux at 2, 3, 4, 5, 6
and 7 m are 0.37, 0.48, 0.70, 0.95, 1.14 and 1.19 respectively, anchored to
the calculated 7.5 m value. The lamp uses game exposure units. For a slant
range t = 0.65 / sin(depression), horizontal illuminance before blending
is 0.345 + 0.77 × smoothstep(2, 6.7, t). Multiply by t² / sin(depression)
for intensity. The fill tapers out over t = 6.15–7.5 m where the original
beam takes over. This extrapolation is a shape estimate.

In Carbon, the traffic headlight ground quad is hidden when the existing lamp level
is zero. It defaults On (`NFS_DAYNIGHT_DAYLAMPS=0` or `off` draws it), requires
`NFS_DAYNIGHT=on`, and is read at startup from the environment.
`007BE170` draws `2PLAYERHEADLIGHT1` through `IDI_WORLDPRELIT_FX/world`;
at any positive lamp level it draws at native intensity.

Most Wanted, other cars' road light (On by default, `NFS_TRAFFIC_HEADLIGHTS=0` turns it off, restart required, only with
`NFS_DAYNIGHT=on`; `traffic_headlights.c`, called after RenderVehicleFlares 00750B00): retail owns the same quad
(RenderTextureHeadlights 00738180: `2PLAYERHEADLIGHT1`, additive, 3..23 m ahead, 9.8 m wide, colour `0x40CCCCCC`
at 00903524) but RenderFlaresOnCar 00742950 draws it only in the wet-road reflection view; the X360 function
824DF658 has no such call. In the main view the street-lamp pass projects up to 24 other cars' beams
onto visible surfaces reconstructed from depth. It skips sky and, when surface data is available, car pixels.
Each cone follows the car's forward axis from the nose (at least 2.5 m forward), 65 cm above the road at the
car origin before pitch. A nonfinite road height or a difference of at least 1.5 m from the origin starts a fade out.
Light fades across the sides and from 8 to 24 m beyond the nose. The beams scale with L and share a soft
limit where they overlap. With ray shadows active, nearby traffic beams use [world blockers](rt_scene.md#traffic-beam-shadows).
The player's projected beam is separate.
BOOT_DIAG: `traffic_headlights: frame= cars= drawn= level= alpha=` counts queued cars before view culling.
`BOOT_DIAG_LOOK_AB=trafficoff` holds a shot without their beams. Check: `runtime/traffic_headlights_test.py`.

### Traffic beam transitions

The renderer caches each cone by WorldID. A valid transform carries the cone through a lost road-height
sample. While the cached ground stays fixed and the car moves vertically, the cone follows the chassis.
A refreshed ground sample changes the car-relative height by up to 2.5 cm per frame. Lost connections
fade at their last pose. A move of more than 10 m horizontally in one update starts a new cone and fades
the previous one. Both broken bits stop the light immediately. The first race frame takes the current
level. Subsequent admission changes advance by simulation time over 0.3 s, at most .04 per draw
(at least 25 frames for a complete fade). The gain curve is x²(2 − x²). Each camera also feathers
the last 4 m before −24 m and the last 24 m before 200 m. The 24-slot cap still uses connection
order. The shadow pass ranks the admitted cones independently in each view. Open cones retain
their original gain. The player projection is unchanged.

With BOOT_DIAG, set `BOOT_DIAG_TRAFFIC_BEAMS=1` to log `traffic.tsv`. The normal pose rows are
world-space, range is camera-to-nose in metres and depth is signed camera Z. A height or missing row
with a gain describes an outgoing cone. A short row records a refusal. The proxy and start/stop rows
are in camera space. Use `BOOT_DIAG_LOOK_AB=trafficold,trafficnew,trafficoff,beamnone,beamproxy,trafficrepeat,oldprev,trafficprev`
to request held shots on nearby admission changes. The two previous controls use previous admission
or gain at the current pose. The original control uses the raw road height and shares the current
camera edge taper. The repeat is a second new draw. The three isolated controls show player only,
neither, and the traffic model at the player respectively. These diagnostic redraws leave the
transition history untouched. A held road comparison can still include wet reflection variation.

#### Capture results and coverage

The E02 stills show mean Rec.709 luma 88.52 → 172.71 in the rectangle [603,690) × [405,530)
at 1000 × 562. The maximum in the later rectangle is 220.14. This proves the change in the
recording. The recording has no beam log. In a separate 21.1.1 dusk run the height gate
readmitted WorldID 16777219 at full gain at sim 48.795, 4.025 m from the camera. A 0.989 m
beam-origin Z step occurred on the same car at sim 50.262. The height gate is a candidate for
the recorded flash. The race and traffic do not replay identically.

Six 3840 × 2160 autodrives used the full owner registry, rain and traffic 50. The last three used
the particle-off override for picture comparison. 8.1.1 had no rival IDs at the start even with
three opponents requested. Frame counts exclude held passes on the instrumented fade builds.
No count refusal was observed. These are samples, not an all-frame guarantee.

| Race | Hour | Logged frames | Old → final peak absolute road change /255 | Above 10, old → final |
| --- | ---: | ---: | --- | --- |
| 21.1.1 | 18 | 4474 | Original trace only | Unknown |
| 21.1.1 | 0 | 7923 | Exploratory control 139.92 → unmeasured | Unknown |
| 15.1.1 | 18 | 5372 | First fade trial 104.41 → 42.94, final unmeasured | Unknown |
| 15.1.1 | 0 | 5704 | 2.93 → 2.74 | 0 → 0 of 2 |
| 8.1.1 | 18 | 7851 | 78.91 → 8.25 | 2 → 0 of 2 |
| 8.1.1 | 0 | 6140 | 31.70 → 0.57 | 1 → 0 of 1 |

Final-build events with sampled road in the cone, all at the height gate, are listed below.
Two additional events (8.1.1 dusk stop at 22.565 m and midnight start at 10.394 m) had no
qualifying road samples. An identical redraw varied by 8.18 at frame 5582, limiting attribution.

| Race and hour | Frame | WorldID | Change | Camera range m | Old → final /255 |
| --- | ---: | ---: | --- | ---: | --- |
| 15.1.1 midnight | 4055 | 16777220 | stop | 19.778 | −1.52 → −1.86 |
| 15.1.1 midnight | 4069 | 16777218 | stop | 21.373 | −2.93 → −2.74 |
| 8.1.1 dusk | 5582 | 16777272 | stop | 8.710 | −19.23 → −8.25 |
| 8.1.1 dusk | 6173 | 16777272 | start | 5.110 | +78.91 → +1.06 |
| 8.1.1 midnight | 5794 | 16777281 | stop | 10.813 | −31.70 → −0.57 |

Measurement uses the largest absolute signed mean in 16 × 16 screen blocks, sampled every
second pixel over 19–81% width and 51–95% height. GBF1 class 1, absolute view normal Y above
0.866 and depth below 42 m approximate road. For final transitions require axial distance
0–24 m and radial distance below 1.6 + 0.28 × axial distance. Other pixels count as zero.
This excludes some road and may include horizontal scenery. Each pair compares the admission
edge on a single pose, six redraws apart. It does not cover every intermediate fade frame,
the second moving frame, individual pixels, cap saturation or all camera-boundary crossings.
The earlier trials lacked the cone mask and matched redraw spacing. Their peaks include other
wet scene changes. In the CPU test, the isolated peak-weight shader step at 60 Hz fell from
127.50 to 7.85 before post-processing. The old source failed five assertions.

The traffic model was brighter at short range on the sampled wet road. In frame 4110 on 8.1.1
at dusk, within 1.5 m of the player proxy axis and 3–6 m forward (1634 samples), luma averaged
41.18 without either projection, 50.50 with the player and 109.56 with the traffic model.
At 6–10 m (2615 samples) the means were 46.63, 64.60 and 153.35. At midnight frame 4465,
3–6 m (306 samples) gave 22.80, 55.59 and 97.47. This compares the two models on the same car
and road. It does not establish clipping at the original E02 pose. No brightness retuning was made.

## Race barrier at night

The race route barrier (`XO_TrackBarrier*` scenery: neon chevrons, additive, over a translucent stripe layer;
textures `SFX_TRACKBARRIER*`) draws through `IDI_WORLD_FX`, lit by DiffuseColour (c4) and AmbientColour (c5)
like a wall. With the clock at night those carry the night blend, so the neon fell to the night level (0.225 of
the authored light at midnight on 15.1.1) and only faint chevron shapes were left over the road. `night_barrier.m`
tags the textures at TextureInfo Init by the game's own 16-character name test (006D6820); `night_barrier.h`
(one call in `render.m` before the constant upload) gives a tagged draw the two constants divided by
`daynight_rain_level()`, the night change of sun + sky. By day the level is 1 and the call returns before any
lookup; the reflection views' `IDI_WORLDNOFOG_FX` reads neither constant and is unchanged. BOOT_DIAG:
`night_barrier: tagged` per texture; `BOOT_DIAG_LOOK_AB=barrierold` holds a shot with the night blend on the
barrier. Midnight 15.1.1, sim 111.8 s, barrier region: orange neon pixels 0 before, 33,804 after, the road
beside it unchanged ([still](../../run_shots/night_barrier_before_after.jpg)). Check:
`runtime/night_barrier_test.py` (light restore removed: 2 failures).

## Lamp streaks

`NFS_FLARE_STREAKS` (On by default, `=0`/`off` disables, restart required, only with `NFS_DAYNIGHT=on`; `flare_streaks.c`, from
`daynight_sky.c`'s Render 006BE750 hook) stretches the world section lamp flares that eRenderWorldLightFlares
00505E80 draws in the main views along their screen motion, after the later game's streak_flares vertex program:
head at the lamp, tail towards the previous frame's projection, tail colour down to x0.5. Length = screen velocity
x 1/30 s x night factor (car lamp level L), so it does not depend on the frame rate and is 0 by day; a camera cut,
a skipped frame or a frame over 0.1 s draws the retail billboard. Car, cop and pool flares keep their billboards.
Retail MW has no world section flares (0 records), so the switch changes nothing until the optional lamp bake is
present. BOOT_DIAG: `flare_streaks: frames A..B world_lamp_polys= other_flare_polys=` and the longest streak per
600 frames; `BOOT_DIAG_STREAK_SHOTS=<px>` shoots up to 8 frames with a streak of at least that length wholly on
screen, clear of the lap timer and top bar, and logs `flare_streaks: shot frame= sim=` for a matched Off launch. Check: `runtime/flare_streaks_test.py`.

`NFS_FLARE_SOFT_HEAD=on` (default off, restart required) tapers the added streak from transparent at the lamp
into its existing gradient over 1.25 glow radii or half the streak, whichever is shorter. It uses the same world-lamp
and night gates as the streaks.

Carbon world pools remain Off; authored linear RGB8/255 receives Y-preserving 15% D65 XYZ adaptation; `BOOT_DIAG_LOOK_AB=lamplightoff,lamplightshift` redraws held pools Off / shifted 40 m on world X.

## Rain streaks

Rain::Render 0074ACC0 gives every streak the constant colour Rain+0x3550 (0x80808080, set once in Rain::Rain
00749DC0); neither the PC particle PS nor the X360 ePoly PS for rain has a lighting term, so with the clock at night
the streaks kept their daytime brightness: thin dotted white radial lines over the car and the road while moving.
`materials.m` hooks the streak add 006D1E30 inside Rain::Render and scales each streak's RGB by
`daynight_rain_level()` (the Rec. 709 luminance change of sun + sky from the game's record to the night blend, at
most 1; 1 with the clock off or by day at the authored record) plus the front lamps' cone light at the streak's world
position (the Particles Physical lamp capture: same cone and fall-off as the smoke). Alpha is kept. Midnight on
15.1.1: level 0.079-0.089, two lamps, mean streak scale 0.30 (headlit streaks keep their light). BOOT_DIAG:
`rain light: level lamps streaks mean scale` every 240 frames.
The streak level uses the night record at scale 3 (`DN_RAIN_LIGHT_SCALE`), not the x6 night light, so rain stays as dim
as the owner's 11-29 pick (cc-nightlook: 198,227 streaks mean 0.455 PASS; with x6 0.703 FAIL).
Check: `runtime/nightrain_check.sh <dir>` (one guarded race; the old colour fails it, 1.00). Frame-matched midnight crops, sim 15.5-17.5:
thin pixels at least 8 levels brighter before than after 1,848, the reverse 187 (lens drops);
`run_shots/nightspeckle/speckle_rain_before_after_x3.jpg`.

### Sun disc occlusion

Most Wanted enables this correction by default. Set `NFS_SUN_HIDE=0` or
`off` before launch to restore the previous port behaviour. The option
affects the primary screen sun at 0x93e018. Night suppression runs first.
The two type-21 world sprites, moon, split-view copies and lamp producers
are unchanged.

**Proven from code and trace.** PC 006D04E0 calls 006D0350 once per sun
submission, then disables depth for four SunInfo quads. Its four-slot ring
reads the previous slot after warm-up. It divides the count by 1024,
clamps at 1 and averages with the previous visibility, with weight 0.5
in the replay. PC ignores a pending read. Metal reuses a completed count
when the requested one is pending, typically adding a frame. The nominal
32×32 test at z=0.999 spans 0.1 × 0.13333 in clip coordinates, or 192×144
at 3840×2160. Only 3.7% coverage can saturate the old gain.

**Proven from the X360 decompilation.** 822216A8 queues two type-21
sprites. 82225438 tests a 32-unit quad, reads the previous result for the
slot chosen by 82225168 and updates visibility only on a valid result.
82225610 supplies a mode-dependent divisor. Each accepted result contributes
half the new visibility. The screen pass calls 822251C8 with SunInfo+0x80.
The exact slot reuse interval on hardware remains unknown.

**Port implementation.** The first SunInfo quad uses the current scene's
depth with a less-or-equal test and no depth writes. It divides clear-sky
intensity into 15 shares. Their depths follow the world fog curve, with a
60 m opaque foreground and a transition to the curve by 120 m. Samples
beyond the fog clamp sit at the far plane. For full vertex alpha, up to
four coincident far shares use one blend. At lower alpha each share keeps
its own blend because the 8-bit target rounds each addition.

The 16-sided probe spans 21,161 pixels at 4K and counts all 15 shares.
With colour writes and alpha testing disabled it needs only the vertex
shader and depth test. Fully clipped probes and cores skip submission
independently. A clipped probe still returns zero through the query ring.
The remaining SunInfo quads use the two most recent available fractions
with a maximum step of 0.149 on consecutive frames. No extra GPU wait or
depth copy is needed. Query completion can still shift glare by a frame.

`BOOT_DIAG` records the input in `sun sample`, the filter output in
`sun haze` and the completed counts in `query samples`. The Metal check
in `sun_glare_query_test.py` counts 15,360 samples on a clear 32×32
patch. Dropping one probe layer gives 14,336.

**Earlier geometric disc comparison, before haze weighting.** [Beam crops](../../run_shots/sunhide_beam.jpg),
[clock stills](../../run_shots/sunhide_clock.jpg) and
[per-frame table](../../run_shots/sunhide.tsv) use race 10.3.1 at 17:00,
dry, autodrive, 3840×2160, 2× MSAA, 60 Hz lockstep, no AI or traffic.
All 145 projected centres matched to the pixel. The table covers 122 frames.
The beam crossing occurred earlier than in G07y. The 42 frames inside
12.60–13.30 show the tunnel roof with zero sun in both arms. The nearest
captured time to 12.82 used in the sheet is 12.83.

`old_rect` is the old rectangle's passing fraction. `disc_both` is the
geometric visibility from the original disc query, used as a reference
for both matched cameras. The glare columns are the old guest gain and
the new mean of consecutive inputs before byte quantization. The largest
single-frame change fell from 0.4082 to 0.1123. At 11.96 the disc was
fully hidden and glare was 1.0000 versus 0.1240. New glare reached zero
two frames later. Peak visibility in this capture was 0.8947, so it
cannot prove clear-sky colour parity.

**Estimated beam masks.** Counts use G ≥ 245 and B ≥ 160 in a 300×240
window centred on the projected sun. Beam edges were traced from neighbouring
columns on alternate frames and interpolated with a six-pixel inset.
Bright overlap dropped from 21 frames (350 ms total across three intervals,
11,675 pixels peak) to zero. This threshold measures bright cores, not
faint bloom. In the supplied G07y contact sheet, the same threshold inside
estimated beam bounds gave 108, 136 and 164 pixels at 12.64, 12.74 and
12.82 on 640×360 panels, spanning 180 ms. The original MP4 could not be
decoded locally. Exact onset and duration in that recording remain unknown.
