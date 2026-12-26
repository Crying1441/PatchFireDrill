# Changelog

## Unreleased

- Every PC in a drill can use one start time: `Start-PatchFireDrill -At 2026-01-05T14:00:00Z`.
- The report shows the shared start time, or warns that PCs started at different times.
- The tests and benchmark no longer pop up windows. `-Hidden` on the start and restart commands does this. Real drills still show the window.

## 0.1.0

First release.

- Tells the difference between a fix that is installed and one that is running.
- Times each step: noticing, approving, deploying and restarting.
- Builds a one-page HTML report from one or more PCs.
- Lists missing, old, damaged and duplicate results as Unknown, never as fixed.
- Cleans up everything it adds, except the results and reports you save.
- Tested on Windows in PowerShell 5.1 and PowerShell 7.

This version uses a practice app. It does not measure real Windows updates, and it has not been used in a production environment.
