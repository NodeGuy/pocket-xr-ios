# The accelerometer check (build 43)

The glasses' factory calibration carries an offset for their accelerometer (`accel_bias`; on the 1S tried here 0.0067,
0.0120, 0.0201 m/s2, 0.14 degrees of tilt at most). An offset left in the readings tilts gravity, and every window with
it. The app reads the calibration but does not apply this. The idea of applying it came from
[GlassDesk](https://github.com/trinly01/GlassDesk) (MIT), which does so on an Air 2 Pro (docs/REFERENCES.md). First two
things have to be known, or applying it could double the error or put one in:

- whether the glasses take it out of the stream they send themselves;
- if not, in which sign and on which axes it is written.

## Method

At rest the accelerometer reads gravity plus its own offset. With the glasses still on several different sides, each
side's mean reading a satisfies |a - c| = g for one offset c and the local gravity g, which is
|a|^2 = 2 a . c + k with k = g^2 - |c|^2: linear in c and k, so four or more sides give both by least squares. Which way
each side points doesn't matter, and gravity is solved for, not assumed. The sides must not all lie in one plane (lenses
up, lenses down, upright and upside down do: it needs one on an end as well), and a set that does is refused. The sums
are in `Sources/PocketXRCore/AccelCheck.swift`, the run in `App/Space/AccelCheckRun.swift`. **Nothing is sent to the
glasses**: it listens to the sensor stream the head tracking already has, and the tracking carries on unchanged.

## Running it

1. Plug the glasses in and wait ten seconds or so, so the factory calibration has been read.
2. Settings, under the Eye video probe: "Accelerometer check". Take the glasses off, still plugged in.
3. Rest them still on something firm, 3 seconds a side: lenses up, lenses down on a soft cloth, upright, upside down, on
   the left end, on the right end, and leaning if there is more to be had. Let go of them. The phone taps as each is
   taken. A side within 25 degrees of one already taken doesn't count again.
4. Press "Finish the accelerometer check" (it ends by itself at 12 sides or 3 minutes), then send the report.

Six sides or more: with exactly four there is nothing left over to check the fit by. It also ends when the sensor stream
stops; whether the glasses stop it when they are taken off and their screen goes dark is not known.

## Reading the verdict

The log's lines start "accel check:". The verdict gives the measured offset with its standard error, the fitted gravity
(9.76 to 9.83 on the ground; anything else means a wrong scale or a pose that wasn't still), how far the poses are off the
fit, and one of:

| Verdict | Meaning |
|---|---|
| Already corrected | The stream's offset is nothing. The factory's must not be applied. |
| The factory's offset is in it, signs + + + | Not corrected. Subtract it from the raw readings. |
| ... signs - - - | Not corrected, written the other way: add it. |
| ... mixed signs | The factory's axes are not the stream's. A second run should agree before it is used. |
| Neither | An offset, but not the factory's. The factory's must not be applied. |
| Too uncertain, or can't tell | Run it again with more sides, on something firm. |

A hypothesis fits when every axis is within three standard errors, or 0.004 m/s2 if that is more. The signs are on the
sensor's raw axes, before `HeadFusion`'s.

The factory offset will be applied only once this check shows the stream is uncorrected, and then in the sign it shows.
