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

## What was taken from each

- **xreal-spatial-desk**: host render's formats and order (docs/HOST-RENDER.md), the Eye's video recipe and the
  commands never to send (docs/EYE.md). Credited in the code where used.
- **pocket-xr (Android)**: the head tracking's later fixes, ported in builds 30 to 33 (docs/ANDROID-SYNC.md).
- **xreal-linux, spatiand, halone, ar_workspace_manager_for_xreal**: read for comparison. Nothing in this repo
  credits them so far.
- **GlassDesk**: read on 1 Jan 2027; notes below. Nothing ported yet.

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
