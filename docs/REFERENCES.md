# Other projects we read

Open projects for XREAL glasses that this fork has looked at, what each is, and what was taken from it. Kept so the
list isn't rebuilt from memory, and so credit goes where it is due. Read for ideas and facts only: no code is copied
from any of them, and a licence that forbids it is marked.

| Project | Glasses | Runs on | Licence | What it is |
|---|---|---|---|---|
| [pocket-xr/pocket-xr](https://github.com/pocket-xr/pocket-xr) | Aura, One family | Android | see the repo | Upstream's Android app, which this app is ported from (docs/ANDROID-SYNC.md). |
| [pablo-collantes/xreal-spatial-desk](https://github.com/pablo-collantes/xreal-spatial-desk) | One, 1S | Linux | MIT | A spatial desktop. The first host render (late warp on the glasses' X1) outside XREAL's SDK, and the Eye's video. |
| [kevindurb/xreal-linux](https://github.com/kevindurb/xreal-linux) | 1S | Linux, Steam Deck | see the repo | The 1S as a SteamVR headset, 3DoF from the glasses' sensors. The Eye is not used. |
| [peprasetya/spatiand](https://github.com/peprasetya/spatiand) | XREAL | Steam Deck, Beam Pro, Mac | MIT | A spatial desktop: windows on a sphere, with sound from where each window is. |
| [HaloneXR/halone](https://github.com/HaloneXR/halone) | Air series | Android | MIT | A 3DoF environment whose every screen is a web app. Documents the Air's HID protocol. |
| [dripster82/ar_workspace_manager_for_xreal](https://github.com/dripster82/ar_workspace_manager_for_xreal) | XREAL | macOS | PolyForm Noncommercial | Virtual displays around the wearer. **Noncommercial licence: ideas only.** |
| [trinly01/GlassDesk](https://github.com/trinly01/GlassDesk) | Air 2 Pro | Windows | MIT | Monitors as a curved wall, drawn on the PC from the raw HID sensor stream at 120 Hz. |
| [ryugou/xreal-sdk-swift](https://github.com/ryugou/xreal-sdk-swift) | 1S, Eye | iOS | MIT | A Swift library for the 1S on an iPhone: the Eye's video, head tracking, the factory calibration as each eye's view, drawing in stereo. Read at a1081a9. |

## What was taken from each

- **xreal-spatial-desk**: host render's formats and order (docs/HOST-RENDER.md), the Eye's video recipe and the
  commands never to send (docs/EYE.md). Credited in the code where used.
- **pocket-xr (Android)**: the head tracking's later fixes, ported in builds 30 to 33 (docs/ANDROID-SYNC.md).
- **xreal-linux, spatiand, halone, ar_workspace_manager_for_xreal**: read for comparison. Nothing in this repo
  credits them so far.
- **GlassDesk**: read on 31 Dec 2026; notes below. Nothing ported yet.
- **xreal-sdk-swift**: read on 31 Dec 2026; notes at the end. Nothing ported yet.

## GlassDesk: what is worth learning

It drives an Air 2 Pro over USB HID, so it has no host render, no glasses' own warp and no Eye, and it has no neck
model either. Its head tracking and its reasoning about readable text carry over.

1. **Gyro offset from the median of a one-second window** (`src/tracking/gyro_bias.h`). Vibration and tremor swing
   both ways, so they move a mean but hardly a median, while an offset shifts every sample alike. A window whose
   range is large (real motion) teaches nothing. A small residual is learnt fast, a large one slowly, so a steady
   slow turn isn't absorbed. Ours waits for strict stillness (HeadFusion.learnBias); theirs also learns while the
   head is only roughly still. A candidate if our offset is slow to settle after plugging in.
2. **Recentre keeps the glasses' own roll** (`src/tracking/view_orientation.h`). A constant sensor error (an
   accelerometer offset, or the sensor not square to the displays) is then in both the reference and every later
   pose, and cancels. Forcing the horizon level at a recentre bakes the error in. Worth checking against our
   recentre's tilt rule, as the factory calibration shows the 1S's displays turned by about 1 degree.
3. **The accelerometer's factory offset is applied**, as an uncorrected one tilts gravity and with it every panel.
   We log the factory calibration but apply none of it to the fusion. Unchecked: whether the One family's network
   stream is already corrected.
4. **Prediction**: constant rate over the measured pipeline delay, from a rate smoothed over 5 ms, with an
   acceleration term smoothed over about 30 ms. Their note: adding the scan-out time on top over-predicted and made
   text swim. Agrees with what our pose lead tests saw.
5. **A long gap between samples is integrated in 20 ms steps**, not dropped. Ours drops a step of 50 ms or more
   (HeadFusion, `stepCounts.dropped`), losing that turn. Rare on our link, as samples arrive late, not missing, but
   the count is worth a look in a log.
6. **A target for drift**: under 1 degree a minute at rest to be usable, under 0.3 to be good. A figure to hold our
   own drift tests to.
7. **Readable text is a matter of angle** (their `docs/research-decisions.md`, D14 and D15): ISO 9241-303 asks for
   characters of at least 16 arcminutes, 20 to 22 for regular work. A window drawn so one of its pixels covers one
   display pixel is the sharpest it can be; larger blurs, smaller shimmers. The same sum applies to our windows and
   explains text going soft when a window is drawn much larger than its own pixels.

## Checked against our code (31 Dec 2026)

Points 2 and 3 above, with the factory calibration this 1S reported in builds 29 to 41.

- **Recentre: ours is right for see-through glasses, and stays.** HeadFusion.applyRecentre takes the heading only
  (and the pitch when asked); level always comes from gravity, so windows sit level with the room. GlassDesk's copy
  of the roll would leave the windows as crooked as the head was at the recentre. The price is that a constant
  sensor error doesn't cancel and shows as a constant tilt.
- **On this 1S that tilt is about 0.2 to 0.3 degrees, too small to act on.** The displays' roll against the sensor
  is -0.09 and -0.19 degrees (`display.target_q_left_display`, `target_q_right_display`, about z). The
  accelerometer's factory offset is 0.007, 0.012, 0.020 (`accel_bias`), with its scale 1 and no turn against the
  gyro; read as m/s2 (its noise, `accel_std` 0.017, is only believable in that unit) it tilts gravity by 0.14
  degrees at most. Applying it would gain a tenth of a degree.
- **The mount is not applied on the One family, as on Android**, which trusts the factory's only on the Aura
  (GlassesProfile.factoryMountChecked) and otherwise uses a level calibration made by the wearer, which iOS has
  not got. With a degree or less on this 1S, nothing is lost here; a One Pro uses its model's pitch.

### Found on the way: the two displays are aimed to meet at about 4 m

The left display is turned +1.17 degrees about the vertical and the right +0.26, so they toe in by 0.91 degrees over
their 64 mm (`target_p_left_display`, `target_p_right_display`): their middles meet about 4.0 m ahead. That is the
distance of the glasses' own screen (the Flinger's `quad:...(..., -4.00)`). The Space draws 3D with no difference
between the eyes at SpaceLayout.defaultDistance, 1.4 m (SpaceView.zeroParallaxM, "the glasses' own focus", the
Android rule). If the glasses show the same pixel of both halves at 4 m, a window meant for 1.4 m is seen at about
4 m and every depth is further than meant. Unverified: what the glasses' warp does with the two halves under host
render. A test without a build: a window at the default distance, seen from 4 m and from 1.4 m off a wall; it should
look to lie on the wall at one of them.

## xreal-sdk-swift: what is worth learning

Read on 31 Dec 2026, by way of an unverified package built on it that David brought (the bundled copy differed from
a1081a9 in the two files its README names). It does not use host render; it draws side by side with its own head
tracking. Not built or run here.

1. **The Eye's video has been received on an iPhone.** Its authors say so for an iPhone 17 Pro Max on iOS 27.2.1, with
   the code from before it became a package (its StatesAndLimits). Same port (52995), same start and stop (10113,
   10114), same place for the capture time (byte 24 of the frame's header) as docs/EYE.md. Whether that time is on
   the motion sensor's clock it lists as not confirmed; our probe (build 42) logs what is needed to tell.
2. **Each eye's view from the factory calibration.** `display.k_left_display` and `k_right_display` are 3 by 3
   matrices in panel pixels (fx, 0, cx; 0, fy, cy), and `display.resolution` the panel. The picture is taken to fill
   the panel's full width and the 16:9 rows in the middle of its height: focal length fx / width and
   fy / (width x 9/16), centre cx / width and (cy - top) / (width x 9/16), top = (height - width x 9/16) / 2. For this
   fork's 1S (fx 2487 and 2482, fy 2466, cx 963 and 961, cy 589 and 600) that is 42.2 by 24.7 degrees an eye, the
   same 960 / fx our host render already uses (GlassesOptics.oneHostRenderTanX). **New to us:** the centres are not
   the panel's middle (this left eye's is 11 pixels, 0.25 degrees, above it), and each eye is turned by
   `target_q_left_display` / `target_q_right_display` about a point `target_p_...` (sensor axes: x right, y down,
   z forward; it flips y and z). We draw both eyes with one symmetric view.
3. **"The two screens are 64 mm apart, turned slightly inwards, and meet about 4 m ahead"** (its typical values:
   0.0077 rad an eye). The same 4 m as our reading of this 1S's calibration above; still to be checked by eye.
4. **The Eye's own calibration**: `RGB_camera.device_1` gives `fc`, `cc`, `kc` (OpenCV: k1, k2, p1, p2, k3) and
   `resolution`; its place on the glasses comes from `SLAM_camera.device_1`'s `imu_p_cam` and `imu_q_cam`, whose
   rotation is recorded the other way round from the displays' (it negates x, y, z). The received video is the full
   width and the middle 16:9 rows of the calibration's image. Whether the video has already had its distortion
   removed it lists as not known.
5. **It applies none of the sensor's factory calibration** (no accelerometer or gyro offset, no matrix) and has no
   neck model. Its gyro offset is learnt: 1 s windows, weighted by how still each was.
6. **Its rule on commands agrees with ours**: only requests seen to work on a 1S; an unknown one can leave the control
   link unresponsive until the cable is replugged (it cites nikryden/Screen-XREAL-1S). Besides reads it sends
   brightness (10012), dimming (10023) and the 2D/3D display mode (10274); this app takes none of those from it.
7. Messages from the glasses it reads on the control link: a button (10030), a temperature (10122, sensor number and
   degrees C), the display signal coming and going (10086).

Projects it cites that have not been read here: nikryden/Screen-XREAL-1S, Skarian/one-xr, 0xcaff/xr-tools,
SyameimaruKoa/XREAL-1S_Eye-Capture-android; and the package cites kotXio/xreal-1s-lab.
