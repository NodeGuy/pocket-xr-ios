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
then "too uncertain" rather than wrong. With 12 positions or more the log also has a fuller fit with nine unknowns, scales
and angles both ("a fuller model for comparison only"): its offset, scales, three cross terms, residual and conditioning.
No verdict comes from it. The log has every position's mean too, so any other fit can be made from a report.

The sums are in `Sources/PocketXRCore/AccelCheck.swift`, the run in `App/Space/AccelCheckRun.swift`. **Nothing is sent to
the glasses**: it listens to the sensor stream the head tracking already has, and the tracking carries on unchanged. Taps
on the glasses are ignored while it runs.

## Running it

1. Take the glasses off and leave them plugged in for ten minutes: off the face they cool, and the offset moves with the
   temperature. This also gives the factory calibration time to be read.
2. Settings, under the Eye video probe: "Accelerometer check".
3. Rest them still on something firm, 3 seconds each, in **14 positions**: upright as worn, upside down, lenses up, lenses
   down on a soft cloth, right end up, left end up, then eight leaning in between, each a different way. Let go of them. The
   phone taps as each is taken and says which sides are still missing.
4. If it says a position fits worst, rest the glasses that way again: within 25 degrees of one already taken, a new one
   takes its place. The same if it says the answer hangs on a position. It asks once for each and three times in all, and
   only from 12 positions on: past that it is not single positions that are at fault.
5. Press "Finish the accelerometer check" (it ends by itself at 18 positions or 8 minutes), then send the report.

**No verdict is given on fewer than 12 positions or with one of the six sides missing.** Six positions fit any six
unknowns exactly, so only the ones beyond them check anything, and with few of those one bad position bends the fit to
itself and hardly shows. So the fit is also made again without each position in turn: if y or z then moves by more than
half of the factory's offset, or the rest are too alike to fit, the answer hangs on that one position and is "too
uncertain". "Not corrected" also needs two axes to read as the factory's, as one alone can by chance.

In simulation (20,000 runs a case, for a stream with the factory's offset in it / a corrected one; the rest is "too
uncertain" or "doesn't match"):

| Case | Right with 12 | Right with 14 | Wrong at most |
|---|---|---|---|
| Clean, scales up to 0.5 % out | 98 / 98 % | 99.9 / 99.9 % | 0 |
| The offset drifts by 0.01 m/s2 over the run | 43 / 80 % | 66 / 61 % | 0 |
| It steps by 0.01 | 16 / 61 % | 30 / 75 % | 0 |
| One position 0.03 to 0.05 off | 21 / 35 % | 28 / 47 % | 0 |
| The same, retaken when asked | 84 / 88 % | 97 / 98 % | 0 |
| Axes up to 0.1 % out of square | 23 / 60 % | 33 / 78 % | 0 |
| Up to 0.3 % | 1 / 6 % | 2 / 9 % | 0 |
| Up to 0.1 % out of square, drift and a slight bend in the readings together | 1 / 22 % | 3 / 38 % | 0.005 % |
| It steps by 0.02 | 4 / 9 % | 6 / 15 % | **0.2 %**, 0.3 % in the review's |
| Readings bent by 0.15 to 0.2 % at 1 g | 0 / 0 % at 0.2 | 0 / 0 % at 0.2 | **0.1 to 0.7 %** |
| The offset aged by 0.01 an axis since the factory (the review's) | | | **2 %** |

So "too uncertain" is a likely answer, not a fault of the wearer's, when the sensor's axes are out of square: the readings
then don't lie on the shape fitted, every position is off it by up to 0.01 m/s2 or more, and more positions help little.
The fuller fit in the log shows it. A drift or a step comes from the glasses cooling, hence the ten minutes.

The last three cases still give wrong answers:

- **The offset really has moved since the factory**, by a jump in the run or by age. The check measures what is there, and
  what is there can look like the factory's offset, or like none. Nothing inside one run can catch that.
- **The readings are bent** (nonlinear). That moves the fitted offset by itself, almost always to "already corrected", and
  more positions make it worse: they narrow the error given, not the error made.

**So nothing is applied from one run.** It takes two runs, on different days and in different positions, that agree. An
"already corrected" whose positions are more than 0.003 m/s2 RMS off the fit is doubtful.

**What to expect on real glasses:** with axes 0.1 % out of square, a stream with the factory's offset in
it gets a clear answer in only a quarter to a third of runs with 12 to 14 positions. The lines for each position and the
fuller fit in the log may then be the useful output, more than the verdict.

It also ends when the sensor stream stops; whether the glasses stop it when they are taken off and their screen goes dark
is not known.

## Reading the verdict

The log's lines start "accel check:". The verdict gives the measured offset with its standard error, the fitted gravity
(9.76 to 9.83 on the ground, give or take the x axis's scale), the scales of y and z against x, how far the positions are
off the fit, the change of temperature between them (3 degrees or more is warned of), and one of:

| Verdict | Meaning |
|---|---|
| Not enough | Too few positions, or a side missing. No answer. |
| Already corrected on ..., none seen, good to ... | No offset beyond that on the axes named, and none seen on the others. The factory's must not be applied. |
| The factory's offset is in it, signs ? + + | Not corrected. Subtract it from the raw readings on the axes with a sign. |
| ... signs ? - - | Not corrected, written the other way: add it. |
| ... mixed signs | The factory's axes are not the stream's. A run in different positions should agree before it is used. |
| ... a ? among the signs | That axis's sign isn't known, and nothing is said about applying it there. |
| Doesn't match the factory's | An offset that isn't the factory's, or the factory's on one axis and none on another; the text goes axis by axis. The factory's must not be applied. |
| Too uncertain, or can't tell | The text says why: it hangs on one position (take that one again), only one axis agrees, or the error is too large; and whether more positions can help. Run it again in different positions, on something firm; if the fuller fit shows axes out of square, that won't help. |

Each axis is judged by itself. It counts as good to Student's t for the positions to spare (99.7 %) times its standard
error, and never better than 0.004 m/s2. It can tell "nothing" from "the factory's" only when that is under half the
factory's offset there, and gives a sign only then. **On this 1S that leaves x (0.0067) out**: the check can't say whether
x is corrected or in which sign, so x is normally "?", and the text says so. The signs are on the sensor's raw axes,
before `HeadFusion`'s.

A second run in the same positions is no confirmation: the same errors give the same wrong answer. Use different ones.

The factory offset will be applied only once two such runs show the stream is uncorrected, and then in the sign both show.

After a check, until the app is started again, gravity no longer changes which kind of glasses the app takes them for if
that was confirmed before it (picked by hand, or read from gravity as the sensor stream opened): lying upside down, a One
reads like an Aura. Other glasses plugged in after a check have to be picked in the setup check.
