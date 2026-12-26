# PatchFireDrill

**Measures how long a fix takes to become active on a Windows PC, not just installed.**

Patch tools often report a fix as done once it is installed. A program that was already open can keep running the old version until it restarts. PatchFireDrill runs a safe practice exercise that measures that gap and shows which step took the most time.

> [!NOTE]
> **This is a personal project, not a production-ready product.** It has been tested on single Windows PCs with a practice app, but never in a real workplace. Try it on your own PC or in a lab first. [Using it in production](docs/production.md) lists what is still missing.

![Sample report with made-up PCs](docs/sample-report.png)

*Sample data. These PCs are made up.*

## Download

Get the latest zip and `SHA256SUMS.txt` from the [Releases page](https://github.com/Crying1441/PatchFireDrill/releases), then check the zip before you open it:

```powershell
# Use the name of the zip you downloaded
$zip = '.\PatchFireDrill-0.2.0.zip'

# This should match the value in SHA256SUMS.txt (capital letters don't matter)
(Get-FileHash $zip -Algorithm SHA256).Hash

# Stronger check: proves this repository built the file. Needs the GitHub CLI, signed in.
gh attestation verify $zip --repo Crying1441/PatchFireDrill
```

If either check fails, don't use the file. If they pass, extract the zip.

## Try it

You need Windows PowerShell 5.1, which is included with Windows 10 and 11. You don't need admin rights or an internet connection.

```powershell
.\examples\Invoke-Demo.ps1
```

Run this in the extracted folder that holds `README.md`. If you used **Code > Download ZIP** instead of a release, that may be a folder inside another folder with the same name.

The demo opens a small, clearly labeled window, runs a full drill, saves a report in your temp folder and cleans up everything else.

### If scripts are blocked

Read the scripts first. Then allow them for this window only:

```powershell
Set-ExecutionPolicy -Scope Process RemoteSigned
```

If you downloaded a zip, also run `Get-ChildItem -Recurse | Unblock-File` in this folder.

## Run a drill yourself

```powershell
Import-Module .\src\PatchFireDrill.psd1

Install-PatchFireDrillApp -Version 1.0.0     # the "vulnerable" version
Start-PatchFireDrillApp
Start-PatchFireDrill                         # writes the advisory and starts the clock

Add-PatchFireDrillEvent -Name Noticed        # someone saw the advisory
Add-PatchFireDrillEvent -Name Approved       # the fix was approved
Install-PatchFireDrillApp -Version 1.0.1     # the fix is installed, but not active
Restart-PatchFireDrillApp                    # now it is active

Export-PatchFireDrillResult -Path .\results
New-PatchFireDrillReport -ResultsPath .\results -OutputPath .\report.html
Remove-PatchFireDrill
```

To time several PCs from the same moment, pick a start time and use it on each one. The `Z` means UTC, so it works across time zones:

```powershell
Start-PatchFireDrill -At 2026-01-05T14:00:00Z
```

The start time can't be in the future. The report warns you if the PCs started at different times.

### Collect results from several PCs

*New in 0.2.0.* Run this on each PC after its drill starts, with a folder they can all write to:

```powershell
Watch-PatchFireDrill -Path \\server\share\drill-results
```

It saves that PC's result every minute and stops once the fix is active, or after a day. If the folder can't be reached, it keeps trying. Keep the PowerShell window open while it runs.

Then build one report from that folder, at any time:

```powershell
New-PatchFireDrillReport -ResultsPath \\server\share\drill-results -OutputPath .\report.html -CsvPath .\report.csv -ExpectedComputer PC-01, PC-02
```

- `-ExpectedComputer` lists PCs that should have reported. Any that didn't are shown as Unknown.
- `-CsvPath` also saves a spreadsheet, with one row for each PC.
- Results more than 24 hours old count as Unknown. For a longer drill, raise the limit, such as `-MaxAgeHours 72`.

Without a shared folder, run `Export-PatchFireDrillResult` on each PC and copy the files into one folder yourself.

## What each status means

| Status | Meaning | Counts as fixed? |
| --- | --- | --- |
| Vulnerable | The old version is installed | No |
| Installed, not active | The fix is installed, but the old version is still running | No |
| Active | The fix is installed and running | Yes |
| Not running | The fix is installed, but the app is closed | No |
| Unknown | The result is missing, old or damaged | No |

## Safety

- The test app is harmless, and every window, advisory and report says it is a drill.
- It makes no network connections of its own and has no [dependencies](DEPENDENCIES.md). If you choose a network folder for results, Windows saves the files there.
- It writes only to its own folder and the output paths you choose. It refuses folders it did not create.
- Get approval before running it at work. Never run it on medical devices or patient care systems.

## Limits

- It measures a practice app, not real Windows updates.
- It does not find vulnerabilities, deploy patches or stop attacks.
- Results are not signed, so anyone who can edit a result file can change it.
- Each PC saves its own result. It can't reach into other PCs to start a drill or fetch results. See [Using it in production](docs/production.md) for what a larger drill would need.

## Tests

```powershell
.\tests\Run-Tests.ps1
```

Every push runs the tests on Windows in PowerShell 5.1 and PowerShell 7. A change can't be merged until they pass.

## License

[MIT](LICENSE). To report a security problem, see [SECURITY.md](SECURITY.md).

Built with help from Claude, an AI assistant. Every change is tested on Windows.
