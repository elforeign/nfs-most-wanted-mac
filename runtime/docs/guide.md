# Guide

## Optional cars

Use your own installed Carbon, ProStreet or Undercover PC folder, or a Carbon
Xbox 360 folder, `.iso`, or `.zip`/`.7z` containing one of those Xbox 360 sources.
In Most Wanted Setup, open **Extras from your other games**. If you’ve already
installed the game, choose **Manage installed extras…** on the welcome screen.
Choose a **Later-game source**, tick the cars you want, click **Retry check**,
then **Import selected extras**.

In **F10 > Gameplay**, turn on **Cars from later games**, then quit and
reopen the game. Look for the cars in Quick Race car selection and the Career
car lot. Each uses the price and Blacklist unlock requirement of the Most
Wanted car it’s based on.

Keep retained generations when removing cars. If a career requests missing cars, restore its
verified generation in Setup, or reimport the identical source files with the
same package, then restart. Keep the career and its dependency files together;
never delete or overwrite a career to bypass a missing-car refusal.
When moving saves between Macs, install the same cars and copy the matching hidden `~/Library/Application Support/NFSMW-port/.car-catalog` records too; a missing record is rebuilt only when the installed catalog exactly matches the save's marker.

## Open Help from the couch

Click the touchpad on a DualSense or DualShock 4 to open F10. On a keyboard, press F10, or Fn+F10 if F10 controls your Mac's sound.

Choose **Help > Guide**.

Change the button that opens F10 in **Controls**.

## Move around F10

Everyday includes Picture, Display, Audio, Controls and Gameplay. Advanced graphics includes Effects, Lighting, World, Cars, Mirror and Rays. Capture, Testing tools and Help have their own tabs. Select a status row to read its value below the list.

- D-pad or left stick: choose a row with up/down; change its value with left/right.
- Cross / A selects. L1/R1 or LB/RB changes tabs. Circle / Y restores a row's default.
- Triangle / B closes F10. Options / Start still opens the game's own pause menu.

In this guide, up/down scrolls and the shoulder buttons turn pages. Triangle / B returns to Help. F10 closes the menu.

Keyboard: arrows move, Enter selects, Tab changes tabs and Backspace restores a default. In the guide, use PgUp/PgDn, Home/End or the mouse wheel. Esc goes back.

## Choose a look

Open **Picture > Look preset** and choose one of four looks:

- **Port (recommended)**: natural colours, neutral daylight and softer glare, with Xbox 360 effects where available.
- **Xbox 360 retail**: the console's warm colour filter, lighting and effects. This is the choice for the familiar yellow "piss filter".
- **PC retail**: the original PC colour filter, lighting and post-processing. It keeps the PC game's own rendering treatment, including its bright highlights.
- **My picks**: your saved combination of picture settings. Editing a picture row saves it here automatically.

## Finish changing a look

If a change needs a restart, select **Restart game** below the changed row and confirm within four seconds. Save first. Restarting loses unsaved race progress.

The retail looks set **Original colour filter to 100%** and **World lighting to Original**. Port uses a 0% filter and Neutral lighting. The PC and Xbox 360 grades are different.

Both retail looks set **HDR output**, **Contact shadows** and **Soft smoke** to Off. Choose **Port (recommended)** to restore contact shadows and soft smoke. You can change **HDR output** in Picture. Restart to apply HDR changes.

Named looks keep your Brightness and Anti-aliasing choices. My picks remembers those too, survives a restart and lets you return after trying another look.

Console-inspired effects are included from your PC files. The full Xbox 360 look needs your own Xbox 360 files installed through Setup; the menu warns when the look is partial.

These are looks, not exact console reproductions. Keep your preferred screen resolution. Audio and driving controls have their own settings.

## Picture

- **Look preset** changes the overall look. **Anti-aliasing** smooths edges: Off, 2x, 4x or 8x, as supported by your Mac.
- **Brightness** adjusts the whole picture, including the HUD, from 0–100%. **HDR output** defaults to Auto: it decides at launch whether the display reports HDR support, using SDR otherwise. Restart to re-check after changing displays or display settings. Off forces SDR; On requests HDR with SDR fallback. Changes need a restart; **HDR status** explains the current output.
- **Original colour filter** blends from natural colours at 0% to the game's full grade at 100%. **Speed blur** offers Off, X360 or Strong.
- **Detail distance** offers PC, Far (2x) or Max (4x). **HD textures** and **Xbox 360 menu art** choose PC or installed X360 textures and need a restart.

## Effects

- **Variable refresh pacing** needs Native full screen and a compatible display.
- **120 Hz simulation** is an experimental option for smoother, more responsive driving. It starts Off. Turn it On and choose **Restart game** to apply it.
- **Post-processing** selects X360 effects or the PC treatment. **Tone curve** changes the brightness curve; **Tone curve glow** changes its spread.
- **Bloom strength** runs from 0–200%; 100% is the normal strength. **Bloom style** changes the glare's shape, and **Highlights** chooses soft Roll off or flat-white Clip. These last two affect X360 post-processing.
- **Smooth sky gradients > Smooth** softens steps in sky gradients.

## Lighting

- **World lighting** chooses Neutral daylight or Original lighting. **Time-of-day colours** selects PC or X360 scene lighting; **Scenery lights** adds the matching console lamps.
- **Tunnel shadows** either fade as in the PC game or stay visible with Keep. **Sun shadow coverage** changes how sun shadows cover the scene; shadow quality is in the game's Video options.

## World

- **Grass**, **Tree shading**, **Water**, **Building glass**, and **Wall and kerb depth** choose PC or X360 surface detail and lighting. **Particles** offers Retail, Physical, PC and X360.
- **Road reflection** changes wet-road sharpness. **Rain ripples** adds rings to wet roads; **Raindrops on the lens** chooses console drops or PC drops, including their original placement before post-processing.
- **Load scenery ahead > Ahead** loads scenery earlier.
- **Smooth cut-out edges** softens fence, leaf and grass cut-outs. It is Off by default and requires **Picture > Anti-aliasing** at **2x or higher**; it has no effect with anti-aliasing Off.

## Cars

- **Headlamp glass** defaults to Clear for transparent covers over the reflectors. Retail keeps the original lamp shading and is used by both retail looks. Native PC glass stays unchanged.
- **Car paint** selects the PC highlight or the console's sun-coloured highlight. **Car glass** changes window opacity and reflections.
- **Tyre and badge detail** adds surface relief; **Paint flake** adds close-up sparkle. Their X360 choices need X360 Car paint too.
- **Car reflections > Sharp** adds finer reflected detail and uses more memory; Standard keeps the original. Changes apply while playing, with a brief pause to rebuild the picture.
- **Arrest scenes** chooses PC or installed X360 scenes and needs a restart.

## Rays

Choose ray-traced shadows and wet roads here. Experimental options include bounce light and path tracing.

## Mirror

- **Mirror brightness** ranges from 50–200%, or Follow main view. 100% is the PC default; the console value is marked X360.
- **Mirror resolution** chooses PC (256x256) or 50%, 67% or 100% of its on-screen size. Higher values make it sharper.
- **Mirror world detail** chooses reduced PC scenery or the same detail as the main view.
- **Mirror view** offers natural views from 45 to 90 degrees, or the PC's wide, squeezed view.
- **Mirror fog** adds distant haze. **Mirror anti-aliasing** smooths edges using the main view's anti-aliasing setting.

## Display

- **Window mode** switches between Full screen and a resizable Window.
- **Full screen** chooses Borderless (default, recommended), Native, or Auto (Native on the Mac screen, Borderless on a TV or other display). Changes apply while playing; for Native, also set **Window mode > Full screen**. Native uses its own macOS Space so Game Mode can engage; macOS controls whether it does. **Known issue with Native:** on some Macs, macOS can drop the graphics chip to its slowest speed during long, busy scenes (big pursuits) and not raise it again, so the frame rate falls to about a third until you leave Native. If that happens, switch to Borderless.
- **Frame rate limit** offers Off, 120, 60 or 40. Display refresh affects the result: 40 on a 60 Hz screen gives 30 fps.
- **Quit game** and **Restart game** need a second press within four seconds. Settings are saved; race progress since your last save is lost.

## Capture

- **Keep the last 30 seconds** arms replay. Choose **Save last 30 s** to save a clip. Keyboard and controller shortcuts are in the same tab.
- **Video clip** starts recording the game picture and its sound; select it again to stop and wait for **Clip saved**. Clips go to Movies/NFSMW (**Show clips in Finder** opens it); **Clip resolution** picks 1080p, 1440p or 4K. Recording always starts Off and works with HDR on; the F10 panel is not recorded.
- **Live streaming** lets you enter a YouTube stream key. **Remember on this Mac** is checked by default and keeps the key in this game's save folder across quits and updates. Uncheck it before saving to keep the key until quit and clear any remembered key. Choose **Go live** to start streaming. **Stop live** ends the broadcast, and **Forget stream key** also removes the key.

## Audio

- **Output > Automatic** chooses a supported format. You can also request Dolby TrueHD 5.1, Dolby Digital Plus 5.1, Dolby Digital 5.1, PCM 5.1 or Stereo.
- **Playing now** shows the actual format and device. Check this after changing a TV, receiver or audio connection.
- **Speaker layout** chooses the game's original surround angles or ITU 5.1 angles; restart to apply.
- **Engine sound > Retail** keeps the original placement. **Realistic** places sounds around the car and its engine. **Peak limiter** helps stop loud sounds distorting.
- **Sound mix**, **Reverb**, **Music**, **Police radio** and **Cutscene audio** choose PC or installed X360 sound. Reverb needs a restart. Look presets do not change these.

## Controls

- **Button that opens this menu** chooses the F10 button.
- **Button layout** selects PlayStation or Xbox. **Button prompts** chooses Automatic, Console glyphs or PC keycaps; restart after changing prompts.
- For PlayStation trigger pedals, bind Accelerate to R2 and Brake to L2 in the game’s **Options > Controls**. Choose Control type 1 to use your saved bindings.
- **Split-screen (second controller) > 2 (split-screen)** enables the two-controller option after a restart. Split Screen is in Quick Race; this feature is in development.
- **Rumble** also needs the game's own Rumble option on. Cobbles and prop-hit settings add road texture and impact-based feedback. DualSense adaptive triggers, lightbar, trigger road loading and player indicator LEDs are built in and On by default on supported controllers.
- **Control type** offers X360 driving layouts; Type 1 keeps your bindings and Types 6–10 steer with the D-pad. **Steering dead zone** and **Steering response** change stick feel. Find **Speed-reactive chase camera** in Gameplay.

## Driving layouts

**PlayStation** follows the PS2 layout: Cross accelerates, Square brakes, L1 uses nitrous and R1 is the handbrake. The right stick up/down also gives analog gas/brake. R2/L2 shift gears.

**Xbox** uses RT for gas, LT for brake, A for handbrake, B for nitrous, X for speedbreaker and Y to look behind.

Before you choose a layout, the active controller uses its own console's layout. If gas is on A and the triggers shift gears, choose **Controls > Button layout > Xbox**.

On a PlayStation controller, bind Accelerate to R2 and Brake to L2 in the game’s **Options > Controls** for trigger pedals. Your other saved bindings, including the right stick, remain available. On DualSense, a trigger bound to gas has a light rising spring, brake gets firmer late in its travel, and gear shifts keep their click. These effects follow the binding automatically.

## Type with a controller

The on-screen keyboard appears when you select a text field with a controller, including a profile name or the Help report's Note.

- Move with the D-pad or left stick. **Cross / A** types the selected character.
- **Circle / B** deletes. **Square / X** accepts the text. **Triangle / Y** cancels.
- **L1 / LB** changes letter case; **R1 / RB** changes to symbols.

You can also use your Mac keyboard. Follow the displayed buttons: text entry uses different actions from F10 navigation.

## Gameplay

- **Markers per Rival** chooses 1–6 reward cards after a Blacklist win; the original game allows 2. **Heat Level > Game** follows the career, or choose a fixed level from 1–6.
- **Disable rival catch-up > On** stops rivals speeding up just because they are behind. Off keeps the original rubber banding.
- **Black Edition Content** enables its bonus content. **Starting Bonus ($10,000)** pays once when you choose a career's first car. The skip options skip the career prologue or startup movies.
- **LAN play (beta)** needs a restart and Macs on the same network. **Language**, when shown, selects installed text languages; Auto follows your Mac where possible. Speech stays as installed.
- **Unlock All** and **Open Map** affect your save or career progression. Back up your career before experimenting; turning an option off does not undo everything you bought or did.

## Help

- **Online** holds update actions and **Discord status**. Discord status is off by default and needs Discord running on this Mac.
- **Guide** opens this document. See **Testing tools > Last second** for performance and **Audio > Playing now** for sound output.
- Under **Report a problem**, choose **What's wrong** and add an optional **Note** describing what happened.
- **Save report** collects a screenshot, recent performance, logs and settings. **Testing tools > Show reports in Finder** opens the saved folder.
- In public builds, **Send to GitHub** reviews saved text before an explicit public post or **Copy text & open GitHub**. **Post on Discord** reviews its shorter text before copying it for you to paste. Cancel is selected initially; screenshots start Off.

## Testing tools

- **Performance overlay** shows Compact numbers or Full details and a timing graph while you drive.
- **Show logs in Finder** opens the current logs. **Full diagnostic logging** collects extra detail from the next launch; turn it off after reproducing the problem.

## Update the game

Open **Help > Online > Check for updates**. It checks GitHub when you press it.

When an update is available, select **Update now**. It downloads and prepares the update for the next launch. Follow the status, then quit and reopen the game when it is ready.

**Cancel update** stops a download, preparation or ready update before the next launch. **Retry update** starts again after a failure or cancellation. **Testing tools > Open log** shows details if something goes wrong.

Update now needs the original PC and any selected Xbox 360 sources remembered by Setup to remain available. If they have moved, run the latest Setup again and select them. Players on 4.2.0 use its browser link to download the new Setup, quit the game and run Setup manually; 4.2.0 does not download or prepare updates itself. Careers and settings are kept.

## Report a problem

Open **Help > Report a problem**, choose **What's wrong**, add a **Note** and select **Save report**. Saving a report does not send it anywhere.
This report exporter and its privacy sanitizer are Mac-only; Windows does not use this report path.

The F10 report UI and GitHub CLI submission route are Mac-only; Windows keeps its original game UI and can use the GitHub issue page manually.

In public builds, **Send to GitHub** shows the exact saved text for posting. Only allowlisted diagnostic numbers and error counts are included; raw logs are never attached automatically. Unavailable and shortened sections are marked. **Cancel** is selected initially.

If the optional GitHub CLI is installed and already signed in, **Check GitHub account** contacts github.com for identity only. The credential used for that check stays fixed for this review, even if the CLI’s active account changes. Review the verified account and **github.com/elforeign/nfs-most-wanted-mac**, then choose **Yes, post publicly** with a fresh press to create one public issue. The pending state disables another submission. A confirmed issue link is kept so attachment problems cannot create a duplicate. If creation is unconfirmed, it may already have succeeded: check GitHub before posting manually. There are no automatic retries or queued posts.

**Copy text & open GitHub** copies exactly the current preview before opening the repository's new-issue page, where you paste the text, enter its shown title and submit it yourself. The page may require sign-in. Clipboard or browser failures keep the preview available for another explicit attempt. After confirmed creation, this action opens the existing issue. **Post on Discord** first switches to its shorter preview; select it again to copy that exact text and open Discord, then paste it in **#bug-reports**. Switching destinations does not send anything.

Screenshot sharing starts **Off**. **Review saved game frame** previews the frame saved with the report, never the desktop. Its saved age is shown; the capture may already have been up to 600 seconds old when saved. Missing or stale saved frames are unavailable. Review the visible pixels for player/profile names, join codes, secrets and personal paths; exclude any frame containing them. There is no automatic pixel redaction. Only after viewing the frozen frame can you select **Include reviewed frame**. That selection keeps those exact pixels and re-encodes them without source metadata as **reviewed-frame.png**. This submission route supports text only: open the issue in your browser and attach that reviewed file manually. A frame preparation failure offers an attachment-only retry; it does not create another issue.

Use **Testing tools > Show reports in Finder** to find attachments. Prefer **reviewed-frame.png** for the selected screenshot. Review the text, screenshots and logs for personal details before posting. Include your Mac model, macOS and game versions, what you did, what you expected and what happened. Please do not attach game files.

You can also open Discord or GitHub yourself:

https://discord.gg/d6HfMwdM9v

https://github.com/elforeign/nfs-most-wanted-mac/issues

## Find logs without opening the game

In Finder, choose **Go > Go to Folder** and enter:

~/Library/Logs/NFSMW-port/

**NFSMW.log** is the newest run; **NFSMW.previous.log** is the run before it. Include the newest log if the game quits at launch.

Setup logs are in **~/Library/Logs/NFSMW-Setup/**. Use Setup's **Show Log** when installation fails.

## FAQ: Why don't the triggers accelerate?

The PS2 layout uses face buttons for gas/brake and triggers for gears. Choose **Controls > Button layout > Xbox** on an Xbox controller. On PlayStation, bind Accelerate to R2 and Brake to L2 in the game’s **Options > Controls**.

## FAQ: Are remapped trigger pedals analog?

Yes; remapped proportional triggers were already supported in 4.2. R2/L2 pressure is proportional from release to full travel, with the game's own small release/full-press clamp. On PlayStation, bind Accelerate and Brake to R2/L2 in the game’s **Options > Controls**. If they still feel like on/off buttons, report your controller model, USB/Bluetooth connection, layout and bindings.

## FAQ: Why won't F10 open?

Try **Fn+F10** on a Mac keyboard, or click a PlayStation controller's touchpad. You can choose another controller shortcut in Controls once the menu is open.

## FAQ: Why is PC retail so bright or yellow?

It uses the PC game's original colour treatment at full strength. Choose **Port (recommended)** for a clearer look, or lower **Original colour filter** to taste. That edit becomes My picks.

## FAQ: Why are some Xbox 360 settings missing?

Some need files from your own Xbox 360 copy. Setup accepts an .iso, extracted folder, .zip or .7z of the USA or European (PAL) retail game.

## FAQ: What can I use in Setup?

Best of all worlds: The PC game on your Mac, with console-inspired bloom, colour and car detail already included, plus more Xbox 360 features from your own console files.

- Choose your own installed PC game folder, or pick its speed.exe. You need version 1.3.
- Or choose a .zip or .7z of that folder, or your original PC discs as .iso images or mounted/inserted discs. For older discs, choose the official 1.3 patch and a compatible 1.3 speed.exe when Setup asks; the disc executable is copy-protected.
- Optional: add your own Xbox 360 files as an .iso, extracted folder, .zip or .7z for more console features. They do not replace the PC game.
- Have a .rar or .bin/.cue? Unpack it to a folder first.

Stuck? See Troubleshooting or ask on Discord or GitHub.

## FAQ: Why does macOS block Setup?

Setup is not notarized by Apple. Dismiss the message, then open **System Settings > Privacy & Security > Open Anyway**. Setup requires an Apple Silicon Mac running natively, without Rosetta.

## FAQ: What if Setup stops with an error?

Read the named step and press **Show Log**. Missing or old Apple Command Line Tools can be installed or updated through Software Update. A failed build leaves an earlier installation in place.

## FAQ: Why does the update check have no answer?

It could not reach GitHub. Press it to retry when your connection is working. For a failed update, choose **Testing tools > Open log** and include that log with your report.

## FAQ: Why isn't Discord showing my game?

Turn on **Help > Online > Discord status**, and run the Discord app on the same Mac. Switching the setting off clears the status.
