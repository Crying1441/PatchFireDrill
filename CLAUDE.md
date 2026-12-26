# PatchFireDrill: notes for Claude Code

PatchFireDrill measures how long a security fix takes to be **running** on Windows PCs, not just installed. It uses a harmless practice app. It is a personal open-source project and is not production ready.

## Rules that must not change

- Only the `Active` status counts as fixed. Missing, old or damaged data is `Unknown`, never fixed.
- Scripts must work in Windows PowerShell 5.1 and PowerShell 7. Keep them plain ASCII.
- The module and test app make no network calls and need no admin rights. Saving to a folder the user chose, even a network one, is fine.
- Every advisory, window and report says "DRILL".
- Never replace, edit or reuse a published version's files or tag. Any fix goes in a new version, such as 0.1.1.
- Cleanup removes only what the drill created. Never end a process the drill did not start.
- Never put the user's employer, real PC names, or real alert or patient data in code, tests, screenshots or commits.

## Downloads and dependencies

The project has no runtime dependencies. Do not install or download anything without asking the user first. If something is truly needed, give its official source, exact version, and how to check its signature or hash, then add it to `DEPENDENCIES.md`. Use only the PowerShell versions already on the PC.

## How to work

1. Start from an up-to-date `main` and make a branch.
2. For a new behavior or a bug, write a failing test first in `tests/Run-Tests.ps1`.
3. Make the smallest change that passes.
4. Run the `/check` steps in `.claude/skills/check/SKILL.md`.
5. Update `README.md`, `docs/` and `CHANGELOG.md` if behavior changed.
6. Commit with a short, plain message. Stop before pushing unless the user asked for a push.

Never delete, skip or loosen a test to get a pass. If a test looks wrong, stop and explain why. Report failures and anything you could not check. Say what you measured and what you estimated.

## Where things are

| Path | Purpose |
| --- | --- |
| `src/PatchFireDrill.psm1` | All commands |
| `src/DrillApp.ps1` | The practice app |
| `tests/Run-Tests.ps1` | Tests; exits with 1 if any fail |
| `tools/Measure-Drill.ps1` | Speed benchmark |
| `tools/Build-Release.ps1` | Builds the release zip and hash |
| `docs/production.md` | What real deployment would need |

GitHub runs the tests on every push. `main` only accepts pull requests whose `test` check passes. This applies to the owner too.

## How to release

Only when the user asks:

1. Set a new `ModuleVersion` in `src/PatchFireDrill.psd1`: 0.1.1 style for fixes, 0.2.0 style for features. Give it a `## <version>` entry in `CHANGELOG.md`, which becomes the release notes.
2. Merge that through a pull request.
3. Run the "Prepare release" workflow on `main`. It stops if the version already exists. Otherwise it tests, builds and signs the zip, then creates a draft release.
4. Check the draft: files, hash, attestation and notes. The user decides when to publish it.
5. After publishing, update the zip name in the `README.md` download steps.

## Status

- The repo is public and 0.1.0 is published. 0.2.0 adds automatic collection, a spreadsheet and safer releases. Run `gh release list` to see what is published.
- Next ideas, in order: signed scripts, collection that survives a restart, then a ConfigMgr lab demo.
- Do not start new feature work or publish a release unless the user asks.
