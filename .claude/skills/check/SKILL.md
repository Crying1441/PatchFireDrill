---
name: check
description: Run every PatchFireDrill test in Windows PowerShell 5.1 and PowerShell 7, then the speed benchmark. Use before calling any change to this project finished.
---

Run these from the project folder, one at a time. The practice app runs hidden, so no windows should open. Allow up to 10 minutes for each command.

1. `powershell.exe -NoProfile -File tests/Run-Tests.ps1`
2. `pwsh.exe -NoProfile -File tests/Run-Tests.ps1`
   If `pwsh.exe` is not on this PC, do not install it. Say PowerShell 7 was not tested here and that GitHub tests it after a push.
3. `powershell.exe -NoProfile -File tools/Measure-Drill.ps1`
   Skip this step if any test failed.

If a result says `Slower`, run the benchmark once more before reporting it, because other programs can slow a run. Never run `-SaveBaseline` unless the user asks.

Finish with:

- the "passed, failed" line from each PowerShell version
- the benchmark table
- anything that failed, was skipped or looks slower
