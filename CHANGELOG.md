# Changelog

## 0.1.0

First release.

- Tells the difference between a fix that is installed and one that is running.
- Times each step: noticing, approving, deploying and restarting.
- Lets every PC in a drill use one start time: `Start-PatchFireDrill -At 2026-01-05T14:00:00Z`.
- Builds a one-page HTML report from one or more PCs. It shows the shared start time, or warns that PCs started at different times.
- Lists missing, old, damaged and duplicate results as Unknown, never as fixed.
- Cleans up everything it adds, except the results and reports you save.
- Runs its tests and benchmark without opening windows. Real drills still show the app window.
- Tested on Windows in PowerShell 5.1 and PowerShell 7.

This version uses a practice app. It does not measure real Windows updates, and it has not been used in a production environment.
