# Host render: where it stands (30 Dec 2026; working on the 1S as of build 30; a mode of the app from build 34)

Notes for picking the host render work back up: what works, what we learnt, and the tests still to run. Glasses:
XREAL 1S (firmware 15.1.03.714, pilot 2.1.0). Phone: iPhone 15 Pro Max, iOS 27.2.1. Mac: Apple-silicon MacBook Pro.

How we know each thing is marked: **measured** (seen on the wire, in the glasses' or SDK's logs, or on the glasses),
**read** (static reading of XREAL's SDK or the glasses' compositor, pose and frame path only), or **inferred**.

## Summary

**Where it stands (build 30):** the whole Space drawn per frame from the head, warped late by the glasses at 120 Hz,
with no jitter and no tilt: "the windows didn't budge" (by eye, 53 s; the log agrees). Found in the host render test
(Settings); since build 34 (not yet run on the glasses) the same recipe is the "Glasses hold the Space" switch, below.

The recipe that works, each part found by a test on the glasses:

1. 3D side by side (3840x1080 at 60 Hz from the phone), the glasses' own screen at 154" and 4 m.
2. The glasses in Spatial Anchor, set by hand in their menu: their panels then run at 120 Hz. Scene mode 1 is not
   sent (it drops them to 90 Hz, where 60 frames a second judder and flash). Frame Rate Boost is not the way: asked
   for with Anchor off, the picture went black (by eye, 30 Dec).
3. The head's poses streamed at 1 kHz on a second connection, unpredicted (lead 0 ms). The poses alone switch the
   glasses into host render.
4. Each frame drawn from the newest pose, its details sent over the network (frame info, 102) just before it, with a
   small marker in the left eye's top two rows. The full record painted into the picture is not used per frame.
5. Head tracking that does not chase the accelerometer: the tilt held on the gyro through a turn, and levelled
   gently after (0.3 a second quiet, 0.02 moving, in place of 1.0), on a gyro offset kept between runs.

**The live mode (build 34, "Glasses hold the Space" in Settings):** the recipe above as a mode of the app, with no time
limit, replacing the old 2D switch (scene mode 1 and the record painted into each frame, which never held on a 1S; the
setting's key is kept, so the choice carries over). The test stays, for diagnostics; the two never run together.

- **Shared engine.** `App/Space/HostRenderEngine.swift` holds what the test proved and both use: the record (fixed,
  then per frame with frame info over the network), starting the poses with the tilt hold and gentle pull (only
  while they go), LSR again once they arrive, the end in the test's order (fixed record back with frames straight
  ahead, scene mode 0, record off and poses stopped) and the background task. The live mode runs the test's build 33
  defaults (`PoseTiming.Options.proven`); the test adds its 3 minutes, the glasses' own log, its options and its
  diagnostics. `App/Space/HostRenderLive.swift` runs the mode; `Sources/PocketXRCore/HostRenderLivePlan.swift` decides
  (unit tested).
- **When it runs.** Whenever all hold: the switch on; One family glasses with their control link and head tracking
  stream up; their screen at 3840x1080 side by side (not Ultrawide); the Space head tracked in the room (not Smooth
  Follow, Desktop, Steady or PC VR); the app in front; the test not running. Build 35: no wait for the control
  link's age (the test keeps its 30 s: Android's guard was against scene mode 1 reaching glasses up under 30 s, which
  reset an Aura once, and this never sends scene mode 1). It starts by itself when they come to hold, stops cleanly
  when one goes, and starts again when they are back. The Space stays in 3D: the app asks for 3D side by side as it always does.
- **What it sends**, all sent by the test too: reads of 3D (10273), Spatial Anchor (10404) and Ultrawide (10277) as a
  run starts, and of 10404, Ultrawide and the space mode (10421) again every 3 s while the switch is on (Ultrawide
  turned on in the glasses' menu ends a run; each change of 10404 and 10421 is logged); since build 35 the glasses'
  own log on as the test turns it on (reads of their picture's size and distance and of 10078, then 10280 = 1) and
  off after scene mode 0 (10280, empty); LSR (205) and the poses and frame info (11000) on the poses' connection;
  scene mode 0 (10281, empty) at the end. Never scene mode 1, never Anchor (read only), never Frame Rate Boost.
- **The glasses' log, filtered (build 35, `HostRenderLiveLog`).** Kept so a flash can be explained without filling the
  app's log (its first 120 lines and a ring of the last 400) over hours: `scene_mode changed` always, with its time
  (30 a minute at most); frames in padding colour, the first 5 a minute; leaving and entering host render (`Switch
  perception`, `StopDpRender`, `StartDpRender`, `DpRender Stopped`, `SetSceneMode`, `SetGlassesSceneMode`,
  `PerceptionRecenter`) and a frame's record or details refused (`Warp error`, `Wrong magic`, `Failed to deserialize`,
  `Failed to get metadata`, `frame_id inconsistent`, `meta data too close`, `not shown reason`), the first 5 a minute;
  past those, a count for the minute by kind. Build 36: after a `scene_mode changed` or a `Switch perception` line,
  every event (all kinds, padding included) is logged with its time for the next 20 s, each such line moving the
  window's end on, up to 60 lines a window (build 35's drop at 44.4 s, scene 1 to 0 to 1 in 50 ms with 16 frames not
  shown, came with 26 more events that minute, 8 tracker switches, 6 StartDpRender, 4 StopDpRender, 3 frame_id
  inconsistent, 2 SetSceneMode, 2 DpRender stopped, 1 PerceptionRecenter, whose times the budget hid). The compositor's status line only when its scene, tracker, display rate or
  src size changes (not the frames coming in, which jitter; at most 6 a minute) and once every 5 min; the error
  counts only when one rises, as the rise since the last line, at most every 20 s (counters that start again move the
  base, said once); `dpu0 fps` only when it moves by more than 1; everything else dropped. The line of numbers once a minute adds the drops (scene
  1 to 0 while it holds), padding colour frames and the rise of the error counts since the last one, and goes out early
  for a drop.
- **Anchor is the space mode, 10421 (build 35's run, measured).** Host render started about 5 s after launch, at
  120 Hz. The wearer turned Anchor off in the glasses' menu at 103.6 s: the glasses switched tracker (perception 1 to
  2), their display went to 60 Hz, and 10421 read 1 three seconds later; Anchor back on at about 119 s, the display
  went to 120 Hz and 10421 read 0. 10404 read 0 all through (as in build 34, with Anchor on), and the earlier runs
  agree (build 32's link open read 10421 = 1 in Follow; builds 33 and 34 read 0 with Anchor on, at 120 Hz). So 10421
  reads 0 with Anchor on and 1 with it off (Follow); what 10404 is stays unknown (still read and its changes logged,
  nothing depends on it). Host render stayed on (scene 1, tracker 100) through both switches, at 60 Hz with Anchor
  off. Since build 36 Anchor is taken from 10421 (nil until it answers on a link, never taken as 0), and the 60 Hz
  line says to turn Anchor on when 10421 reads 1.
- **Settings changes while it runs.** A settings job (2D or 3D, Steady mode, Ultrawide) reaching the glasses' settings
  thread is held there, as during the test, but the first one held asks the app to end host render now
  (`SettingsControl.onHeldJob`): the end's scene mode 0 lets it go on, and host render starts again 3 s after, if the
  conditions still hold. The hold starts when the run's first step (`TestStep.liveStart`) runs, after every job queued
  before it.
- **Anchor while host render isn't running.** With the switch on, the glasses' Anchor holds the picture whenever host
  render doesn't (a pause, a retry, Smooth Follow, Desktop pinned), so the app's own head turn would move the windows
  twice: the Space is then drawn head fixed, as in Steady mode, and from straight ahead, as host render's first frames
  are. Since build 36 it goes by 10421 reading 0 (above; builds 34 and 35 went by 10404, which never read 1, so it never
  ran); each start logs the value. Not yet seen on the glasses: whether the windows jump at the hand over, by
  however far the glasses' own Anchor straight ahead is from the app's recentre (the app can't read the glasses' one).
- **Starts that fail:** after three in a row (no answer, the poses never arriving, a scene mode 1 seemingly left on)
  it stops trying: "Host render couldn't start; switch it off and on to try again". A new control link or the
  screen coming back also starts the count again.
- **The line under the switch:** "Host render on" while the poses reach the glasses with each frame's details, with
  the display rate the glasses' own log gives (build 35; their status line's fps pair, `dpu0 fps` or a brightness
  line, only from lines that say host render runs, and snapped to 60, 72, 90 or 120 so 119.4 is 120): "Host render
  on, 120 Hz", "…, 90 Hz", "Host render on, 60 Hz (turn Anchor on in the glasses' menu for 120 Hz)" when 10421 reads
  1, else "Host render on, 60 Hz (120 Hz seen with Anchor on in the glasses' menu)". A run that
  ends logs what the glasses' numbers had since the last line of them.
- **The glasses' log left on:** a link lost mid-run turns only the phone's side off; the next link on the One family
  sends 10280 empty once (`netLogLeftOn`, kept across launches until an off is answered).
- **Background:** ends within the background task's time (scene mode 0 out), and starts again in the foreground.
  **Screen gone:** the poses stop at once. **Poses lost** for 3 s (their connection): the run ends and tries again
  10 s later, as after a start that didn't come up. **A new control link:** ends, and starts again on the new one.
- **Drops:** the glasses leaving host render by themselves show in their filtered log (above) and in the line of
  numbers; in the test they went back in by themselves while the poses flowed, so nothing is sent for it.

**Still open:**

- The glasses sometimes leave host render by themselves and come back within 40 ms; flashing can follow. Not seen in
  build 30's 53 s; they came late in three-minute runs. Upstream Android met the same on an Aura and gave its version
  up. Leads: who orders the exit (the log filter keeps those lines from build 31), going back in too soon, no
  heartbeat on the poses' connection.
- The live mode: build 34 held 350 s on the 1S with every pose and frame info delivered and a clean stop, but the
  wearer saw a few flashes. Build 35's filtered log caught a drop at 44.4 s (scene 1 to 0 to 1 in 50 ms, 16 frames
  not shown) followed by tracker switches and display restarts; whether a button or a recentre came then isn't known,
  so build 36 logs the whole sequence around a drop.
- **Solved in build 37: the flashing in Follow.** Build 36's full sequences showed that in Follow (10421 = 1) the
  glasses take the picture back for their own tracker every 3 s or so: `SetSceneMode 0`, perception 100 to 2,
  `StartDpRender`, then `SetSceneMode 1`, perception 2 to 100, and a `PerceptionRecenter error: 4`, all in about
  30 ms, a flash each time, with the display at 60 Hz. With Anchor on (10421 = 0) none of that came, and host render
  held at 120 Hz. No command is known to stop it, so since build 37 host render pauses in Follow ("Paused: turn
  Anchor on in the glasses' menu for host render") and the app draws the head's turn itself; Anchor back on starts it
  again. Build 37 on the 1S: Follow chosen at 56.7 s, read at 58.8 s, host render off cleanly at 59.4 s (one flash
  from the glasses in between); Anchor on at 99.0 s, host render on again at 103.1 s at 120 Hz. With Anchor on, one
  drop in about 2.5 minutes remains (build 36, at 49.5 s; the same sequence, so the glasses' own doing there too).
- PC VR crashed twice when tapped in build 35 (not investigated; left for now). Since build 38 the tilt hold and gentle pull are on in every mode (normal mode, Steady, PC VR
  and host render all draw from the one fusion), as the gyro's offset from real stillness (build 33) already was; the
  host render test's Tilt pickers can still turn them off for its run, and its end puts them back on.
- Normal mode's field of view: build 39's "Field of view check (60 s)" measured the 1S's own picture in 3D and 2D at
  several sizes and distances (24.5 degrees tall in 3D at size factor 1.00, 27.0 in 2D 1920x1200, against the 25.8
  drawn until then), and build 40 draws normal mode with that rule (2 atan of the size factor times the smaller of the
  width and height limits), the size factor read every 3 s. Still open: other One family models (only the 1S was
  measured; their reference size is read from the glasses, their fx from the factory calibration). See
  docs/FIELD-OF-VIEW.md.
- Anchor is set by hand, in the live mode too (it is only read). (The test can no longer ask for Frame Rate Boost; it
  only sets it off if a run of builds 27 to 30 left it on.)

**Earlier findings that still stand:**

- **Build 17 (superseded by build 23, which sends no scene mode 1): send scene mode 1 before the poses, and the
  glasses warp at 90 Hz from the start** (measured,
  and by eye: "it looked great"). They choose their display rate at the moment the pose stream switches them into
  host render, and only choose 90 Hz if scene mode 1 is already set. Sent after the poses (our old order), they stay
  at 60 Hz, and 60 Hz is what showed most of the jitter. See "Solved: 90 Hz from the start" below.
- **Frames drawn per frame (builds 18-22): clean at 60 and 120 Hz, flashing at 90 Hz** (measured, by eye and in the
  glasses' log). With each frame drawn from the head and its details sent over the network, the picture is steady
  while the glasses show it at 60 Hz or at 120 Hz (Anchor), and flashes constantly at 90 Hz: for a single frame the
  whole scene sits about 20 px off. Scene mode 1 is what puts the glasses at 90 Hz, so build 23 no longer sends it.
  See "Frames drawn per frame" below.
- **Host render works on the 1S from an iPhone** (measured): scene mode 1, a record in each frame's top two pixel
  rows, and head poses streamed to the glasses' remote tracker. 2D and 3D side by side both hold; the glasses' screen
  must be set to 154" at 4 m.
- **XREAL's SDK on a Mac: test failed.** HelloMR (SDK 3.1.2) never got the 1S into 3D or host render, so the
  recordings show a session that did not work. In it the SDK streamed raw poses at 50 Hz and sent frame info for
  frames drawn 75 ms ahead (measured), but that may not be what a working session sends. Not evidence either way.
- **The glasses' true field of view comes from their factory calibration** (measured, SDK log): 24.7 deg tall in 3D
  side by side, 27.4 deg for the full 1200-row picture. Pocket XR's fixed 25.8 deg is 4-6% off.
- **RealWarp, a working third-party Mac app, does it the SDK's way** (measured, 29 s on the 1S): one raw pose per
  frame (60 Hz) **with the angular velocity in field 7**, and a frame info message (102) per frame, drawn 55.7 ms
  ahead. No scene mode command and no LSR message (205) during the recording. Its users report no jitter. So the
  angular velocity is the prime suspect for what Pocket XR is missing; build 11 can send it.
- **Still reliable from those recordings:** the field of view (from the glasses' own calibration, logged by the
  SDK), the pose message's field numbers (field 7 = angular velocity), and frame info's layout.

## Solved: 90 Hz from the start (build 17)

**The jitter was mostly the glasses warping at 60 Hz.** Under host render the glasses take the phone's 60 frames a
second and show them at either 60 or 90 Hz, re-warping the last frame to the newest streamed pose in between. At 90 Hz
the picture holds steady; at 60 Hz it jitters in proportion to head speed. The iPhone's output is capped at 60 Hz, but
that is fine: the 90 Hz comes from the glasses, not the phone.

**What decides 60 or 90** (measured in the glasses' own log, builds 15-17; mechanism inferred):

- The glasses switch into host render when the head-pose stream reaches them naming their remote tracker
  (`SetPoseGuid`, then `scene_mode changed from: 0 to 1` and `Switch perception type from 2 to 100`). Scene mode 1
  (10281) is not what switches them; in build 15 they switched about 2 s before our scene mode 1 went out.
- At that moment they work out their display rate (`Change from vo info resolution:A ... to ... resolution:B`,
  then `Current brightness perception_type:100 oled_resolution:B key 0:HZ:0`). Resolution 1 is 60 Hz, 3 is 90 Hz.
- If scene mode 1 is already set, they pick 3 (90 Hz). If not, they pick 1 (60 Hz).
- They do not work it out again while host render holds, so a scene mode 1 sent afterwards changes nothing. Only
  leaving and re-entering host render does: every drop we logged came back at 90 Hz, because by then scene mode 1
  was set. That is why some earlier runs reached 90 Hz part-way through.

**The order that works:** scene mode 1 (10281 = 1) first, then the record in the picture and the pose stream, then
LSR (205) again. Build 17's log:

```
388.02  scene mode 1, host render on (10281) -> result 0
388.03  streaming the head's poses to the glasses
388.09  [Flinger] scene_mode changed from: 0 to 1
388.10  [Dove] Change from vo info resolution:1 ... to new vo info resolution:3
388.35  [Dove] Current brightness perception_type:100 oled_resolution:3 key 0:90:0
398.65  status: scene:1 percep:100 fps:60_90 src 3840x1078
```

Held at 90 Hz for the rest of the run with no drops. The glasses' error counts for the run were tiny (not shown 3,
address mismatch 1, pose error 3).

**Settings for the test** (Settings, The Space, developer; builds 17-22): "Scene mode before the poses" on did the
above. "Re-enter for 90 Hz" was a fallback: if the glasses' log still showed host render at 60 Hz a few seconds in, it
sent scene mode 0 and 1 once more (one brief flash) and they came back at 90 Hz. With the new order it was not needed.
Since build 23 both are one choice, "Glasses display rate": "90 Hz" does the above; "Their own" (the default) sends no
scene mode 1 at all (see "Frames drawn per frame").

**Other things learnt along the way:**

- The glasses' display mode (10078, read only) reads 5 (3840x1080 at 60) in 3D side by side from the iPhone. Setting
  it (10079) was not needed and stays unsent.
- The 1S display can run at 120 Hz from 60 Hz input too: in Anchor mode, with scene mode 1 not yet set, host render
  came up at `fps:59_120` (build 17 on; see "Frames drawn per frame"). With scene mode 1 set the glasses choose 90 Hz.
- **Pose lead: keep it at 0.** Any lead above 0 made the whole scene jump about 10 px from time to time.
- **"Drawn per frame" with the full record in the picture fails:** with a record that changes every frame, the
  glasses drop out of host render every 1-7 s, with their `addr_mismatch` count rising at each drop (their
  `pose_error` count does not move). The fixed record (no turn, frame 1, the glasses do the whole warp) holds. Since
  build 22 the per-frame details go over the network instead; see "Frames drawn per frame".
- The glasses' log lines that matter here are kept in the app's log since build 15: `vo info resolution`,
  `low_delay_config enable`, `dp edid`, `dpu0 fps`, `recenter costs`, and the perception and brightness lines.

**Still to do:** use the same order (scene mode 1 before the poses) outside the developer test, wherever the app turns
host render on ("Glasses hold the Space" in 2D, and any 3D path).

## Frames drawn per frame (builds 18-23)

With the fixed record the glasses do the whole warp, so only what is straight ahead when the test starts is ever
drawn. To show the whole Space, each frame has to be drawn from the head and tell the glasses which pose it was drawn
from.

**How the details travel (build 22, "network only").** Before each frame the phone sends frame info (render message
102) on the pose connection: the frame number, the pose, its time on the glasses' clock, each eye's tangents. In the
picture there is only a small record (magic `bb 0e 63 7b`, the frame number and a time; 21-22 bytes, 225 pixels at
the top left of the left eye). The glasses read one record from the start of the picture and look the rest up by
frame number (read). The full record redrawn every frame (about 1,500 changed pixels per eye) made the glasses leave
host render every 1-2 s; the small one cut that to one drop every 8 s or more (measured).

**What decides the glasses' display rate, in full** (measured, builds 17-22):

- The rate is worked out at every entry into host render, including the automatic re-entry after a drop.
- Scene mode 1 (10281 = 1) set at that moment: 90 Hz (`oled_resolution:3`).
- Not set: the rate of the glasses' own mode. Normal (perception type 2): 60 Hz (`oled_resolution:1`). Anchor
  (perception type 1): 120 Hz (`oled_resolution:4`, status `fps:59_120`), with the whole picture shown, not cropped.
- The pose stream alone starts host render and brings the glasses back after a drop; scene mode 1 is not needed for
  either (inferred from the log's order of events; build 23 tests it for a whole run).
- So a run that starts at 60 or 120 Hz with scene mode 1 sent after the poses falls to 90 Hz at its first drop.

**The flash at 90 Hz** (measured by eye; the glasses log nothing for it, and between drops none of their counters
move, though each drop adds a few to `not_shown` and `addr_mismatch`):

- Frames drawn per frame at 60 Hz in, 90 Hz out: constant flashing. For one frame the whole scene is about 20 px
  off, about 0.4 degrees, roughly one or two frames of head motion.
- Giving each frame's pose a time in the future ("Predicted") instead of now changes nothing.
- Fixed frames over the same network path barely flash (only around drops), so it is the pairing: the glasses warp a
  picture with a neighbouring frame's pose. Our picture and its record reach the display in one transaction and the
  encoder self-check passes on every record, so the mix-up is after the picture leaves the app (inferred).
- At 60 Hz out and at 120 Hz out there is no flashing: 33 s and 39 s clean while turning, until the first drop. Both
  runs then came back at 90 Hz (scene mode 1 was set by then) and flashed. At 90 Hz every picture is shown for one
  and a half panel frames; at 60 and 120 for a whole number.

**Drops** (measured): at 60 and 120 Hz, one after 33 s and one after 39 s; at 90 Hz one every 2-10 s once they start.
The glasses log no reason before `scene_mode changed from: 1 to 0`. Cause not known. A drop and re-entry at the same
rate takes about 40 ms; with a rate change about 300 ms.

**Build 23 (run once, Anchor, 3 minutes):** scene mode 1 is not sent ("Glasses display rate: Their own"); scene
mode 0 still goes out at the end (if the control link is still the one the run started on). Measured:

- The poses alone started host render, at 120 Hz, and it held for 169 s with no drop and none of the glasses'
  counters moving. No jitter and no flashing in that time (by eye).
- Two drops followed, 8 s apart, the first while the head turned at 123 deg/s. Both times the glasses came back at
  120 Hz within about 50 ms. So scene mode 1 is not needed to enter, to hold, or to come back, and without it the rate
  is kept through a drop.
- Flashing was seen again in those last 10 s, at 120 Hz (every status line reads `fps:59_120`). So 90 Hz is not the
  whole cause of the flashing: it has followed the first drop and re-entry in every run where it started part-way.
- New, cause not known: on quick head turns the whole scene turned by about 5 degrees one way or the other. Nothing
  in the glasses' log goes with it.

**Build 24 (one 22 s run, Anchor, 120 Hz, no drop):** logging only. It measures the roll of the pose Pocket XR streams,
against the level room, before each quick head turn and after 2 s of calm, and shows the first line of each kind in the
glasses' own log that the filter drops.

- The tilt is in our own pose and it stays: roll 0.7 deg, then 2.5 after turning 37 deg left, -2.7 after 61 deg right,
  4.4 after 66 deg left. It does not fall back in 2 s of calm, though the fusion pulls its tilt to the accelerometer's
  at 1/s. So gyro and accelerometer agree that the glasses are tipped by that much after the turn: most likely the
  head's own roll as it turns (not confirmed against a real level edge). The scene is drawn level with the room, so it
  looks tilted against the display. Nothing in the glasses' log goes with a quick turn.
- The glasses' log holds their own timing every 10 s: `[input_latency]` about 27 ms, `[new_frame_apply_latency]` about
  19 ms, `[get_frame_latency]` about 0.5 ms, `[warp_timing]`, `dp fps:60.00` beside `dpu0 fps:120.00`.
- When the poses' connection opens they log `LeopardServer new connection(3)!` and `check keepalive 3 false`. Whether
  a keepalive is expected on that connection is not known (a lead for the drops).

**Build 24 again, from Follow and then from Anchor (to test "the tilt is state the glasses keep from Anchor"):** the
tilt is there in both, so it is not Anchor's. From Follow (perception type 2, 60 Hz) the glasses left host render 4
times in 74 s, each with the head turning (54 to 197 deg/s in the half second before), and came back within 20 ms each
time; that run flashed. From Anchor (type 1, 120 Hz) there was no drop and no flashing in the 10 s it ran. At 60 Hz the
glasses' own timing reads `[input_latency]` about 10 ms and `[new_frame_apply_latency]` about 5 ms (27 and 19 at 120
Hz). The glasses' log has `CheckAndOperateLifecycle: id=nr_perception_id_#dof lifecycle=#, counter=#` 22 times and
`TriggerPluginLifecycleRelease!` / `Stop!` 18 times in the Follow run, 6 in the Anchor run: not shown in full yet, a
lead for what makes them leave.

**Build 25 (as planned, before its run).** Seen in build 24's run: the window slides smoothly while the head turns fast, and as the
turn ends the scene is tilted about 5 degrees and stays so until the next turn. Two things in our own poses can do
that. The head's real roll (build 24 measured 2 to 7 degrees of change across those turns, against the level room). And
the windows' frame: a recentre takes the head's pitch as straight ahead (`recentreFollowsTilt`), so the frame the
windows are drawn in is pitched, and in it a level head reads a roll that grows with its heading (5 degrees down at
the recentre: 4.3 at 60 degrees). Build 25 adds "Head roll: left out" (`PoseTiming.Options.noRoll`, the default):
`PoseTiming.withoutRoll` takes the roll, both kinds, out of every pose sent and of the pose each frame is drawn from, so
the windows stay square to the display; in frames drawn per frame the wallpaper's roll is taken out against the level
room, so with a pitched recentre it turns a little against the windows as the head turns and isn't warped exactly (0.6
degrees at 5 degrees of pitch): recentre looking level for this run. If the tilt goes, it came from our poses, and each
turn's log line says, of the tilt after the turn, how much was real roll and how much the frame (the roll in the
windows' frame, and how far up straight ahead was set). If it stays, the glasses add it. Not levelled: the angular
velocity fields. Within 3 degrees of straight up or down the roll is left in (a jump there).

**Build 25, run in Anchor (120 Hz) with the roll left out:** the windows now turn with the head's roll, as meant, but
in steps, not smoothly; before the test (the app's ordinary Space) they counter-turn smoothly. So the steps are not the
roll in our poses: none was sent, and straight ahead was set 0.6 degrees up, so the windows' frame added none either
(the head's real roll after the three quick turns read -0.3, 1.8 and -3.9 degrees). Something in the glasses turns the
picture about the view axis in steps. A lead, not shown: their `[warp_timing]` line reads `offset:19(608) special:2(384)
get_frame_and_gdc_conf:0(128)` under host render against `offset:4(128) special:6(896) get_frame_and_gdc_conf:5(768)`
in their own Anchor, and they log `config_gdc Task queue of size 1 is full, Discarding the new task` at a drop, as if
under host render most of the warp were a plain shift and the full remap (which a roll needs) were set up rarely. Next:
fixed frames, where the glasses do all the warping, with the head tilted slowly.

**Build 25 again, fixed frames (the glasses do all the warping), Anchor, 120 Hz, the head tilted slowly:** with the
roll in the poses the windows stay locked in the room while the head tilts, "not a single pixel", smoothly. With the
roll left out of the poses they turn with the head in discrete steps. A picture warped by our poses alone could not
move against the display at all with no roll in them, so the glasses also turn the picture by something of their own
(their gyro is the obvious candidate) and come back to our pose in steps. The size of a step, and whether it is a
threshold or a period, is not measured. What follows: the poses sent must agree with the head's real motion, roll
included, and leaving the roll out is not a way round the tilt. No quick turn was made in this run, so whether the
tilt at a quick turn's end shows with fixed frames is still open.

**What the tilt after a quick turn is, as far as the numbers go.** Build 24's three clean quick turns read, against
gravity: roll 0.7 before, 1.6 as the turn ended, 2.5 after 2 s calm; 2.6, -3.6, -2.7; -2.8, 4.2, 4.4. The roll that
stays is most likely the head's own (a head turned 60 degrees to one side rolled about 5): the tracking would let an
error of its own go at 1/s, and this stays. Not checked against a real level edge. The glasses counted no frame not shown, skipped or with a pose error in that run, so frames
thrown away in the turn are not it either. In the glasses' own Anchor, before build 25's test began, the user saw the windows "tilt smoothly (not quantized) the
opposite direction of my head".
What is wrong under host render with frames drawn per frame is that it arrives in a step as the turn ends. Why is not
known. Two things could do it, and build 26 has a switch for each:

- The glasses handle a roll we drew into a frame differently from one their warp adds. With fixed frames their warp
  does the whole roll and it is smooth (slowly, at least).
- Our pose leaves the gyro's path for a moment in a quick turn: the sensor sits ahead of the neck, starting and
  stopping a turn might push it sideways by 2 to 3 m/s2 (250 deg/s reached in 0.15 s, 10 cm from the neck's axis), the
  10 percent magnitude check lets that through, and `kp` pulls the tilt towards the lean: 2.5 to 3.7 degrees if the
  push lasted 0.3 s one way, less for a push that turns round as the head stops. By the fixed frames' run the glasses
  may show that as steps. All of it an estimate, nothing measured. The readings above moved 0.2 to 0.9 degrees between
  "as it ended" and "after 2 s", which fits but could as well be the head moving.

**Build 26 (not yet run):** two switches, both on by default and both changeable in a run.
"Head roll: the glasses turn it" (`PoseTiming.Options.rollByWarp`): frames are drawn without the head's roll and their
details say so, the poses keep it, so the glasses' warp does the whole roll as it does with fixed frames. The corners
the warp turns in from outside the frame should come out black. Known costs: depth in 3D is a sideways shift in the
frame, so a window off the default distance gets a small up-and-down difference between the eyes when the head is
rolled (shift times the roll's sine), and things drawn square to the frame (the notice, the dock in the Space) turn
with the whole roll. The wallpaper is drawn from the same roll-less pose as the windows (with "left out" it is levelled
against the room instead). "Tilt in a quick turn: gyro alone" (`holdTilt`,
`HeadFusion.setTiltHold`): above 25 deg/s and for 300 ms after, for 2 s in one go at most, the tracking's tilt follows
the gyro alone. Only while the test streams its poses (the app's own drawing reads the same tracking in that time);
as always otherwise. A head kept moving for over 2 s loses the hold until it has been slow for 300 ms, so pause
between turns. The run's last lines say in how many of the tracking's steps the tilt was held.

**Build 26, one 15 s run (Anchor, 120 Hz, the defaults: the glasses turn the roll, tilt held in a turn):** the tilt
still arrives in a step as a quick turn ends. So who draws the roll is not it. One turn only (peak 279 deg/s, the head
then moving for 7.7 s; roll against gravity 1.4 before, -0.6 as it ended, -1.4 after 2 s calm), the tilt held in 28
percent of the tracking's steps, no frame not shown, skipped or with a pose error. The run ended when the glasses'
screen went away (the glasses left host render with the head still, their display went from the phone 80 ms later and
they logged a recentre in their own Anchor): the same three lines as the end of build 25's first run. What starts it
is not known; a press of the glasses' own button is one guess. The second half of the test ("We draw it") was not
run under host render: the test was started and stopped again 2 s later, before its poses began, so what was seen then
("the windows rotate smoothly against the head") was the ordinary Space in the glasses' own Anchor. Still open: "we
draw it" with the tilt held, and a quick turn with fixed frames.

**Build 27: Frame Rate Boost, at the user's ask, to get 120 Hz without the glasses' Anchor. Given up in build 31:
asked for with Anchor off, the picture went black (30 Dec); the switch is gone, and the test only sets it off if one of
these runs left it on. What follows is how builds 27 to 30 did it.** XREAL's
Android library has a Boolean pair by that name, read 10352 (0x2870) and set 10353 (0x2871), found by the user's own
reading of that library; no capture shows either sent, and the same analysis could not show the 1S uses it (on another
model the name is a higher display rate bought with half the rows). The test now reads 10352 after the glasses'
log is on (if it opened), so their own lines may name what the read ran (lines with "FrameRateBoost" in them are kept). With
"Frame Rate Boost: ask for it" (off by default) it sets 10353 = 1 only if that read is a plain flag reading off
(`SettingsControl.plainFlag`: result 0, the usual shape of answer, no text, no second value), reads it back, logs the
screen's mode again (with the switch on), and as the test ends sets it off before scene mode 0: paced as every set, twice at most, counted
as off only when the off itself answers result 0 and the read agrees. Until then a note is kept across launches, and
the next run of the test that gets a plain answer to its read sets it off again first, whatever its switch says, and
does not ask for it again until that off is confirmed. A set the glasses refuse outright, still reading off, leaves no
note. Scene mode 0 waits the usual gap after the off. Not covered: the note is not tied to one
pair of glasses, and if the set changes the display's mode or re-plugs it, the run ends there (the log then shows the
new mode) rather than going on to host render.
The tilt and the drops are there from Follow and at 90 Hz too, so the glasses' Anchor is not known to be their cause.

**The tilt after a quick turn, seen against the room (2026-12-30):** held still after one, a window's top edge looked
not parallel with a real horizontal line, and then levelled itself slowly and smoothly ("hard to tell, but I think").
If so, some of that tilt is not the head's own roll but the tracking's tilt, left off by the turn and then pulled back
by the accelerometer at about a second's pace (`HeadFusion.kp`, 1 per second). With the tilt held in a turn (the
default since build 26) the tilt is the gyro's alone through the turn and 300 ms after, so whatever the gyro gets
wrong in it is there in full when the hold ends; no calibration of the sensor is applied. A sensor merely tilted in
the frame would not do it (gyro and accelerometer turn together); the gyro's axes not matching the accelerometer's,
or not square to each other, would. The size is not measured: the log's roll "as the turn ended" against "after 2 s
calm" moved by 0.9, 0.9 and 0.2 degrees in build 24's three turns (before the tilt was held in a turn) and 0.8 in
build 26's one, which is a hint, with the head's own stillness not known.

**Build 28 (not yet run): that disagreement measured.** Around each tilt hold the tracking now records how far its up
is from the accelerometer's: just before the hold (the last 50 ms or so) and as it ends (the mean of the first 50
steps the accelerometer is trusted in, within 500 ms, and how far they spread), with the hold's length, the fastest
turn and the gyro's sum over it. The test lists the fastest twelve as it ends, signed as the turn is (too much roll
reads with the roll's sign). What it reads is everything the two disagree by: the gyro's error over the hold, but
also what was there before it (hence "before"), the accelerometer's own offset, and the head's stopping, which the 10
percent gate on the accelerometer's size lets through (a large "spread" is a poor reading; a small one is no proof of
a good one, since a push steady over the 50 ms spreads nothing). Reading it:

- "Before" and "after" are each in the head's axes of their own moment, so they do not subtract as they stand: a lean
  fixed in the room moves between roll and pitch as the head yaws. Carry "before" through the yaw psi first (pitch' =
  pitch cos psi - roll sin psi, roll' = pitch sin psi + roll cos psi), then subtract.
- A gyro axis off by a fraction c leaves, after a yaw of psi, about c sin psi in one of roll and pitch and
  c (1 - cos psi) in the other: one changes sign with the turn's direction and stops growing at 90 degrees, the other
  does not change sign.
- An accelerometer offset with a gyro that reads true gives the same pattern (1 degree of it: 0.84 one way, 0.49 the
  other, after 60 degrees), so the fit alone does not say which it is. What tells them apart is the rest: an
  accelerometer offset is there with the head still for a long time (the tracking levels to it, so "before" reads
  zero either way) but shows as the levelled picture being off true level; a gyro term shows only after turns and
  fades. Take nothing out of the gyro on the fit alone.

Nothing new is sent to the glasses, and the orientation is worked out
exactly as before.

**Build 28, one run (Anchor, 120 Hz, the defaults, 94 s of host render, about ten quick 60 degree turns with the
head held still after each):** "hardly any tilts"; one was seen, and it levelled itself slowly and smoothly. Build 28
changed nothing in the tracking (a measurement only), so the difference from build 26's run is in the run. What
differed that the logs show: host render held for the whole run with no drop (not shown 8, pose error 3, both at the
entry), and the gyro's offset had been learnt before it (`biasReady` true; false in build 26's run, where the tilt held
in a turn then ran on a gyro with its offset still in). Which of these it was is not known. The measurement:

- After a quick turn the tracking's up is off the accelerometer's by 1 to 2 degrees (seven calm turns of 56 to 67
  degrees: roll -0.8 to +1.9, pitch -1.1 to +1.9; the largest of all 53 holds that ended calm: roll 3.7, pitch 2.2),
  with a spread of 0.2 to 0.5. That is the size of a tilt that then levels at a second's pace, and fits the one seen.
- The pitch part changes sign with the turn's direction (left +1.0 to +1.9, right -0.5 to -1.1) and the roll part does
  not (+0.9 to +1.9 in six of seven): the pattern of a gyro axis a degree or two off the accelerometer's, or of an
  accelerometer offset that size. This run does not say which.
- "Before" reads 2 to 4 degrees of roll with the sign of the turn about to come (right +1.7 to +4.4, left -1.0 to
  -2.7): the accelerometer reading the turn's start, the sensor pushed sideways, as a lean. So the reading before a
  hold is not a still one, and the hold is keeping pushes of that size out of the tilt.
- The gyro's own sum over a turn has roll at 0.07 to 0.11 of the yaw, the same sign: the glasses sit pitched about 5
  degrees to the axis the head turns about. That is the head's real motion, not an error.
- The head's real roll against gravity, 2 s calm after turning, was +4.3 degrees at one end and -4.4 at the other. A
  scene that stays level with the room then stands 4 degrees off the glasses' own level, correctly, and was not seen
  as a tilt in this run. So what has been called the tilt is the error, not this.
- The tilt followed the gyro alone in 57 percent of the tracking's steps: at 25 deg/s and 300 ms after, the hold is on
  for most of a run of turns.
- The glasses' own log named the Frame Rate Boost read (`NRDpGetFrameRateBoostEnable`, enable false, result 0): the
  pair exists on the 1S, and reads off. Not yet set.

**After a re-plug (2026-12-30, build 28):** "lots of tilts" again. The report of that run, read afterwards:

- **The app was not started afresh**: its log runs on through the re-plug, the test took "control link number 2", and
  the gyro's offset measured in the run before was still in use. So an unknown offset does not explain this run.
- **The glasses restarted** (their log's clock begins again) and were warmer: their log's temperature 1 read 44.6
  where it read 30.3 at the same point of the run before. Android's table for an Aura moves the offset about 0.03
  deg/s over 24 to 43 deg C, a tenth of a degree in a two second hold: far too little for a tilt that is seen.
- **The run itself measured nothing**: 18 s of poses, one quick turn caught, its hold ended at the 2 s limit with the
  head still moving (spread 2.4 deg, a poor reading).
- What is left is the error the run before measured, a degree or two for a 60 degree turn, growing with the turn:
  the pattern of gyro axes a degree or so out of square, which is what the factory's gyro matrix is for (build 29's
  option). How many tilts are seen in a run would then follow how far and how fast the head was turned in it.

**Build 29 (read only towards the glasses; one command more, 10015):**

- **The factory calibration is read** from a One once (twice at most, if the first try gives none, and then only on
  another control link; picking other glasses or axes in the app starts the count again): control request 10015 with an empty request, answered with a JSON of about 200 KB. Android reads it from the
  Aura and the One family (0.5.65, `FactoryCalibration.kt`) and xreal-spatial-desk from a 1S (`xreal.py`,
  `GET_CONFIG`). **Only while the head tracking stream is reporting**, three seconds or more into the control link,
  with nothing else waiting on the settings thread, and never begun during the host render test (one begun just
  before may still be waiting for its answer, 6 s at most; outside the test it may hold one settings job back that
  long). **Start the test ten seconds or more after plugging in**: pressed sooner, the read has not happened, cannot
  until the test ends, and "The factory's" then runs the gyro as it reads (the log says so; the phone does not).
  The calibration kept is the first pair's read: a second pair plugged in later in the same run would get the
  first's matrix. Android 1.6.40 found why
  on an Aura: the read sent 20 ms after the tracking stream connected, before its first report, left that stream
  silent until a re-plug. Logged as "settings:
  factory calibration: ...": the top level keys, the IMU's and the displays' small values as they are (the serial left
  out), the gyro matrix (`IMU.device_1.imu_intrinsics.gyro_calib_mat`) with each axis's scale and its reading of the
  other two in degrees, and each display's orientation in the IMU's frame (`display.target_q_left_display`,
  `target_q_right_display`) as a turn about x, y and z. Nothing in the tracking changes by the read.
- **The gyro's offset is logged** as the poses start and as the test ends ("the gyro's offset ...": measured, in how
  many still spells and how many of them since the sensor stream last opened; from the one saved last time; or not
  known), and when four still seconds first measure it ("probe: the gyro's offset measured ..."). The head tracking
  outlives a re-plug within one run of the app, so an offset measured before a re-plug is still in use after it.
- **The gyro's offset is kept between runs of the app** (per kind of glasses: the Aura's axes or the One family's)
  and the tracking starts from it until four still seconds measure it afresh. This is in the app's tracking
  everywhere, not only the test. Before, a fresh start ran on the raw gyro until then: a tilt held in a turn drifts
  by the whole offset, and outside a hold the accelerometer holds the tilt off by the offset over its gain. It is
  saved only once two still spells one after the other agree within 0.1 deg/s: one spell alone may be a slow steady
  turn. Known and left: every One family pair shares one saved offset, and one learnt with the wrong axes picked is
  saved under the other kind's name; either lasts until four still seconds if it is within 0.11 deg/s of the truth,
  eight in one unbroken still spell if it is further off.
- **Build 33: the offset is learnt as Android learns it** (its StaticDetector), after build 32's three minute run on a
  1S drifted sideways: the old test (four quiet half seconds in a row, the first spell taken whole and each later one
  halfway) took a worn head's slow motion for the offset (y -0.45 deg/s in the first spell, swings of 0.3 to 0.4 deg/s
  later). Now only a window of four seconds counts as still: each gyro axis within 1.1 deg/s peak to peak (50 Hz low
  pass; the limit is measured, up to 1.7 deg/s, for a gyro whose own noise is over it with the accelerometer steady),
  the accelerometer within 1 % of gravity, and the window's four one-second parts agreeing on the mean rate within
  0.029 deg/s (Android has two halves within 0.017; a slow yaw sway of 0.5 deg/s passed those now and then). A window
  within 0.11 deg/s of a measured offset moves it by at most 0.03 deg/s a second (60 s time constant). With nothing
  saved, the first window replaces the offset; a saved one is replaced by a window within 0.11 deg/s of it, or else by
  two windows that share no time and agree with each other within one unbroken still spell (eight still seconds; any
  window that is not still in between drops the first); and two such windows that agree with each other but not with
  a measured offset are taken afresh ("measured afresh" in the log), the way out of a wrong first window. A very slow
  yaw sway (0.03 to 0.05 Hz, 0.3 to 0.5 deg/s) passes the detector near its crests in some phases; its slopes between
  crests are not still, so the unbroken spell is what keeps it out (kept across them, the next crest the same way
  confirmed a window 0.28 deg/s out). Accepted: a turn held steady to a hundredth of a degree a second for eight
  seconds reads as an offset to the gyro alone, so glasses resting through a train's curve or a banked airliner turn
  (0.3 to 1.1 deg/s, the accelerometer steady) can take it in; eight still seconds in straight motion take it back
  out. The still spells counted in the logs are such windows that share no time. A head that is worn is rarely this still, so on the head the offset mostly stays the
  saved one. Offsets are saved under new keys; one saved by build 32 or earlier (the old still check's) is still
  started from, said so in the log, and replaced by the first offset measured, which is saved at once.
- **"Gyro calibration: The factory's"** (off unless chosen): the calibration's gyro matrix on the raw gyro before the
  axes, as Android applies it, if every term is within 0.05 of the identity. For build 28's degree or two after quick
  turns: its line ("the tracking's tilt against the accelerometer ...") with and without says whether the matrix takes
  it off.

**Also learnt:**

- The glasses' reasons for bad frames are kept in the app's log since build 22 (`use padding color reason`,
  `src frame_id inconsistent`, `Failed to get metadata`, `bw decode`, and others). During the flashing none of the
  failure lines appear.
- The phone's clock and the glasses' clock drift apart by about 3 parts in a million at most (the clock offset read at the
  start of runs a minute apart), so a clock offset fixed once per run is fine.
- Poses stay at 1 kHz with lead 0: the glasses warp each frame strip by strip from the newest pose.


**Build 29's runs (2026-12-30): "No difference between the two. Still tilting."** One run with the gyro as it
reads, one with the factory's matrix (the log confirms it in use; the calibration's own lines came before the part of
the log the report kept, so the matrix's values are not known here).

- **Turns that ended calm inside the hold were a degree off at most**, with the matrix or without: roll within about
  half a degree and pitch about +0.9 without it (seven turns of 50 to 60 degrees), roll and pitch 0.6 to 1.4 with it
  (three turns). No sign that the matrix helps; too few turns to say it does nothing.
- **Half the holds ended at the two second limit with the head still moving** (6 of the 12 shown in the first run, 5
  of 10 in the second), and there the accelerometer read 6 to 18 degrees off the tracking's up (pitch always
  positive, +3.5 to +14: the pull towards the neck; roll either way). Past the limit the tilt followed that at 1.0 a
  second: several degrees within half a second, levelling again over the seconds after the head calms. That is the
  tilt seen, and why its count follows how the head is moved: a run of single turns shows hardly any, a head kept
  moving shows many.
- **The gyro's offset was not known in either run**: no two still seconds in 148 s on a worn head. Measured once the
  glasses were put down: x +0.25, y -0.03, z -0.06 deg/s, half a degree in a two second hold. Not the cause; now
  saved, so later runs start from it.
- **This port's pull is Android's of 0.5.10**: 1.0 a second at any speed. Android has pulled at 0.05 with the head
  quiet (under about 3 deg/s) and 0.005 with it moving since 0.5.11, for the same symptom ("the room tilted toward
  that false up at 1 to 2 degrees a second").

**Build 30 (nothing new sent to the glasses):** the host render test's head tracking follows the accelerometer
gently: 0.3 a second with the head quiet (under about 3 deg/s) and 0.02 with it moving, in place of 1.0 at any speed
("Tilt levelling: Gentle", on unless switched to "Hard"). The hold in a turn stays; past its limit a 15 degree false
lean now pulls at 0.3 degrees a second where it pulled at 15. Outside the test the tracking is as it was.

- **Not Android's lowest values** (0.05 and 0.005). A gentle pull shows an error b in the gyro's offset as a tilt of
  b / pull: at 0.05 and 0.005 an offset 0.05 deg/s out is a degree with the head quiet and nearly six after three
  minutes of a head never quiet (the review's simulation). Android can afford them: it learns the offset more
  strictly (four still seconds, later changes trusted only when small) and goes on learning it while worn, pulls at
  0.3 while it is still learning, and settles at 1.0 at its start. This port has none of that; one worn "still" spell
  of two seconds replaces the offset whole and may be a tenth of a degree a second out.
- **Only once the gyro's offset is known** (measured, or saved from an earlier run). Without one the pull is 1.0 as
  before, and the log's "the tilt followed the accelerometer ..." line says how many steps were gentle.
- **Known and left:** a tilt standing when the gentle pull goes on (a turn just before the poses start, or a gap in
  the sensor stream) levels at 0.3 once the head is quiet, a few seconds, not at once; a recentre does not level
  roll; as the test ends the pull is 1.0 again and whatever tilt had built up levels within a second or two.

**Build 30's run (2026-12-30): the tilt is gone.** "The windows didn't budge." 53 s of poses, stopped by the button.

- The gentle pull was in use for every step that followed the accelerometer (32785 of 32785), on the offset saved
  from the last run (x +0.250, y -0.023, z -0.053 deg/s; not measured afresh, no two still seconds on the head).
- Five holds ended at their 2 s limit with the head still moving, the accelerometer then up to 27 degrees off the
  tracking's up (roll +22.1, -26.9, +15.9, +5.5, -5.9). At 1.0 the tilt went after those; at 0.02 it did not.
- One quick turn (393 deg/s) with the head not calm for 48 s after: the roll against the level changed by 0.1 degree.
- No drop out of host render, 120 Hz throughout (fps 60_120, Frame Rate Boost read off, Spatial Anchor read 0 when
  the link opened), and the glasses' error counters did not move after the entry (not shown 531, pose error 21 at
  the entry, as every run).
- Not shown by this run: the drops and the flashing after one, which came late in three-minute runs.

**The 1S's factory calibration, read in this run** (the pair's own; other pairs differ):

- Gyro matrix: scale x +0.63 %, y -0.11 %, z +0.49 %; cross terms 0.1 degree or less. Over a 90 degree turn about x
  that is 0.57 degree. A table of the gyro's offset against temperature is there (16 entries).
- Displays against the IMU: left 1.20 degrees (1.17 about y), right 0.58; the two 0.94 apart. Not the 13 degrees
  another source gives.
- Display: fx 2486.95 and 2482.02, fy 2465.77 and 2465.89 on 1920 x 1200: 42.2 degrees wide, and 24.7 tall over
  1080 rows. The app's normal mode draws a 1S 25.8 tall (the One's published 50 degree diagonal), 4 % more.

## What upstream Android's code says (read 2026-12-30, Android 1.9.5)

Two read-throughs of the Android app's code and its version notes, against what we met here. Nothing was run.

**Its own host render ("Glasses warp") was given up, so it has no cure for the drops or the flashing.**

- A different design: the full record painted into the picture only, no pose stream, no frame info (102), pose GUID
  0/0, one control link. Beta in 0.5.21, off by default, its tile removed in 0.5.36: "the Aura leaves its warp within
  a second when a phone drives it". Android warps late on the phone instead.
- All its evidence is an Aura's. Nothing shows it tried on a One, One Pro or 1S.
- Its drops: "every drop is the glasses' own switch to scene mode 0, 0.6 to 0.7 s after their DisplayPort render
  restarts, which no message can stop" (0.5.32). In the Aura's log the Dove module orders it (`FlingerCtrl::SetSceneMode
  0`) 4 ms before Flinger's "scene_mode changed", after `StartDpRender` and `PerceptionRecenter error: 4`. Our log
  filter keeps none of those three lines, so our reports may lack the line that orders each exit. The Aura's
  `pose_error` stayed 0 where the 1S's rises, so the cause may differ. (Our guess, not Android's: with no poses sent,
  the Aura had nothing to warp with.)
- Going straight back in made it worse there (68 drops in 67 s, then a reboot); from 0.5.32 it waits 2.5 s in scene
  mode 0 and stops at the third drop in 30 s. We let the glasses go back in by themselves within 40 ms.
- It keeps one link to the glasses on purpose ("the glasses never see two links"). Ours is a second connection for
  the poses, with no heartbeat on it, and the 1S logs `check keepalive 3 false` when it opens. Whether that matters
  is not known.
- The 30 s start guard is about the glasses' time since boot, read from the heartbeat's answers, after one Aura reset
  (scene mode 1 sent 9 s after a boot). We wait on the link's age, having dropped those answers.
- 60 frames on 90 refreshes show each frame for 2, 1, 2 refreshes (0.5.26): judder, which fits 90 Hz looking worse.
- The display's mount from the factory calibration is used on the Aura only; a 1S gets 0, as here.
- Never sent there either: the display profile set (10079) "made the Aura reboot" (0.5.35).

**Head tracking: the port is behind in more than the pull.** Shipped Android behaviour this port lacks, most visible
first:

1. The gentle pull with its gates (0.5.11 to 0.5.18): 0.05 quiet, 0.005 moving, 0.3 static; gravity from short means
   with size and change gates; "quiet" on a 0.05 s mean rate. Here the app's normal mode still pulls at 1.0 at any
   speed with a 10 % gate; build 30 changed the host render test only.
2. The gyro's offset learnt while worn, yaw included (0.5.14 to 0.5.19). Here: none, so yaw drifts by the whole
   offset until the glasses have lain still.
3. A strict "lying still" check (4 s, 1.15 deg/s peak to peak, a later mean more than 0.11 deg/s off refused). Here
   two seconds under 3 deg/s, so a slow turn can be learnt as offset.
4. A checked start, a settle at 1.0, and levelling again after a gap in the stream (0.5.13, 1.6.33). Needed with a
   gentle pull; ANDROID-SYNC.md's "not needed" for 1.6.33 stops being true then.
5. A recentre that levels roll and pitch (0.5.15).
6. The gyro's temperature table (1.6.84) and the factory matrix on by default (0.5.65).
7. A "lay them flat and still" hint when no offset is known (1.6.65), tremor prediction (0.5.20), a level calibration.

Also found in this port: the gentle pull judges "quiet" on one sample (Android found that flickers, 0.5.18); a pair
lying upside down at the start may be taken for an Aura; the view recentres itself when the offset is first measured
in the first 5 s; normal mode draws a 1S at the One's 50 degree diagonal (44.2 wide) though its calibration says 42.2.
The magnetometer is off by default on Android too.

## What host render is

The glasses normally show the phone's picture on a virtual screen of their own and late-warp it with their own head
tracker (Follow, Anchor, Steady). In host render the app draws the whole Space itself and the glasses late-warp each
frame using head poses the phone streams to them:

- Scene mode 1 (command 10281 = 1) puts the glasses in host render; perception type 100 in their log means it held.
- Every frame carries a record in its top 2 pixel rows (the pose and field of view the frame was drawn with, and the
  GUID of the "remote" head tracker). The glasses hide those 2 rows. A frame without a record drops them back to
  scene 0 at once.
- The phone streams head poses at about 1 kHz to the glasses' remote head tracker on the 52999 link, stamped on the
  glasses' own IMU clock.
- The glasses' menu is disabled while scene mode 1 is on, and comes back when it ends.
  That is the early tests, which sent scene mode 1 (10281). "Glasses hold the Space" never sends it (the poses alone
  start host render), and there the menu works: the wearer turned Anchor off and on from it mid-run (builds 35, 36)
  and confirmed it again on 31 Dec.

Code: `Sources/PocketXRCore/HostRender.swift` (record and pose messages), `HostRenderLink.swift` (pose stream),
`HostRenderPoseTiming.swift` (build 11's timing options), `HostRenderTestPlan.swift`, `HostRenderLivePlan.swift`,
`App/Space/HostRenderTest.swift` (the one-button test), `App/Space/HostRenderEngine.swift` (what the test and the live
mode share), `App/Space/HostRenderLive.swift` ("Glasses hold the Space", build 34; the 2D version of builds 9 to 33,
`HostRenderRecord.swift`, is gone).

## What works (builds 9 and 10)

- **Set the glasses' screen size to 154" at 4 m** in their menu (size factor 1.0). At 146" (0.95) the glasses draw a
  shrunk source (`src 1840x1152` in their log); the record's dots stay visible along the top edge and the jitter
  stays. At 154" the source is full size (`src 1920x1198` in 2D, `src 3840x1078` in 3D) and both go away.
- **2D** ("Glasses hold the Space" in Settings, build 9): held 70 s, no dots, about 1 px of jitter left.
- **3D side by side** ("Host render test (3D, 60 s)" in Settings, The Space, build 10; 3 minutes since build 23): held the full 60 s twice, windows have
  depth, no dots. Glasses' status: `scene:1 percep:100`, `src 3840x1078`, `fps 59_60`, `pose_error` constant after
  the start.

## What was left: jitter that scales with head speed (solved in build 17, see above)

In both axes, proportional to how fast the head turns, none at all when turning slowly. The field of view matches
(the quad the glasses report fits the record's tangents), so it is not a size or FOV error. (The 4-6% field of view
error found later would make content swim in proportion to how far the head turns, even slowly, which is not what is
seen.)

What we found:

- **The glasses do not extrapolate our poses.** Reading the glasses' compositor (static analysis, pose path only):
  for each 32-line block it takes the pose for that block's display time and applies its orientation as it is. It
  never reads angular velocity (the word does not occur in it) and has no forward prediction for the remote tracker.
  So the phone has to predict ahead by the whole phone-to-photon delay itself.
- **We send no prediction.** Each pose carries the IMU sample's own time, and poses leave in USB bursts (about
  1200/s for a while, then 1000/s), so their age when used wobbles.
- **The delay to cover:** the glasses' own log reported about 26 ms display input latency and 12.5 ms to apply a
  frame, so the right lead is probably 25 to 40 ms.
- **The glasses have a `pose_timestamp_offset_ns` setting** (default 0). We could not find where it is applied, so
  we lead on the phone instead.
- **XREAL's SDK uses the same remote-tracker path** (read, then measured on a Mac): see "Scene mode 0" and "XREAL's
  SDK compared with Pocket XR" below.

## Build 11: the pose timing test (not yet run)

Build 11 (commit e55e0e4) adds live controls to the host render test. They only affect the test's own pose stream;
"Glasses hold the Space" always sends the baseline, and every start of the stream begins from a fresh state.

Where: Settings, The Space, under "Host render test (3D, 3 min)" (60 s before build 23), in "Pose timing (host render test only, live)".
Each change is logged and takes effect at once while the test runs. The values are kept between runs until the app
is closed, then go back to the defaults.

| Control | Choices | What it does |
|---|---|---|
| Pose lead | 0 to 40 ms, 5 ms steps | Turns each pose forward by the head's turn rate to its sample time plus the lead, and stamps it with that later time. **The one that should matter.** |
| Angular velocity | off; field 7 or 6, head or world frame | Fills a DevicePose field with the turn rate. The compositor ignores it, so expect nothing; left in for completeness. |
| Gyro bias in field 9 | on/off | Same: expected to make no difference. |
| Pose sending | Bursts (as they come) / Steady 1 kHz | Steady re-sends the newest sample, turned forward to the send time, every 1 ms instead of relaying USB bursts. |

Defaults (lead 0, velocity off, bias off, bursts) are what earlier builds sent.

### How to run it

1. Glasses at 154" in their menu. Connect, open the app, start "Host render test (3D, 3 min)". The test stops itself
   after 3 minutes (60 s before build 23); run it again as often as needed (the controls keep their values while the app stays open).
2. Turn your head left and right at a steady, fairly quick speed, watching the edges of a window's text.
3. **Lead first:** step it up from 0 in 5 ms steps, a few seconds each, and note where the jitter is smallest. Then
   step past it: too much lead makes the windows run ahead of the head (the opposite error).
4. At the best lead, switch Pose sending to Steady 1 kHz and compare.
5. Optional: the angular velocity and bias options, to confirm they do nothing.
6. Send the probe report (it carries the log).

### What the log shows

Every 10 s while the test runs:

`host render test: 30 s: 10220 poses sent (1000/s); sample age at send median 1.2 ms, 99th 4.0 ms; longest gap 9.0 ms; most in 100 ms 140; lead 25 ms, velocity off, bias off, bursts`

(numbers illustrative). Sample age is how old the newest real sensor sample is when a pose leaves; longest gap and
most-in-100-ms show the burstiness. The glasses' own status lines (`scene:`, `percep:`, `src`, `fps`, `pose_error`)
still appear every ~17 s.

### Reading the result

- Jitter shrinks as the lead rises and is smallest somewhere in 25 to 40 ms: missing prediction confirmed. Next step:
  bake that lead (and Steady sending, if it helped) into "Glasses hold the Space" and the 3D path, then consider
  predicting with angular acceleration too.
- Still smallest at 0: the delay is not what we think. Check the sample ages and the glasses' `pose_error`.
- Better but fast flicks still soft: expected; the phone's guess can't foresee a change of turn rate. That is where
  scene mode 0 comes in.

## Scene mode 0: investigated, not a way forward

We hoped XREAL's SDK used a better path: the glasses keeping their own tracker and correcting each app frame from
the pose it was drawn with to their own freshest pose at scanout. Reading the glasses' compositor and the SDK (pose
path only), that path does not exist:

- **Scene 0 is the glasses' own virtual screen** (the SDK calls it "space screen"): the incoming picture shown flat
  and moved by the glasses' own tracker. The compositor does not read the per-frame record at all in scene 0.
- **Scene 1 is the only mode that warps from a per-frame pose**, and the compositor enters it by itself whenever a
  frame carries a valid record. On doing so it sets perception type 100, the remote tracker fed only by the phone's
  poses. So the warp is always from the frame's pose to the latest pose the phone sent, never to the glasses' own
  tracker.
- **A frame whose record fails to decode drops the glasses to scene 0** (and possibly back to their normal mode).
- **The SDK's "scene mode 0" call is only a reset** at session start (read). It never sends scene mode 1; the
  records do that. On the Mac it sent no scene-mode command at all (measured). The SDK does what we do: draws from a pose predicted 75 ms ahead (One-series glasses) and lets the glasses
  warp against poses streamed from the phone, with head tracking done on the phone. No stream of the glasses' own
  tracker pose to the phone was found.

So with this firmware **the phone's prediction is the only lever** for fast-motion error: the poses streamed to the
remote tracker must be predicted to the moment each block is displayed. Build 11 tests exactly that.

### The SDK's other record format (optional, no latency gain)

The SDK carries the frame metadata differently, still in scene 1 against the remote tracker. It only shrinks what is
drawn in the picture:

- **Simple record in the frame:** magic 0x7B630EBB (LE), body length (u32 BE), 0xB8D47410 (LE), then a protobuf
  with field 3 = frame number and field 4 = a timestamp. Same 9-pixels-per-byte encoding as our full record, drawn
  once at the top left of the left eye.
- **FrameMetaInfo, sent separately:** render message 102 (same family as 205, the glasses mode message; the outer
  envelope is inferred, not seen). Fields: 3 frame number, 4 warp mode, 5 and 6 pose GUID high and low, 7 buffer mode
  (1 = side by side), 8 pose time, 10 data device time (the glasses warn if it is over 24 ms old on arrival), 11 the
  per-eye entries (same layout as our full record's), and 9, 12, 13 unknown.
- It must arrive **before** its frame: the glasses look it up by frame number and reject the frame (dropping to scene
  0) if it is missing, or if the buffer mode and number of per-eye entries do not match.

Not worth switching: no latency benefit, and a new way to fail (late metadata means flicker between modes). Our
full in-picture record has none of these problems.

The Mac recordings (below) confirmed the envelope: frame info is render message 102 inside device message 11000,
category 32, one per frame. Measured: field 8 = pose time (glasses' clock now + 75.5 ms); field 9 = the same time on
the host's clock; field 10 and field 12 = the newest sensor time (glasses' now); field 13 still unidentified; field 11
= two eye entries, each with the eye's render pose, its field of view as tangents, and two small constant messages.

Whether the glasses' menu works with the simple record is unknown; probably not, since the menu follows the scene
mode, not the record type.

### If prediction is not enough

- Predict with angular acceleration as well as rate (catches the start and end of a turn better).
- Keep the pose stream steady and its stamps exact, so the pose used for each block has a predictable age.
- The glasses' `pose_timestamp_offset_ns` setting (default 0) shifts their time reference; we found no command for it.

## Watching XREAL's own SDK on a Mac (done twice)

To learn how XREAL's SDK predicts, record what an SDK app sends the glasses and decode it. On a Mac the SDK talks to
the glasses exactly as we do: its desktop session connects to 169.254.2.1 port 52999, and on macOS it always draws
straight to the glasses' panels ("direct present", the host render path). One recording shows:

- whether its streamed poses are stamped ahead of the glasses' sensor clock (predicted) or not, and by how much;
- whether their orientations are turned to match those stamps;
- whether it sends steadily or in bursts;
- which pose fields it fills (angular velocity's field number, measured against the gyro);
- its frame info messages, including the fields we couldn't decode statically;
- the exact command sequence it uses to start and stop.

Use the same SDK version we read statically, 3.1.2 (a 3.1.9 preview exists; try it later if needed).

### Set up (MacBook)

1. Homebrew, then Unity Hub:

   ```bash
   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
   ```

   ```bash
   brew install --cask unity-hub
   ```

2. In Unity Hub: sign in (Unity Personal is free), then Installs, Install Editor, **Unity 6000.0 LTS**. No extra
   modules: the Mac editor builds Mac apps as it comes. Newer Unity 6 versions (6000.7) drop an API the SDK's
   experimental package still uses and offer no Built-In template, so stay on 6000.0.
   - On an Apple-silicon Mac, if opening a project sticks at "Initialize Package Manager" and Editor.log ends with
     `task not launched`, the editor's Package Manager helper is an Intel program and Rosetta is missing:
     `softwareupdate --install-rosetta --agree-to-license`, then reopen. (Unity 2022.3's helper is Intel-only.)
3. New project, template **3D (Built-In Render Pipeline)** (Universal 3D also compiles on 6000.0), any name. On
   6000.7 a URP project fails to compile (CS0115 in XREALEmbeddingRenderFeature.cs: URP 17.7 removed
   `ScriptableRenderPass.Execute`, which the file still overrides).
4. Download XREAL's two packages and keep them where they are (Unity refers to them by path):
   - https://public-resource.xreal.com/download/XREALSDK_Preview_3.1.2.20260206/20260206_185349_3.1.2_Preview/com.xreal.xr.tar.gz
   - https://public-resource.xreal.com/download/XREALSDK_Preview_3.1.2.20260206/20260206_185349_3.1.2_Preview/com.xreal.xr.experimental.tar.gz
5. If Safari saved the downloads as `.tar` (it unpacks "safe" files), recompress them: `gzip -k com.xreal.xr.tar
   com.xreal.xr.experimental.tar`. Newer Unity 6 versions refuse unsigned packages ("This package is missing a
   signature"); allow unsigned packages in the Package Manager settings, or extract each tarball's `package` folder
   into the project's `Packages/` as `com.xreal.xr` and `com.xreal.xr.experimental`.
   Then Window, Package Management, Package Manager, **+**, Install package from tarball: `com.xreal.xr.tar.gz` first,
   then `com.xreal.xr.experimental.tar.gz`.
6. **+**, Install package from git URL: `https://github.com/Cysharp/UniTask.git?path=src/UniTask/Assets/Plugins/UniTask`.
   The SDK's desktop code only compiles with UniTask installed (without it: CS0103 'XREALSessionManager' does not
   exist). On 6000.0 the Package Manager helper runs under Rosetta and its git call fails ("xcrun: unable to load
   libxcrun ... need 'x86_64'"). Then get UniTask without git: download
   https://github.com/Cysharp/UniTask/archive/refs/heads/master.zip, unzip it, and copy its
   `src/UniTask/Assets/Plugins/UniTask` folder into the project's `Packages/` as `com.cysharp.unitask` (or copy a
   `Library/PackageCache/com.cysharp.unitask@*` folder from another project).
7. In Package Manager, select XREAL XR Plugin Experimental, the **Samples** tab, **Standalone**, Import. Open the
   scene `Assets/Samples/.../Standalone/HelloMR/HelloMR.unity`.
8. Edit, Project Settings, XR Plug-in Management, the desktop (monitor icon) tab: tick **XREAL** and **untick
   Initialize XR on Startup** (on the desktop the SDK starts XR itself when you press Enter XR Experience, after it
   has connected; started at launch, the plugin crashes in `FunctionLoader::GetWrapper<NRHMDWrapper>`). Accept the
   fixes Project Validation offers. Also Player, Other Settings, **Active Input Handling: Both**: the sample's UI
   uses the old input module, and with the new Input System alone its buttons don't click.
9. File, Build Profiles: macOS (switch to it if it isn't active), add the open scene to the scene list, Build. This
   makes `HelloMR.app`.

### Record

1. Plug in the glasses and wait for their picture. Find their interface (the one with a 169.254.2.x address; there
   may also be a 169.254.1.x one):

   ```bash
   ifconfig | grep -B6 "inet 169.254.2"
   ```

2. Start recording **before** opening the app (replace `en5` with the interface found):

   ```bash
   sudo tcpdump -i en5 -w ~/Desktop/xreal-sdk.pcap port 52998 or port 52999
   ```

3. Open `HelloMR.app` (allow local network access if asked). **Drag its window onto the glasses' screen**, then
   press Enter XR Experience (it switches the glasses to 3840x1080 side by side and goes full screen; on its own it
   fails to find the 1S's screen and goes full screen on the Mac).
4. With the cube in view: hold still 5 s, turn left and right slowly then quickly for 20 s, up and down for 10 s.
   Note by eye whether the cube stays solid on fast turns, compared with Pocket XR's host render test.
5. Quit the app, then stop tcpdump with Ctrl-C. Send `xreal-sdk.pcap`.

### Decode

```bash
python3 scripts/xreal-capture.py ~/Desktop/xreal-sdk.pcap --csv ~/Desktop/xreal-sdk-poses.csv
```

`scripts/xreal-capture.py` uses only Python's standard library (macOS's own Python runs it) and never talks to the
glasses. The lines that matter:

- "How far ahead the poses' timestamps run": about 0 (or a little below) against the newest sensor sample means raw
  poses like ours; a steady positive value is the SDK's prediction lead.
- "Orientation vs its stamp": 0 ms means each orientation was turned to its stamp (a real prediction); minus the lead
  means only the stamp was moved.
- "Vector fields against the gyro": a correlation near 1 marks the angular velocity field.
- "Frame info (102)": each field's values, and time-like fields measured against the glasses' clock.
- The command list: what the SDK sends to start and stop, in order.

### The recordings (2026-12-29): HelloMR on the XREAL 1S, SDK 3.1.2, Unity 6000.0

HelloMR entered XR but its window did not move to the glasses (they showed the empty desktop), so the glasses may
not have warped these frames. What the SDK sent:

- **Poses: raw, 50 Hz.** One `nr_perception_head_tracking_remote` pose every 20 ms (GUID 0x23e5/1, definition 1),
  stamped with its sensor sample's time (about 1 ms behind the newest sample) and orientation matching the stamp:
  no prediction in the stream. Fields 1, 2, 3, 5-9; field 7 is angular velocity (correlation 0.78 with the gyro,
  |v|/|gyro| 0.85), field 9 a small bias, fields 6 and 8 junk, field 3 a time on another clock (about 12.3 h from
  the glasses' clock; likely the Mac's).
- **Prediction in the frames.** Frame info (render message 102), about 117 a second, every one with GUID 9189/1
  (the pose stream's), warp mode 2, buffer mode 1: field 8 (pose time) = glasses' now + 75.5 ms (the SDK's 75 ms
  predict time); field 10 (data device time) and field 12 = glasses' now; field 9 = field 8 on the other clock.
  Each of the two eye entries holds the eye's render pose (position, rotation), its field of view as tangents
  (left, right, top, bottom: -0.4067, 0.4040, 0.2255, -0.2344, i.e. 25.9 deg tall including the 1.05 overfill), and {3: -1.4}, {3: 1}.
- **HMD info (render message 203), once:** eye poses relative to the head (x -0.032 / +0.032 m, i.e. 64 mm) and the
  unenlarged eye field of view (-0.387, 0.385, 0.215, -0.223); frame info's is exactly 1.05 times that (the
  sample's overfill factor). Render message 200 (close encrypt) once. **No 205 (LSR mode) and no 10281 (scene
  mode).**
- **Commands:** 10015 (factory calibration) and reads 10240, 10229, 10016, 10013, 10333, 10334 (display mode
  tables), 10265; then 10078 (read, 29), **10079 = 5** (set display mode; Pocket XR never sends it), 10080 (read:
  3840x1080 at 59 Hz), 10017 (read: 60, 617). Two perception handshake messages each way (definition 16, type 7).

- **Why the cube missed the glasses (Player.log):** `MoveWindowToScreen screen not found`, so the window went
  full screen on the Mac's own display. Workaround: drag HelloMR's window onto the glasses' screen before pressing
  Enter XR Experience.
- **Field of view from the glasses' calibration (Player.log):** left eye fx 2486.9, fy 2465.8, cx 963.4,
  cy 589.0 on the 1920x1200 panel (right: fy 2465.9, cy 600.4). In 3D side by side the SDK takes rows 60-1140
  (cy becomes 529.0), so the eye is atan(529/2465.8) + atan(551/2465.8) = 12.1 + 12.6 = **24.7 deg tall**,
  matching HMD info's unenlarged tangents. The full 1200 rows give 27.4 deg. Pocket XR's fixed 25.8 deg is about
  4-6% off in both modes; computing it from factory calibration (10015), as the SDK does, would fix that.

- **Second recording, window dragged onto the glasses first:** the window went full screen on the glasses but they
  showed black (cursor visible, no cube). Frame info now ran at 59.9 a second, the glasses' rate (the first run's
  117 followed the Mac's display), so the SDK was drawing every frame. Poses again raw at 50 Hz, frames again
  75.5 ms ahead; again no 205 and no 10281. The glasses were already in 3840x1080 (10078 read 5), so no 10079. The
  pose GUID changes per run (0x23e5, then 0x2432; frame info carries the same). Player.log only repeated "Custom log
  error handler: string pointer is null". Possibly SDK 3.1.2 doesn't fully support the 1S (it also failed to find
  the 1S's screen).
- **The glasses never entered 3D** after Enter XR Experience (seen on a later run), though the signal was 3840x1080.
  So they stayed in their normal mode showing the Mac's picture, which was black: the SDK's frames never reached the
  window. The compositor enters host render only from a valid record in the picture (read), and frame info over the
  network did not do it on its own (inferred from this run). In neither run did the glasses warp the SDK's frames.

**Verdict: failed test.** The glasses never entered 3D or host render, so these recordings show what SDK 3.1.2 sent
in a session that did not work on the 1S. The pose rate, the lack of prediction in the stream, and the 75 ms frame
lead may not hold for a working session. A working run would need an SDK version that supports the 1S, or other
glasses it supports.

## RealWarp (third-party Mac app, no XREAL SDK) on the 1S, 2026-12-29

A published Mac app whose users report windows with no jitter or shake. 29 s recorded mid-session on the MacBook
(so its start-up commands weren't captured; no RPC commands were sent during it). Only its traffic to our own
glasses was observed; the app itself was not examined.

- **Poses:** `nr_perception_head_tracking_remote`, definition 1, one per frame (60 Hz, gaps 15.5-17.9 ms), stamped
  with the newest sensor sample's time (lead 0 against it) and orientation matching the stamp: raw, unpredicted.
  Fields 1, 2, 3 and **7 only**. Field 3 is a second clock (the Mac's).
- **Field 7 = angular velocity in the head frame:** it equals the glasses' raw gyro as (x, -y, -z) (per-axis
  correlation 1.000, -1.000, -1.000; magnitude ratio 1.001). That is exactly Pocket XR's head-frame rate for One
  glasses (`HeadFusion` turns the gyro by (1, -1, -1)), i.e. build 11's "field 7, head frame" option (ours has the
  learnt gyro bias subtracted; the difference is tiny).
- **Frame info (102), one per frame, 60.0 a second:** frame number counting up by 1, warp mode 2, the pose stream's
  GUID, buffer mode 1 (side by side), pose time = glasses' now + 55.7 ms, data device time and field 12 = glasses'
  now, two eye entries. The same layout as the SDK's.
- **Not seen:** scene mode (10281), LSR mode (205), field 9 (bias). Whether it also draws a record in the picture
  can't be told from traffic.

What it suggests (inferred): poses at only 50-60 Hz look solid if each carries the turn rate, which means something
on the glasses carries each pose forward by it to each display block. Our reading found no use of angular velocity
in the compositor, but the remote tracker that feeds it (in pilot) wasn't read for that, and xreal-spatial-desk's
notes say the glasses carry the host's pose forward. Pocket XR sends no angular velocity, so its poses are held as
they are until the next one arrives, which would give exactly a lag proportional to head speed. Test: build 11 with
Angular velocity = field 7, head frame, and lead 0.

**Result (2026-12-29, build 11, by eye):** RealWarp looked solid on the 1S, with a little jitter on fast turns;
Pocket XR's is clearly worse. Velocity in field 7 (head frame) made **no visible difference**, so the glasses ignore
it, as the compositor reading said. Remaining differences from RealWarp: its poses come exactly one per frame, evenly
spaced, while ours arrive in USB bursts, so the newest pose's age varies from frame to frame (a varying age shows as
jitter, a constant one as smooth lag); it draws 55.7 ms ahead; it uses frame info instead of the in-picture record;
and the Mac's display timing is steadier than the iPhone's. Next: build 11's Steady 1 kHz and the lead sweep.

**Steady and lead (2026-12-29, build 11):**
- **Steady 1 kHz: no difference.** In this build the poses weren't bursty anyway (sample age at send median 0.3 ms,
  99th 0.8 ms, longest gap 2-4 ms, at most 101 in 100 ms), so timing regularity is ruled out.
- **Lead 40 ms reduced the jitter**, so the glasses do use each pose as it is: the stream's staleness is the error.
- **But any lead above 0 made the whole scene jump about 10 px now and then.** Likely cause (inferred): the lead
  turns each pose by the raw gyro of its own sample, so a noisy sample becomes a wrong pose 40 ms out (10 px is about
  0.2 deg, a 0.1 rad/s rate error over 40 ms), and the glasses show the newest pose at once. The glasses'
  `pose_error` count rose only at each test's start (3 per run at lead 0, more with a lead), never during a run, so
  it isn't the jumps.
- **How our test differs from RealWarp's frames:** the test draws one fixed straight-ahead picture (record: no turn,
  pose time 0, frame number always 1) and leaves the whole head turn to the glasses' warp. RealWarp draws every frame
  from a pose predicted 55.7 ms ahead and says so per frame (that pose, that time, a frame number counting up). That
  RealWarp needs no lead in its stream suggests the glasses use the frame's pose time or number; not confirmed.

Next (build 12): predict the lead from a smoothed rate (no jumps), and a RealWarp-style option for the test: draw
every frame from a predicted pose, with that pose, its time and a counting frame number in the record.

## XREAL's SDK compared with Pocket XR

**Caveat: from a failed session** (the glasses never entered 3D or host render), so the SDK column is what it sent
while not working, not necessarily its normal behaviour.

| | XREAL's SDK (Mac, measured) | Pocket XR host render (builds 10, 11) |
|---|---|---|
| Entering host render | No command: no scene mode, no LSR mode message (205) | Scene mode 1 (10281 = 1), then LSR mode (205) |
| Pose stream | 50 Hz, raw | About 1 kHz, raw (build 11: optional lead of 0-40 ms) |
| Pose GUID | New every run | One fixed GUID |
| Frames drawn for | Now + 75 ms | Now + 1.5 frames (about 25 ms) plus the measured delay |
| Naming each frame's pose | Frame info message (102) per frame, over the network | Record in the frame's top two pixel rows |
| Field of view | From factory calibration, enlarged 1.05 (overfill) | Fixed 25.8 deg |
| Display mode | Sets it (10079) | Never sends 10079; uses the 3D toggle (10274) |

**What decides the error on fast turns** (inferred, from the compositor reading): at each block's scanout the glasses
warp the frame from the pose it was drawn for to the newest streamed pose. So the picture is as current as that pose,
and how far ahead the frame was drawn sets only how large the warp correction is. The SDK's newest pose can be up to
20 ms older than ours (50 Hz against about 1 kHz), and neither stream is aimed at the moment of display. If that
reading holds, the SDK's method should look worse than Pocket XR's on fast turns, and the fix for both is a stream
predicted to scanout (build 11's lead).

**Why the SDK might get away with 50 Hz** (open): either the glasses fill the gaps (interpolating between poses or
using their own gyro), contrary to our reading, or XREAL accepted the lag. Test: send Pocket XR's poses at 50 Hz. Just
as smooth as 1 kHz means the glasses fill the gaps and the jitter's cause lies elsewhere; visible stepping on turns
confirms the model and the lead.

**Worth taking from the SDK regardless:** the field of view from factory calibration (10015), and drawing about 5%
beyond the visible edges so the warp doesn't pull blank borders into view.

## Rules kept

- No guessed commands: only ids seen in XREAL's own apps or SDK; `ControlWire.forbidden` (10079, 10325 to 10328)
  stays refused. One exception since build 27, at the user's ask: Frame Rate Boost's pair (10352, 10353) is known
  from reading XREAL's Android library only, not from a capture. Only the host render test sends it: the read, and
  since build 31 only an off, when a run of builds 27 to 30 left it on (asked for with Anchor off, it blacked the
  picture). Since build 29 the factory calibration's read (10015, an empty request)
  goes out to a One once the head tracking stream reports: a read both Pocket XR for Android and xreal-spatial-desk
  send.
- Firmware is read only to understand the pose path; nothing modifies or flashes the glasses.
- No XREAL code in this repository; findings are described in our own words.
