# Dependencies

| Used for | Dependency | Source |
| --- | --- | --- |
| Running PatchFireDrill | None beyond Windows PowerShell 5.1 | Included with Windows |
| Running the tests | None | `tests/Run-Tests.ps1` is self-contained |
| Automatic tests on GitHub | No third-party actions | Uses git and PowerShell on GitHub's Windows runner |
| Signing release builds | `actions/attest-build-provenance` v4.2.2, commit `4d101475d8b20a2381f78447822ac1eab6504dd8` | GitHub's official [repository](https://github.com/actions/attest-build-provenance), checked 2026-12-24 |

Adding a dependency requires an exact version, the official source, a verified signature or hash, and a new row here.
