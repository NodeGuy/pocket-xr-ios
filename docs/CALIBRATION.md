# The accelerometer check (build 43)

The glasses' factory calibration carries an offset for their accelerometer (`accel_bias`; on the 1S tried here 0.0067,
0.0120, 0.0201 m/s2, 0.14 degrees of tilt at most). An offset left in the readings tilts gravity, and every window with
it. The app reads the calibration but does not apply this. The idea of applying it came from
[GlassDesk](https://github.com/trinly01/GlassDesk) (MIT), which does so on an Air 2 Pro (docs/REFERENCES.md). First two
things have to be known, or applying it could double the error or put one in:

- whether the glasses take it out of the stream they send themselves;
- if not, in which sign and on which axes it is written.

## Method

At rest the accelerometer reads gravity plus its own offset. With the glasses still in several different positions, each
one's mean reading a satisfies |a - c| = g for one offset c and the local gravity g. Each axis may also have a scale of
its own: 0.1 % is 0.01 m/s2, as much as the offset looked for, and the factory's `scale_accel` of 1, 1, 1 may only mean it
wasn't measured. So the fit is

|a|^2 = 2 a . c' + k - e_y a_y^2 - e_z a_z^2

linear in its six unknowns: c' (the offset, times 1 + e on y and z), k (gravity) and e_y, e_z (the scales of y and z
against x, whose own goes into the gravity). Which way each position points doesn't matter, and gravity is solved for.
Axes out of square with each other are not modelled: they show in the residual and widen the error given, so the answer is
then "too uncertain" rather than wrong. The log has every position's mean, so a fuller fit can be made from a report.

The sums are in `Sources/PocketXRCore/AccelCheck.swift`, the run in `App/Space/AccelCheckRun.swift`. **Nothing is sent to
the glasses**: it listens to the sensor stream the head tracking already has, and the tracking carries on unchanged. Taps
on the glasses are ignored while it runs.

## Running it

1. Take the glasses off and leave them plugged in for ten minutes: off the face they cool, and the offset moves with the
   temperature. This also gives the factory calibration time to be read.
2. Settings, under the Eye video probe: "Accelerometer check".
3. Rest them still on something firm, 3 seconds each, in **12 positions**: upright as worn, upside down, lenses up, lenses
   down on a soft cloth, right end up, left end up, then six leaning in between, each a different way. Let go of them. The
   phone taps as each is taken and says which sides are still missing.
4. If it says a position fits worst, rest the glasses that way again: within 25 degrees of one already taken, a new one
   takes its place.
5. Press "Finish the accelerometer check" (it ends by itself at 18 positions or 5 minutes), then send the report.

**No verdict is given on fewer than 10 positions or with one of the six sides missing.** Six positions fit any six
unknowns exactly, so only the ones beyond them check anything. In simulation (20,000 runs a case, scales up to 0.5 % out,
positions 10 to 20 degrees off, with and without 0.01 m/s2 of drift) 12 gave the right answer on y and z in over 99.9 % of
runs; 10 with that drift left four in ten too uncertain; wrong answers were 0.03 % at most in any case, one bad position
included.

It also ends when the sensor stream stops; whether the glasses stop it when they are taken off and their screen goes dark
is not known.

## Reading the verdict

The log's lines start "accel check:". The verdict gives the measured offset with its standard error, the fitted gravity
(9.76 to 9.83 on the ground, give or take the x axis's scale), the scales of y and z against x, how far the positions are
off the fit, the change of temperature between them (3 degrees or more is warned of), and one of:

| Verdict | Meaning |
|---|---|
| Not enough | Too few positions, or a side missing. No answer. |
| Already corrected | No offset on the axes named. The factory's must not be applied. |
| The factory's offset is in it, signs + + + | Not corrected. Subtract it from the raw readings. |
| ... signs - - - | Not corrected, written the other way: add it. |
| ... mixed signs | The factory's axes are not the stream's. A run in different positions should agree before it is used. |
| ... a ? among the signs | That axis's sign isn't known. |
| Neither | An offset, but not the factory's. The factory's must not be applied. |
| Too uncertain, or can't tell | Run it again in more and different positions, on something firm. |

Each axis is judged by itself. It counts as good to Student's t for the positions to spare (99.7 %) times its standard
error, and never better than 0.004 m/s2. It can tell "nothing" from "the factory's" only when that is under half the
factory's offset there, and the sign only when it is under the whole of it. **On this 1S that leaves x (0.0067) out**: the
check can't say by itself whether x is corrected, only give its sign once y and z are found uncorrected, and the text says
so. The signs are on the sensor's raw axes, before `HeadFusion`'s.

A second run in the same positions is no confirmation: the same errors give the same wrong answer. Use different ones.

The factory offset will be applied only once this check shows the stream is uncorrected, and then in the sign it shows.
