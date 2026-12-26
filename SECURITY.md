# Security policy

## Reporting a problem

Please report security problems privately. Open this repository's **Security** tab and choose **Report a vulnerability**. Don't post details in a public issue.

Include the version, your Windows and PowerShell versions, and the steps to reproduce it. Leave out real computer names, patient data and other private details.

This is a spare-time project, so response times vary. Only the latest version gets fixes.

## What PatchFireDrill does on a PC

- Runs as the current user. It never asks for admin rights.
- Makes no network connections of its own. If you save results to a network folder, Windows sends the files there.
- Writes to `%LOCALAPPDATA%\PatchFireDrill` and to output paths you choose. The demo uses `%LOCALAPPDATA%\PatchFireDrill-Demo` and your temp folder instead.
- Deletes only files it created, in a folder it marked.
- Ends a process only if its number, start time and program name match the test app.

## Known limits

- Result files are not signed. Anyone who can edit them can change a report, so limit who can write to a shared results folder.
- The tool trusts the PC's clock. It flags times that run backwards, but it can't detect every wrong clock.
