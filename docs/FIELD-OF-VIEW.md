# The field of view in the glasses' normal mode (build 39: a check; build 40: measured and drawn with)

The Space is drawn with a vertical field of view per eye that must match the glasses' own picture, or head-tracked
windows turn more or less than the head and slide. Up to build 39 the app used, for the XREAL One family, the One's
published 50 degree diagonal over a 16:9 picture, 25.8 degrees tall, in every mode (`GlassesChoice.fovYDeg`,
`GlassesOptics`). Host render has its own, from a 1S's factory calibration (42.2 degrees wide, 24.7 tall over 1080
rows). In the glasses' normal (monitor) mode the picture is the glasses' virtual screen, whose size the wearer sets in
their menu (in inches, for example 146" or 154") along with its distance, so one fixed number cannot be right for every
setting. Build 39's check measured it on a 1S (below), and since build 40 the app draws with what it found.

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

## The model (build 39, from the user's reverse engineering; confirmed and generalised by build 40's rule below)

`GlassesOptics.monitorQuad`, with D the distance:

- fx: the mean of the factory calibration's `k_left_display[0]` and `k_right_display[0]` (about 2484.5 on a 1S;
  `FactoryCalibration.displayFx`, else 2484.485).
- The widest picture: W0 = D 1920 / fx (one display's width at its focal length).
- The tallest: H0 = 154 x 0.0254 / sqrt(1 + (16/9)^2) x D / 4 (a 154 inch 16:9 screen's height at 4 m; 1.9177 m).
- A = one eye's picture width over its height (half the src width when side by side, width / height >= 3.2).
- H = s min(H0, W0 / A), each eye A H wide; fovY = 2 atan(H / 2D), which doesn't depend on D.

It reproduces all three lines above to 0.01 m (the unit tests in `Build39Tests`). At s = 1.00 the 3D picture is
24.5 degrees tall, at 0.95 23.3.

Build 39 left open how the menu's inches map to s, whether changing the distance keeps the angle or the physical size,
and what `fov:` is at other sizes. Build 39's check on the 1S answered all three (next section).

## What the check measured (build 39 on a 1S, fx 2484.49 from its factory calibration)

The angle is the glasses' own compositor quad's height at its distance, per eye. 10397 is the size factor (the `fov:`
factor), 10425 the menu's diagonal.

3D side by side (screen 3840x1080, each eye 16:9), distance 4 m:

| Size factor (10397) | Measured | The rule (below) |
|---|---|---|
| 0.80 | 19.7° | 19.73° |
| 0.90 | 22.1° | 22.14° |
| 0.95 | 23.3° | 23.33° |
| 1.00 | 24.5° | 24.53° |
| 1.30 | 31.5° | 31.56° |

3D side by side, size factor 1.00, the distance changed: the angle stays 24.5° from 1 to 10 m. The glasses keep 10397
and scale the screen with the distance, so 10425's inches follow it: 38 in at 1 m, 154 at 4 m, 385 at 10 m.

2D (screen 1920x1200, 16:10), distance 4 m:

| Size factor (10397) | Measured | The rule (below) |
|---|---|---|
| 0.80 | 21.7° | 21.71° |
| 0.90 | 24.4° | 24.35° |
| 0.95 | 25.6° | 25.66° |
| 1.00 | 27.0° | 26.96° |

2D, the distance changed: the glasses keep 10425's inches and change 10397 instead (3.80 at 1 m ... 0.38 at 10 m), and
the angle follows 10397.

## The rule (build 40: `GlassesOptics.monitorFovYDeg`)

    fovY = 2 atan(S T0),   T0 = min(tanW / A, Href / 8)

- S: the size factor (10397). In 3D and 2D alike it carries the angle; the distance doesn't come into it.
- tanW = 960 / fx: one eye's half width tangent (the panel is 1920 wide; fx from the factory calibration, else
  `oneHostRenderTanX`, 0.3855).
- A: one eye's picture width over its height (half the screen's width when side by side, width / height >= 3.2).
- Href = refInches x 0.0254 / sqrt(1 + (16/9)^2): the height of the reference 16:9 screen at 4 m, so Href / 8 is its
  half height tangent. refInches is the screen's diagonal at size factor 1.00 and 4 m: 154 on the 1S.
- 3D 16:9 is width limited (tanW / A = 0.2173 at fx 2484.49); 2D 16:10 height limited (Href / 8 = 0.2397 at 154 in;
  its width limit, 0.2415, is only just above). The rule reproduces every reading above within 0.1° (unit tests,
  `Build40Tests`).

refInches is read from the glasses, not assumed: refInches = inches x 4 / (S D), from 10425, 10397 and 10400
(`GlassesOptics.monitorReference`): 3D at 1 m, 38 x 4 / (1 x 1) = 152; 2D at 1 m, 146 x 4 / (3.8 x 1) = 153.7; 154
at 4 m. The menu shows whole inches (38.5 shows as 38), so a reading at a small diagonal is several inches out once
scaled. The app keeps the best on each link (`monitorReference(keeping:pending:new:)`): a new reading that agrees
with the kept value (inside its own rounding range, inches - 0.5 to inches + 1, scaled) replaces it only when from more
inches. One that disagrees replaces it only when the read before also disagreed and the two agree with each other
(the earlier value inside the later one's range); otherwise it waits. The three reads are a moment apart, so a read
caught while the wearer changed the menu mixes two settings (3 m's 115 in with 4 m's distance gives 115 in): alone it
no longer replaces a good reference, while the same reading twice is a real change. Only a read that got one of the
three answered counts (a read that got none would give the same values again and "confirm" itself). Without a believable reference (80 to 400 in) the rule answers only for a picture that is width limited
even against the 1S's 154 in (3D 16:9), and nothing for 2D 16:10.

## What build 40 draws (`SpaceFov.decide`, from `SpaceController.useGlassesFov`)

**Build 41 (the wearer's choice): 2D no longer follows the size factor.** In 2D the angle is the rule's at size factor
1.00 (27.0° on the 1S), whatever 10397 reads, so windows grow and shrink in the room with the glasses' menu size and
distance as in build 39. Following it (build 40) kept windows the same size in the room, but at 2D's 1 m (size factor
3.80, or 5.20 with the size at 1.30) the windows were drawn with a quarter of their pixels or less and the glasses blew
them up: unreadable text. 3D still follows the size factor (its distance doesn't change it; only the menu's size
does). The trade-off: in 2D at a size factor other than 1.00 the drawn angle no longer matches what the glasses show,
so Desktop mode pinned by the app's head tracking (Anchor off) moves against the room as the head turns, as in build
39. With Anchor on and "Glasses hold the Space" on, the glasses hold the picture themselves and it doesn't. Build 40's saved angle is not carried over
(`space.fovDecision.v2`). Readings begun before a screen change (or a change of the glasses' 3D reading) give no
reference, and one waiting to be confirmed is dropped then (`forgetPendingReference`): build 40 once confirmed 278.8 in
from two passes either side of a 3D to 2D switch.

On the pick the One and the 1S use ("one"), with the glasses' Ultrawide reading 0, a size factor read on this control
link and a glasses screen, the Space (and the phone's preview and Desktop mode's scale, which use the same number) is
drawn at the rule's angle for the screen as iOS has it now: 24.5° tall in 3D at size factor 1.00 instead of 25.8. The
One Pro and Pro+ (picks of their own) keep their published figure: nothing was measured on them, and their optics
differ. Otherwise (the Aura or another pick, Ultrawide on as in Steady mode, a size factor refused on the link or not
believed, 2D 16:10 with no believable reference) the published figure as before.

While something is only waiting to be read again, the last measured angle for the same pick is held instead of the
published figure, so the Space (and Desktop mode) doesn't jump to 25.8 and back:

- A change of the glasses' screen size (its mode, the scene coming, the screen picked in Settings): the app asks the
  settings thread to read the glasses' picture at its next idle turn (`readPictureSoon`), and until a reading begun
  after that has come (`State.pictureReads`, counted from the control and count noted at the change: a later control
  counts from 0) the size factor in hand may be the other mode's (79° for 2D's 3.80 on a 3D screen), so the last
  measured angle is held, or the published figure if there is none. Only for a screen of the same shape (side by side
  or not): across 3D and 2D the size factor belongs to each mode, and 2D's angle at 1 m (84.7°) held on a 3D screen
  would be far worse than the published figure, which sits between the two modes at 4 m. This comes before everything
  but Ultrawide read on, so it holds even when the change also dropped the control link and the new link hasn't read
  the size factor or Ultrawide yet (a 3D to 2D switch re-plugs the display).
- A new control link (the size factor, or Ultrawide, not read on it yet) once the last screen change has been read:
  held while the glasses' screen is the size the angle was worked out for. The size factor belongs to each mode (2D at
  1 m reads 3.80, 3D 1.00), so not across a screen change.
- While the glasses' 3D reading doesn't match the screen (side by side or not): the glasses and iOS switch a moment
  apart. The reading is `State.stereoRead`, only from an answer with result 0 and the usual shape (`State.stereo`
  reads a refusal as 0, which would look like 2D for ever on a side by side screen). Not for ever: once two readings
  have come since the last screen change and it still disagrees, the screen's shape decides (logged once a change:
  `space: field of view: the glasses still read 2D 2 readings after the screen became 3840x1080; going by the
  screen's shape`). A change of the glasses' 3D reading between 3D and 2D counts as a screen change for this (the app's
  own ask is read back before iOS changes the screen).
- No glasses screen: held (only the phone's preview draws), so the first glasses screen, at launch or after a re-plug,
  keeps the angle and Desktop mode isn't laid out again.
- Another pick, or a size factor refused on the link (nothing will read it) with a glasses screen, drops what is held.

The last measured decision (its angle, pick and screen) is kept between launches (`space.fovDecision.v1`) and the app
starts from it when the pick is the same, so the Space and Desktop mode don't open at 25.8 and move to the measured
angle at every launch: the first glasses screen of a launch is a screen change, so the kept angle is held until the
first reading, for a screen of its shape.

In Desktop mode a change of the angle alone (the size factor read from the glasses, the pick) scales the web windows
and PC screens in place by the new desktop half sizes over the old ones (yaw by the width's, pitch by the height's, width
by the smaller of the two, as the pinned desktop's width is capped at 75°; in Desktop mode the view's degrees, and the dock's room, are linear in the angle), then keeps every window
on the screen and logs `space: Desktop screen now ... the glasses' field of view changed: N windows scaled in place`.
Before, each change laid Desktop mode out again: the grid saved at the last Desktop exit was put back (throwing away
this session's moves) or the windows were tiled afresh. A new screen, the pinned toggle and entering Desktop mode lay
it out as before, as does the first angle set at launch (Desktop mode brought back at launch keeps the windows where
they were left), and nothing changes with the Space locked or outside Desktop mode.

It is set again whenever the glasses' readings, the screen mode or the pick change, and logged when it moves by 0.05°
or more: `space: field of view 24.5 deg tall: the glasses' size factor 1.00, 3D side by side 3840x1080 (fx 2484.5,
reference 154.0 in)`, or `space: field of view 25.8 deg tall, for the one (published; size factor not read yet)`. fx is
shown only when used (else `fx not used; the 1S tangent used`), and the reference as used, `not read`, or `read as N
in, outside 80 to 400 in, not used`. Host render's records (their own angle from the factory calibration) and PC VR's
projection are unchanged.

To keep it current the settings thread reads 10425, 10397, 10400, 10277 (Ultrawide) and 10273 (3D) every 3 s on a One
family link (reads only, all already read by the check), at once when the app asks after a screen change, but not
while the host render test or host render runs, not while the check runs (it reads them itself, and its readings count
as these do), and not once quitting. 10425 waits 1.5 s for an answer, as the link's first read gives it, the rest the
usual 3. A read refused (a result other than 0, or for the three floats an answer of another shape) isn't asked again
on that link. A pass stops at its first unanswered read, the rest waiting for the next pass, so one pass holds the
settings thread for one silence at most. The unanswered read is asked again 30 s later at the soonest, and every 30 s
until it answers (10397, 10277 and 10273, which carry the angle, get one retry at the next pass first, as the glasses
may be busy for a moment right after a screen change), the value read before kept meanwhile; 10425 and 10400, which only feed the reference, are given up
for the link the third time in a row they go unanswered, while 10397, 10277 and 10273, which carry the angle, never
are (the check's own reads are given up after two, as since build 39: it runs for 60 s, these for as long as the
link). A pass gives way between reads to any queued job (the wearer's 3D or 2D, Steady, host render steps). A
reference is only derived from a read that answered 10425, 10397 and 10400 all with plain numbers: a pass that answered
fewer would derive one from values an earlier pass left, and two such passes would confirm it. A pass counts in
`State.pictureReads` only when 10397 was answered (or is refused on the link, so the wait after a screen change ends),
and the state goes to the app when a value
changes and at every count (at most every 3 s). The bookkeeping (what may be asked, the backoff, the give-ups, the
passes and their count) is `PictureReadBook`, unit tested in `Build40Tests`. The check's "app draws" is now the angle
in use.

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
and why it ended. The check itself changes nothing the app draws (since build 40 the angle drawn follows the size factor
anyway in 3D, in and out of the check; since build 41 not in 2D).
