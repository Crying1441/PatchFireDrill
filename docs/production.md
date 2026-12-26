# Using it in production

**PatchFireDrill has not been used in a production environment.** It has been tested on single PCs. This page describes how a larger drill could work and what is still missing.

## How a drill could work

This example uses Microsoft Configuration Manager (SCCM). Another deployment tool could fill the same role.

1. **Plan.** Test on a small 5-10 computer pilot group. Leave out servers and critical devices.
2. **Warn the right people.** Tell the help desk and your security monitoring provider the date, the PC names and what the test app looks like.
3. **Prepare the PCs.** Deploy version 1.0.0 in the signed-in user's context, because the app and its files belong to that user. Start the app on each PC, then pick one start time and run `Start-PatchFireDrill -At <time>Z` with that same time on every PC. The time can't be in the future, so run it once the time has passed.
4. **Send the advisory.** Put it where real advisories arrive, clearly marked as a drill.
5. **Respond as usual.** Staff notice it, approve it and deploy version 1.0.1 through the normal process. Restart the app the way your organization normally handles restarts.
6. **Collect the results.** Right after step 3, run `Watch-PatchFireDrill -Path <shared folder>` on each PC as the signed-in user. It saves that PC's result every minute until the fix is active. It stops if the user signs out or the PC restarts, so run it again after that. Users need to be able to write to the folder, which also means they could change results.
7. **Report and improve.** Build the report with `-ExpectedComputer`, and raise `-MaxAgeHours` if the drill ran longer than a day. Then pick the slowest step, change one thing and repeat the drill later.

## What is missing today

| Gap | Why it matters |
| --- | --- |
| Shared "noticed" and "approved" times | These happen once for the whole team, but must be logged on every PC |
| Clock checks between PCs | A shared start time is only as accurate as each PC's clock |
| Collection that survives a restart | The watch command ends when the user signs out or the PC restarts |
| Signed scripts and results | Many organizations require signed scripts, and unsigned results can be edited |
| Ready-made deployment packages | Each organization has to build and test its own |

## What a drill can and can't tell you

A drill shows how quickly people and processes respond. The restart step measures the practice app, so it is a stand-in for real software. Real updates can also fail for reasons a practice app never will, such as low disk space or conflicts with other programs.
