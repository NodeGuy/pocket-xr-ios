# The XREAL Eye

The Eye is the camera that clips onto the One and 1S. Pocket XR doesn't need it and doesn't use it for anything the
wearer sees. Build 42 has a developer probe that reads its colour video for 10 s and logs what arrives.

**The plan it serves:** the camera as ground truth for the head tracking's calibration. A target on the wall, seen by the
camera, says how far the head really turned and moved; set beside what the head tracking says, that gives the gyro's
scale and the neck pivot. The Eye is for calibrating only: Pocket XR has to work as well without it.

## What is known, and from where

All of it is from [xreal-spatial-desk](https://github.com/pablo-collantes/xreal-spatial-desk) (MIT; see
licenses/xreal-spatial-desk-MIT.txt): `tools/linux/eye_rgb.py`, `docs/research/SUMMARY.md` and
`docs/research/notes-eye-camera-and-pose.md`, measured there on a 1S on firmware 2.1.0. No code was copied. Nothing here
has been seen by Pocket XR yet.

- The colour video comes over the glasses' USB network. The host connects to **TCP 52995** first, then sends 10113 on
  the control connection (52999). The stream belongs to that control connection, so it stays open; when it closes, the
  video ends.
- 1280x720, about 59 frames a second, the first about 0.6 s after Start, about 38 ms from capture to the PC.
- A 10113 sent right after 6DoF was turned off was answered -3 there.
- With the Eye on, the factory calibration (10015, read on each run already) gains `RGB_camera` (2016x1512) and
  `SLAM_camera` (the same sensor at 504x378, with its pose in the IMU's frame). Since build 42 their `device_1` values
  are logged as the IMU's are, serials left out. It is read once a run, so the Eye has to be on before the app connects.

## Commands

| Command | | |
|---|---|---|
| 10113 (0x2781) | RgbCameraStart | an empty request |
| 10114 (0x2782) | RgbCameraStop | an empty request |

Approved by the user on 31 Dec 2026, as empty requests only (`ControlWire.emptyOnly`: `rpc` refuses them with a value).
An empty request is `1A 00` after the request's id, the same bytes as xreal-spatial-desk's.

10114 is sent at every end of the probe once 10113 may have reached the glasses, answered or not, while the control link
is open. The probe never runs beside the host render test, "Glasses hold the Space" or the field of view check; when one
of them starts, 10114 goes out before its own commands (`SettingsControl.endEyeProbeLocked`).

**Never sent:**

- **10110 (0x277E, RgbCameraCreate) and 10112 (0x2780, InitSetImageResolution): the one after the other restarted the
  glasses** in xreal-spatial-desk. Both are in `ControlWire.forbidden`.
- The grey camera's 10047 (0x273F), 10053 (0x2745) and 10054 (0x2746): not on the allow list. The grey video never came there.
- 10405 (0x28A5, the glasses' 6DoF) for the Eye. It is Spatial Anchor's set, which Steady mode uses; the probe doesn't.

## The frames on 52995

`27 85 | length, u32 big endian | body`. In the body, little endian:

| At | |
|---|---|
| 12 | width, u32 |
| 16 | height, u32 |
| 24 | capture time, u64, ns on the glasses' IMU clock |
| 44 | frame counter (read as u32) |
| 97 | one HEVC access unit, Annex B; VPS, SPS and PPS before each key frame |

The rest of the first 97 bytes isn't known; the probe logs them for the first frame. A length over 4 MiB is taken as the
stream having lost its place, and ends the probe.

## The probe

Settings, under the field of view check: "Eye video probe (10 s)" (`App/Space/EyeProbe.swift`, `EyeVideo.swift` in the
core). Its lines start with `eye probe:`:

- what will be sent, the connection to 52995, the answers to 10113 and 10114 (and `Eye video start (empty) (10113) ->
  result N`, from the control link);
- the first frame: how long after Start, its size, HEVC bytes, NAL unit types, and its header as 12 words of 64 bits;
- every 2 s and at the end: frames, sizes, frames a second by the capture times, KB a second, key frames, gaps in the
  counter, and the time from capture to the phone (least, median, most). That last maps the capture time to the phone's
  clock as the head samples are mapped (`HeadSample.hostTime` and `deviceNs`), and says whether it is believable (0 to
  500 ms), which shows whether the capture times really are on the IMU's clock;
- messages that aren't frames (5 at most), and why it ended.

No video is decoded, shown, saved or logged.
