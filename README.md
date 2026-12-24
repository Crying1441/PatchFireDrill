# PatchDrill

Measures how long a fix takes to become **active** on a Windows PC, not just installed.

Work in progress. Try the full demo in Windows PowerShell:

```powershell
.\examples\Invoke-Demo.ps1
```

Run the tests:

```powershell
.\tests\Run-Tests.ps1
```

## If scripts are blocked

Read the scripts first. Then allow them for this window only:

```powershell
Set-ExecutionPolicy -Scope Process RemoteSigned
```

If you downloaded a zip, also run `Get-ChildItem -Recurse | Unblock-File` in this folder.
