# Working in this repository

## Review every change adversarially

After writing or changing code, and before calling the work done, committing a finished change or starting a build
for testing, run an adversarial review in a separate subagent:

- Give the subagent the diff and the files it touches, not your own conclusions about them, so its read isn't anchored
  on yours.
- Ask it to try to break the change: wrong behaviour, crashes, races, edge cases, mismatches with the protocol or the
  code it was ported from, and anything that could send the glasses a command they shouldn't get.
- Check each finding yourself. Fix the real ones, say which you dismissed and why, and re-review if the fixes are
  substantial.
- Tell the user what the review found and what was changed because of it.
