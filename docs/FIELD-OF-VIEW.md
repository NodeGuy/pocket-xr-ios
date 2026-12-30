# The field of view in the glasses' normal mode (build 39: a check, nothing changed yet)

The Space is drawn with a vertical field of view per eye that must match the glasses' own picture, or head-tracked
windows turn more or less than the head and slide. For the XREAL One family the app uses the One's published 50 degree
diagonal over a 16:9 picture, 25.8 degrees tall, in every mode (`GlassesChoice.fovYDeg`, `GlassesOptics`). Host render
has its own, from a 1S's factory calibration (42.2 degrees wide, 24.7 tall over 1080 rows). In the glasses' normal
(monitor) mode the picture is the glasses' virtual screen, whose size the wearer sets in their menu (in inches, for
example 146" or 154") along with its distance, so one fixed number cannot be right for every setting.

## What is known

The glasses' compositor writes a status line to their own log (the net log, 10280) every 1000 frames, for example:

    [Flinger] space:1 scene:0 plane:0 percep:2 dp_in:0 fps:119_120 duty:0.90 src/read_2979/2999:1840x1152 quad:2.91x1.82(-0.0027,-0.0143,-4.00) fov:(0.95,0.95,0.95)

`src` is the part of each frame read, `quad` the virtual screen in metres (width x height, then its centre; z is the
distance, negative ahead), `fov` three scale factors. Three lines from a 1S:

| Mode | src | fov | quad |
|---|---|---|---|
| 2D | 1840x1152 | 0.95 | 2.91 x 1.82 at 4 m |
| 3D side by side | 3840x1080 | 0.95 | 5.87 x 1.65 at 4 m (both eyes' width) |
| Host render | 3840x1078 | 1.00 | 3.09 x 1.74 at 4 m (one eye's width) |

The per-eye vertical angle of a quad is 2 atan(H / 2|z|): 1.65 m at 4 m is 23.3 degrees, against the 25.8 the app
draws.

## The model (from the user's reverse engineering, not confirmed)

`GlassesOptics.monitorQuad`, with D the distance:

- fx: the mean of the factory calibration's `k_left_display[0]` and `k_right_display[0]` (about 2484.5 on a 1S;
  `FactoryCalibration.displayFx`, else 2484.485).
- The widest picture: W0 = D 1920 / fx (one display's width at its focal length).
- The tallest: H0 = 154 x 0.0254 / sqrt(1 + (16/9)^2) x D / 4 (a 154 inch 16:9 screen's height at 4 m; 1.9177 m).
- A = one eye's picture width over its height (half the src width when side by side, width / height >= 3.2).
- H = s min(H0, W0 / A), each eye A H wide; fovY = 2 atan(H / 2D), which doesn't depend on D.

It reproduces all three lines above to 0.01 m (the unit tests in `Build39Tests`). At s = 1.00 the 3D picture is
24.5 degrees tall, at 0.95 23.3.

**Still open:** how the menu's size in inches maps to s (is 154" s = 1 at 4 m?), whether changing the distance keeps
the angle (the model's assumption: the picture scales with D) or the physical size, and what `fov:` is in 2D and 3D at
other menu sizes.

## The check (Settings, under the host render test: "Field of view check (60 s)")

Needs One family glasses with the control link up; not while the host render test or host render itself runs ("Glasses
hold the Space" pauses for it: "Paused for the field of view check"). Press it, then within 60 s change the picture
size and distance in the glasses' menu, in 2D and in 3D (the Space asks for 3D; Desktop mode is 2D), then send the
report. Pressing again stops it early; it also ends when the control link is lost, the app goes to the background or
the glasses' screen goes.

What it sends: reads only, of 10425 (the menu's diagonal in inches, new in build 39), 10397 (size factor), 10400
(distance), 10421 (space mode), 10277 (Ultrawide) and 10273 (3D) every 3 s, and the glasses' log on as host render turns
it on (10280 = 1) and off at the end (10280 empty). Each control link also reads 10425, 10424 (the diagonal's range,
new in build 39), 10397 and 10400 once soon after it opens (once what the new link set up has run), and logs them (`settings: the glasses' picture`).

What it logs (`fov check` lines): the readings at the start and whenever one changes; each status line whose src, quad,
fov factor, scene or tracker differs from the last, as parsed fields only (raw lines of the glasses' log are never
logged), with the angle measured from the quad, the model's at the fov factor and at 1.00, the angle the app draws, the
fx used, and the screen size, diagonal and distance; and a last line with how many status lines and changes were seen
and why it ended. Nothing the app draws changes.
