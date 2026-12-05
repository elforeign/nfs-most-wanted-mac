# Day and night

`NFS_DAYNIGHT=on` enables a full sun orbit and night lighting in the original
world renderer. It is **On by default** in both games, read at startup; `0`/`off` disables it. Off calls the original
advance and lighting blend through one branch in each wrapper. The native pause
Video > Time Of Day slider remains the daylight control while paused.

`NFS_TEST_DAYNIGHT_HOUR=0..24`, together with On, freezes an hour for comparison.
12 is noon, 18 is dusk, 0 (or 24) is midnight. This test override takes priority
over the clock mode and slider.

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
The optional colour grade below applies only to Retail Most Wanted in Rockport. With the clock off, Carbon stays retail.

The clock lives for the process, seeded once from the game's phase. Free roam
advances by `dt/150` hours (60 real minutes per day), holds while paused and
wraps at 24. Every race holds its first frame's hour. Returning to free roam
restores the roam hour, including across loading and replacement lighting
objects. A changed phase while paused sets the hour through the native slider;
other native writes do not reseed the clock.

Carbon F10 Day-night mode and Fixed hour apply live while the startup Day-night lighting master is enabled.

`NFS_DAYNIGHT_MODE=game|cycle|fixed` selects the policy (default `game`). In
`game`, career events use their authored retail daylight hour, held throughout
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

`NFS_DAYNIGHT_GRADE` (later image, On by default with the clock, `0`/`off` restores the native LUTs):
Carbon's final visual treatment samples a 3D colour grade made for Palmont (a blue
cast: the Rockport noon road goes from R/B 1.07 before it to 0.84 after it, Most
Wanted shows 1.08). With the switch on, both treatment programs (plain and enhanced)
blend that grade toward neutral (`saturate` of its input) by pixel c31.z, uploaded
just before the treatment draw (hook 0071D4E0): the day weight 1 - night while the
camera visibility row contains imported section 2100 with an overlay, else 0. Bloom, vignette,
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

Night factor `n` is 1 before 05:00; `1-smoothstep((T-5)/2)` over 05:00–07:00;
0 over 07:00–17:00; `smoothstep((T-17)/2)` over 17:00–19:00; 1 after 19:00.
Here smoothstep(x) is clamped `x*x*(3-2*x)`. Dusk at 18:00 has n=0.5.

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
light 0 is multiplied by `fs = Y(sun after) / Y(sun before)` and lights 1-2 by
`fa = Y(ambient x w after) / Y(ambient x w before)` (Rec. 709 luminance),
both kept from the last blend above. Noon gives exactly 1 (unchanged). The rig's
colours, ratios and directions stay. Diagnostics add `daynight: cars sun= sky=`;
`BOOT_DIAG_LOOK_AB=carsoff` draws a shot's held copy with the rig unscaled (the
same frame Off).

The previous car/world mismatch was the rig's three diffuse lights, not a missing world night blend. At midnight the world already has diffuse .025/.035/.055 and ambient .012/.018/.035 × 4; the unscaled rig still used its daylight key and two fills. Material hotspot gain already reads the time-of-day environment field. The default rig now takes the existing ratios (key .070506, fills .076343 in race 15.1.1); its noon values remain exact. The hook check's normalized car/world night attenuation is 1; restoring the old default gives 14.1832275 and fails. Headlight projection also defaults On; its separate night radiance conversion and road check are documented in [Rendering](render-4.md).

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
scale, only while the clock drives): in-range lights from `night_lamps.c` add independent
`RGB * falloff * max(N.L, 0)` diffuse terms. Up to 19 lamps are uploaded per car with distinct directions
without altering the three-light rig. Both plain and normal-map car shaders evaluate the direction from the
lamp position to the shaded point in car-local space. The shared list joins the X360 scenery contexts for loaded instances
with loaded native street flares. It refreshes when sections or packs change. Per light: the scenery light
shader's colour weights and falloff `3 I0 / (2 d2 + I)`, faded out at the radius by `1 - d2/R2`, then 0.75 of
that, at most 0.8 lamp luminance, times the lamp level `L` below (0 by day, so noon and
Off upload zero lamp constants). With `NFS_DAYNIGHT_LAMPS=1` the derived
street flares (type 13) are point lights too: the other game's street-lamp light values (RGB 182,215,240,
radius 22 m), weight `1 - d2/R2`; they come and go with their pack. The entire rig and its specular stay. No lamp in range uploads zero constants; Off keeps the original shader source. Diagnostics: `night_lamps: sections= lamps= street= misplaced=`
when the list changes, `car_locallight: frame= cars= lit= lamps= nearest= added= level= car= closest= at= loaded=`
on captured frames and once a second; `BOOT_DIAG_LOOK_AB=carlightoff,carlightzero` holds a shot Off and with the
gathered colour zeroed. The lamp follows cloned body/wheel light contexts through `elRotateLightContext`;
its world position is transformed into each part's local space. Check: `runtime/car_locallight_test.py`
(`--proof` for one rectangle; `--street-proof ON.png OFF.png ZERO.png` for the fixed four-box street test).
The frozen native paint source and disabled builders are byte-pinned; GPU checks compare 983,040 FP32/BGRA8
bytes against the native shaders with zero RGB or facing-away normals (zero changed bytes), while facing
normals brighten. The frozen fill re-aim control fails preservation (0.1000 becomes 0.0000).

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
Without it, and in every public build, shader replacement and binding return
immediately: the original sky remains darkened by J2's lighting block. A stale
private include cannot enable the texture in a public build. No new switch is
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
Retail lights every car's headlights in all play (`PVehicle::OnTaskFX` 006703B0 turns them on every tick). With
`NFS_DAYNIGHT=on`, `daynight_lamp_level()` (`daynight.c`) gives L = min(1, 2n): 1 from 18:00 to 06:00, 0 from 07:00
to 17:00, 1 whenever the clock is not driving. `daynight_carlamps.c` (from `mirror.c`'s `f_00505380`, call site
0074323A only) scales the L/R headlight flares and the unbraked L/R tail flares by L and skips them at 0; braked tail
lamps, reverse, cop lights and cutscenes stay retail. The headlight projection (`headlights.m`) scales lamp strength
by L and prepares nothing at 0. Lamp textures stay `_ON`: none of the 92 retail car packs carries the
`<car>_KIT00_HEADLIGHT_OFF` / `_GLASS_OFF` textures (one `BMWM3_STYLE03_HEADLIGHT_OFF` only).
BOOT_DIAG: `daynight_carlamps: frame=N L= head_in= head_out=` on each captured frame; check
`runtime/daynight_carlamps_test.py --proof`.

In Carbon, the traffic headlight ground quad is hidden when the existing lamp level
is zero. It defaults On (`NFS_DAYNIGHT_DAYLAMPS=0` or `off` draws it), requires
`NFS_DAYNIGHT=on`, and is read at startup from the environment.
`007BE170` draws `2PLAYERHEADLIGHT1` through `IDI_WORLDPRELIT_FX/world`;
at any positive lamp level it draws at native intensity.

Most Wanted, other cars' road light (On by default, `NFS_TRAFFIC_HEADLIGHTS=0` turns it off, restart required, only with
`NFS_DAYNIGHT=on`; `traffic_headlights.c`, called after RenderVehicleFlares 00750B00): retail owns the same quad
(RenderTextureHeadlights 00738180: `2PLAYERHEADLIGHT1`, additive, 3..23 m ahead, 9.8 m wide, colour `0x40CCCCCC`
at 00903524) but RenderFlaresOnCar 00742950 draws it only in the wet-road reflection view; the X360 function
824DF658 has no such call. It draws in the main view on the road plane (`CarRenderInfo+0x1178` + 3 cm) for every
car except the player's, alpha scaled by L, moved forward by a nose longer than 2.5 m (a truck cab). The quad is flat: on a crest or dip its far end leaves the road.
BOOT_DIAG: `traffic_headlights: frame= cars= drawn= level= alpha=`; `BOOT_DIAG_LOOK_AB=trafficoff` holds a
shot without the quads. Check: `runtime/traffic_headlights_test.py`.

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
