# Audio mode, engine sound, positional audio

Part of the runtime documentation; the index and switch lookup hint are in `runtime/README.md`.

The ABKC bounds checks in `x360abk.c` change the Mac sound-bank parser; Windows uses its separate host implementation and its behavior is unchanged.

## Music space

Options > Audio > **Music space: engine / effects** provides independent −2 / −3 / −4 dB
source trims, live, both default −2 dB. Accept saves and Back restores the opening
values. Saved −2/−3/−4 choices override the default; saved Off is ignored.
An explicit environment switch overrides saved choices. Switches: `NFS_MUSIC_ENGINE_TRIM=2|3|4` and
`NFS_MUSIC_EFFECTS_TRIM=2|3|4`. Speech, music and streamed ambience retain their
controls. [Category routing, implementation and PCM proof](music_balance.md).

## Audio mode

                
                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  

                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  
                 

- `NFS_AUDIO_LIMITER=on|off` (default `on`; F10 Audio > Peak limiter, live): linked six-channel look-ahead peak limiter on the game mix (-1 dBFS, <= 2 ms look-ahead = 88 frames at 44.1 kHz, 150 ms release), hooked at Snd's float->int16 converter `00825957` (`audio_limiter.c`) because the guest hard-clips there, before the host clamp; the host adds only an instant linked bound after resampling. Movies bypass it (`movies.c`); Off is byte-identical to before. perf.tsv/stats `limit_samples` counts limited samples next to `clip`; with `BOOT_DIAG`, stats.log adds `limit_min_gain` immediately after `limit_samples` (minimum linked linear gain in that reader's window; 1 = unity, 0.5 ≈ -6 dB). Gain tracking is compiled out of the non-diagnostic processing path. Measured limit count (X360 mix pursuit: clip 0, 2.15 M limited samples = ~8 s of 150 s). Offline proof: `host/audio/build.sh` (limitertest, limiter_guest_test, each with a broken variant).                                                                           
- PCM/Stereo queue latency is at least two output-device I/O periods plus its output safety offset, rounded up after conversion from the nominal device rate to the stream rate. The floor applies on initial open, output reuse, device changes and primary-format rate changes, including an explicitly shorter `NFS_AUDIO_LATENCY`; larger explicit targets remain in effect. If the period cannot be read, the existing 1024-frame PCM default remains. Encoded defaults are unchanged (DD/DD+ 3072, TrueHD 4096). Offline fake-device proof: `host/audio/build.sh` exercises 4096-frame periods at 48 kHz with 128-frame safety offset and a 44.1 kHz stream (7644-frame target), with diagnostics on/off and a broken 1024-frame target.
- `NFS_AUDIO_LAUNCH_REOPEN=0|1` (default `1`): once per process, request one output/encoder close and background reopen, through the Audio menu's path, starting 1.5 s after the first successful bitstream open (TrueHD/MAT, Dolby Digital or DD+). This is a workaround for silence after a quick quit/relaunch while the HDMI/eARC receiver may still be relocking; the port cannot read its lock. The delay exceeds the 0.5 s host health window and the recorded ~1 s startup, but is a starting value for the physical TV/receiver check, not a measured receiver settle time. Guest cursor polls trigger it only in the unpaused startup front end; a paused/loading poll skips it, and a first poll after 5 s expires it. PCM/null outputs are unchanged. Startup device recreation carries the timer across healthy parked-output reuse; later loads cannot rearm it. Set `0` to disable. One always-on `audio: launch reopen done|skipped:<reason> after <ms> ms, format <fmt>` line in `NFSMW.log` records the result; `done` measures completion (including the background open), not just the 1.5 s request delay. A failed open uses the existing output-loss recovery and never rearms the launch action. Reopening may briefly interrupt sound; whether it fixes the physical link remains unverified. The fake TV should see two sequential TrueHD outputs when enabled, one when disabled, with all ordinary device recreations still reusing the current stream.
- `NFS_AUDIO_LATENCY=<frames>` (user-facing tuning): sets the output queue target; default automatic: TrueHD 4096, DD/DD+ 3072, PCM/stereo/null 1024 frames; positive values override it.
- `NFS_AUDIO_RATE=<Hz>` (user-facing tuning): fixes the mix rate; default 0/automatic follows the game for PCM/stereo (initially 48000); Dolby outputs require 48000 Hz.
- `NFS_AUDIO_TEST_DROP=<seconds>[/<failed-opens>],...` (test-only; default no drops): simulates output loss and failed reopen attempts; `0/N` fails N opens at creation.
- `NFS_DSOUND_LOG=1` (test-only; default unset/off): enables verbose host DirectSound logging; any set value enables it.

## MW voice capture

`BOOT_DIAG_G4_CAPTURE=1` with `BOOT_DIAG` and `NFS_AUDIO=null` captures positioned gameplay voices. It is Off by default.
Ginsu uses the car's synthesis handles. Bank voices follow the Csis instance through its AEMS graph and player to
the full Snd handle and child slot. Collision impacts use the queued stitch wrapper, and scrapes use the moving
controller. The coverage classes include engine layers and banks, traffic, sirens, rotor, collisions and world objects.
`g4_voices.bin` starts with `G4TRACE1`. It carries lifetime events, source and listener XYZ, the Snd azimuth word,
and the old and target dry and FX gains. Each render record carries the source frame, DSP identifiers, and a
copy of the post-DSP mono floats in Snd's 16-bit sample units. The two paths record the 16-frame transition and its
remainder separately. A host writer drains the bounded capture queue and reports drops and I/O status.

`BOOT_DIAG_G4_PCM=1` also works with the voice observer Off. It records successful MW Snd DirectSound writes in
`g4_pcm.s16le`, in FL, FR, C, LFE, BL, BR order. `mutant` requires the voice observer and changes one output sample
for the null-sink identity control. `runtime/g4_capture_trace.py` summarizes a voice trace or compares two PCM files.
`runtime/g4_capture_test.py` runs the translated MW refill with deterministic DSP inputs and checks the Off, On, and
one-sample mutation outputs. Pass `--trace` with a voice trace to replay overlapping Ginsu and siren samples with fixed
gain and bearing controls. A guard cutoff can leave voices active and truncate the last trace record.

`BOOT_DIAG_G4_CAPTURE=null` records the inputs to the original 5.1 mixer and enables DirectSound PCM capture.
The `G4NULL01` trace adds every render slot, the pending stop tails, and the mono FX returns before the game pans
them into the master mix. It also records the game's interleaved output to verify the DirectSound frame alignment.
With `NFS_AUDIO=null NFS_SND_MODE=3`, pass the resulting diagnostic directory to
`runtime/g4_capture_test.py --null`. The replay runs the translated gain, ramp, tail, conversion and interleave
kernels, using the gains computed by the game for each recorded position. The FX return is captured after its
stateful reverb DSP. The report checks the reconstructed PCM against the matching DirectSound frames and repeats
the comparison with a one-frame delay as a broken control.

`NFS_G4_OBJECTS=on` (MW, default Off, `runtime/g4_live.h`) pans each bound, positioned gameplay voice's dry block
live with the 5.1 pair panner (C 0°, fronts ±30°, surrounds ±110°, EA's own per-voice azimuth, 256-frame glide) into
EA's master planes at the voice's chunk offset, and hides its EA dry gains (all but LFE) while both dry accumulation
paths (flat 00823205..00823291, ramp 008229AF..00822B2E) run; the stop/declick residual 00822E1A takes the panned
level. EA wet sends, LFE and unbound voices stay EA's mix. Objects ride EA's chunk, so they share its clock through
pause, seek and device re-creation; a voice whose next block does not start where its last ended counts as a clock
break. `unrouted` runs the hooks with no voice admitted (it must equal Off). Every 10 s of mixer audio and at exit,
`events.log` gets `g4 objects: ... voices routed_frames unrouted_frames omitted_blocks chunks clock_breaks
max_drift_frames residuals`. `G4_REPLAY_LIVE=1 runtime/g4_capture_test.py`'s harness (`--null` replay of a
`G4NULL01` capture) runs the same live path on the captured gains, so Off and On replays are sample matched.
`runtime/g4_live_test.py` checks Off = unrouted, LFE unchanged and the routed change against a model, with an
omission-broken control. Not yet: 7.1 (the guest mix is six channels), per-voice distance and occlusion.

                
                    

                                                                                                     
                                                                                               
                                                                                             
                 

### Live camera-relative headphones

`NFS_G4_BINAURAL=on` enables the live headphone mix in Most Wanted. It defaults to Off. Set
`NFS_G4_HRTF` to the generated `sadie-d2-48k.hrir` and select Stereo output for listening. The
switch uses the camera-relative bearings from Snd and takes precedence over
`NFS_G4_OBJECTS=on` when the subset loads. `NFS_G4_BINAURAL=unrouted` exercises the mixer hooks
with retail PCM. A missing or invalid subset leaves the original route in use.

The renderer ranks bound voices by post-DSP audible energy and Snd allocation priority. It
holds at most twelve object lanes. A displaced object crossfades into the EA stereo fold over
128 frames before an incoming object can occupy its lane. Unbound voices and EA's late reverb
use the same fold, with the LFE omitted. The 48 kHz render uses precomputed SADIE filters and
vectorized convolution. It returns stereo to the existing 44.1 kHz buffer and Snd peak limiter.
The source and output clocks share one rational sample index, and the resamplers use causal
history inside the existing buffer. Set `NFS_G4_MESH` to a local `G4MESH01` mesh for the stage-4
direct blockage and stage-2b directional early reflections. Those taps use the same twelve
admitted objects and arrive through the acoustic air-delay ring.

Set `NFS_G4_HEADTRACK=1` with `NFS_G4_BINAURAL=on` to track head turns in the Most Wanted
app on macOS 14 or later. Select motion-capable AirPods or Beats as the Mac's sound output
before launching and look straight ahead for the first motion sample. The renderer uses yaw,
pitch and roll for direct objects and directional early reflections. It smooths the orientation
with a 32 ms time constant and recentres after ten seconds within two degrees of a still pose.
Head tracking defaults to Off. macOS can ask for Motion access when the switch is On and a
compatible headset is available. If motion is unavailable, the mixer uses camera-relative
audio and records one fallback message in the diagnostics.

A null-sink run with `BOOT_DIAG_G4_CAPTURE=null` records the original mixer input and reference
interleave in `g4_voices.bin`, the 48 kHz stereo mix before Snd limiting in
`g4_headphones.f32le` (interleaved float32), and the actual DirectSound writes in
`g4_pcm.s16le`. The stereo write occupies FL and FR in the six-channel buffer.
The `g4 binaural` diagnostic reports the source and render frame counts, discontinuities,
lane admissions, overflow, acoustic activity, and p99 for full 128-frame render quanta.
With `BOOT_DIAG`, set `BOOT_DIAG_G4_CAPTURE=timing` for these counters without writing PCM.
Use `g4_dry --binaural-raw` with the same subset and optional mesh to compare energy
before Snd limiting. Use the null replay identity check with binaural Off.

### Offline headphone export

`NFS_G4_BINAURAL=on` also enables headphone export from the offline `g4_dry` replay of a
`G4NULL01` capture. With the bundled FFmpeg built, compile and run from the checkout root.

```sh
mkdir -p .metal-cache
python3 -I runtime/g4_sadie.py PATH_TO_D2_SOFA .metal-cache/sadie-d2
clang -O3 -std=c11 -ffp-contract=off -Ithird_party/ffmpeg/include runtime/g4_dry.c \
  third_party/ffmpeg/lib/libswresample.a third_party/ffmpeg/lib/libavutil.a -lm -o .metal-cache/g4_dry
NFS_G4_BINAURAL=on .metal-cache/g4_dry TRACE START_FRAME FRAMES OUT_51.wav OUT_71.wav \
  --binaural headphones.wav --hrtf .metal-cache/sadie-d2/sadie-d2-48k.hrir
```

The two-channel 48 kHz/24-bit WAV uses the measured SADIE II D2 KEMAR responses. The replay uses Snd's direct
bearing and each reflection's bearing and elevation to interpolate the aligned FIR and fractional delay for
each ear. It resamples each path from 44.1 to 48 kHz with a 32-tap Lanczos filter and uses a 16-tap Lanczos fractional delay.
At a bearing change, the delays slew and the old and new FIR outputs crossfade over 128 frames at 48 kHz.
[Source, subset recipe, and licence](sadie-d2.md)

Append `--yaw-sweep 90` to simulate a turn from 90° left to 90° right over the middle 75% of the export.
The direct path keeps EA's distance gain, Doppler and source low-pass. Near-field ear gains use the source-to-ear
distances relative to the 1.2 m measurement radius and the D2 receiver positions 9 cm to each side.
The pair preserves the measured broadband gain norm,
with a 0.25 m ear-distance floor and a smooth fade from 0.8 to 1.2 m. Captures without usable source and listener
positions use the far-field response. With `--acoustics MESH`, direct blockage and portal ownership use the stage-4
rules, and first reflections keep that stage's gains and air delays. EA's diffuse reverb, unbound voices and
stereo bed fold down once. A whole-file gain matches the 5.1 Lo/Ro RMS. Where needed, a linked stereo
limiter with a 1 ms lookahead attack constant and 20 ms release constant enforces the −1 dBFS sample peak ceiling.
The exporter calculates the RMS trim after accounting for the limiter and reports any remaining level difference.
The multichannel exports run on the same path in either setting. Use `--binaural-raw STEREO.f32le`
in place of `--binaural headphones.wav` to write the 48 kHz stereo float mix before the
whole-file gain and limiter.

`runtime/g4_capture_trace.py --coverage <diag>/g4_voices.bin` counts gameplay render frames and render-slot lifetimes
with and without a position. A voice with both types of frames appears in both counts. Unclassified slots include the
diffuse bed. Each bound voice logs up to one control observation per 1,024 rendered frames, including source and
camera velocities, five-channel dry gain norm, Snd's pitch multiplier and the low-pass setting (Nyquist for bypass).
Vehicle positions use the car centre. Impacts use a fixed contact point, and scrape velocities are estimated from
successive captured positions.
The table reports Pearson r and slope for distance in metres and signed radial velocity in m/s (positive receding),
with gain in dB, pitch in cents and cutoff in Hz. The fits centre each voice individually. They can still include RPM,
authored controls or changes in environment alongside the spatial terms.

**Engine sound (`posaudio.c`, 2026-10-25; default Realistic):** F10 Audio > "Engine sound" / `NFS_ENGINE_SOUND=retail|realistic` (live). Retail: the player engine is one full-gain point that `SFXCTL_3DRearPos::UpdateParams` 004E5A80 puts 2 m behind the car centre in the hood/bumper cameras for every car, so 5.1 plays it from SL+SR only (chase camera: C only). Realistic changes only the pan of the player's own Ginsu engine voice (CARSFX_GinsuEngine 004EE3E0 whose CSTATE, +0x14, is the Rear Car Pos controller's): the engine sits at the car's real layout (table `kEngineCars`, keyed by the pvehicle collection key at `EAX_CarState+0x200`, Collection+0x20 = Attrib hash of the name; unknown cars keep the 2 m-behind point) relative to the camera (2D position/facing at 009144A0/009144C0 per view, the same inputs as `SetCameraAngle` 004B5D70), spread over an arc by its apparent size, plus a 10 % diffuse share, scaled to the retail gains' power. The controller output the mix map reads stays retail (its level curves depend on angle and distance), so loudness is unchanged. Measured hood camera: 0.2-0.6 m ahead of the car centre. `BOOT_DIAG` `posaudio:` lines gain `player_engine[realistic= key= layout= az= dist= cam_along= retail_check= updates= spread=] shares retail=C,FR,SR,SL,FL realistic=... power_db=` (`retail_check`: the retail source's azimuth recomputed from those inputs minus the one the game wrote, 0 +-14 of 65536 in races). Offline test: `runtime/posaudio_test.py`. **Player's tyre/road/body voices:** Realistic also moves the bank voices on the Rear Car Pos controller (the same 2 m-behind point) to the four wheels, matched by the angle word that controller gave the mix map (`rear` in `posaudio.c`, `rear_voice`): quarter power per wheel (track 1.56 m, wheelbase 2.7 m), each spread by apparent size, power unchanged. BOOT_DIAG: `soundstage:` gains `rear[seen= wheels=]` and a `rearpos[...]` speaker-use class; `soundstage-ctl:` one line per 3D controller class (vtable 008974F8 Col, 00897540 Scrape, 00897588 Car, 00898420 Left Wheel, 00898468 Right Wheel, 008984B0/008984F8 Right/Left Wind, 00898540 Fountain, 00898588 Woosh, 008985D0 Rear; view 0 another car, 1 the player's car in chase, 2 in hood/bumper) with where its source sits relative to the player's car and the speaker shares of the bank voices that carry its angle word; `soundstage-vrec:` / `soundstage-slots:` (every 30 s) voice-record words and voice slots per controller class.

**Soundstage (same Engine sound switch):** Realistic also spreads AI racers' and cops' engines (CARSFX_GinsuEngine / CARSFX_AEMSEngine), traffic engines and cop sirens. How the game pans a source: the 3D controller (`SFXCTL_3DObjPos::GenerateSinglePlayerMix` 004B5E50, the player's `SFXCTL_3DRearPos` 004E5A80) writes a camera-relative azimuth and distance, the mix map turns them into the object's input words (`**(obj+0x10) & 0xFFFF` is the angle), the object hands the angle to Snd: the Ginsu engines synchronously (`_SND3dpos` in 004EE820/004EEA00), traffic/siren/AEMS engines through a Csis member block that the AEMS script reads later on the Snd thread (`SNDAEMSI_bankazimuth` 0081A0AC, FUN_0081F207 caller 0081A0D1; music/NIS streams `_SNDSTRM_setazimuth` 0081CF56), and `FUN_0081FE64` turns the angle into five gains. Realistic changes only that last step for these voices: the gains become the panner's average over the arc the car subtends at its distance (engine at its layout offset, siren on the roof; power of the game's gains kept), and the asynchronous voices are matched to their source by the angle word (a match whose angle is further from the source's recomputed azimuth than 3 deg + 1 m of travel is left retail). Retail, mix maps, levels, music, ambience and every other sound are untouched. BOOT_DIAG: `soundstage:` per second (registered/matched voices, spread/skipped/rejected, the azimuth gap, and per class player/ai/cop/traffic/siren/bank/stream/other the mean speaker shares and how many updates reach C / SL+SR) and `soundstage-callers:` (the pan call sites outside the source hooks). Offline test: `runtime/posaudio_test.py` (Retail byte-identical for AI/cop/traffic/siren, async matching, nine broken variants fail).
**Audio-loop watchdog (`dsound.c`, always on):** a looping stream (Play with DSBPLAY_LOOPING, >= 16 KB, written at least 4 times) whose play cursor travels one full buffer while no Lock/Unlock write happened for over 1 s and the game isn't paused writes `audio_loop_N.txt` into the session folder (stream state, Snd thread and every guest thread's wait, the last 32 buffer operations) plus one `audio: loop watchdog` line (NFSMW.log, session.txt); at most 3 a run. Checked once per 250 ms from the per-frame pass (so a stuck Snd thread cannot silence it); per buffer operation it adds one tick and a counter. `NFS_TEST_AUDIOLOOP=<s>` (test only) refuses Lock/Unlock of the watched stream from <s> seconds on, which makes the cursor cycle stale data. BOOT_DIAG: `dsaudio watchdog checks= fired= max_quiet_ms=` and one state line per watched stream.
**Extra EA Trax** is owner-only and absent from the public build (`extratrax_public.c` stands in; its code, catalog and F10 row are not compiled).
                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               

**Positional audio (`posaudio.c`, 2026-10-23):** the 47 reads of `AudioSettings+24` that pick positional vs zero azimuth (list in `recomp/recomp.py` `POSITIONAL_MODE_READS`) return 1 whatever the career saved; guest memory and the save are never written (hooks.txt can't do it: the reads are mid-function). F10 Audio "Speaker layout" / `NFS_SPEAKER_LAYOUT=game|itu` (default game: the original table, byte-identical; itu: fronts ±30°, surrounds ±110°, interpolated gains, fixed music source defaults remapped). BOOT_DIAG writes a `posaudio:` line per second (settings+24 loaded/used, per active engine/traffic/siren/heli source azimuth and the five gains). Test: `runtime/posaudio_test.py`.

                
                                                                                                                                                                                                                                                                                                                                                                                                                                                           
                 
