# SqlPackage blocks a refactorlog column rename despite an empty DriftReport

<!-- ⚠️⚠️ Do Not Delete This! bug_report_template ⚠️⚠️ -->

- SqlPackage version is `170.6.60.2` (dotnet tool `170.6.60`) on .NET 10.0.15.
- Local environment is macOS arm64 with Microsoft.Build.Sql 2.4.0 and the Azure SQL Database container `12.0.2000.8`.

**Steps to reproduce**

1. Create an empty database. Publish and register v1 with a single table, `dbo.Student`.
2. Change only `FirstName` to `GivenName` and record the column rename in [StudentDb.refactorlog](https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation/blob/main/db/v2/StudentDb.refactorlog).
3. Publish v2 to the same database. Both publishes use `/p:RegisterDataTierApplication=True /p:BlockWhenDriftDetected=True`. No other schema changes are made.

The [reproduction repository](https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation) includes both projects and a script that saves the publish logs and XML reports under `artifacts/`. It requires Bash, Docker or Podman, the .NET 10 SDK (runtime 10.0.15 or a later 10.0 patch), Python 3 and OpenSSL.

```bash
git clone https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation.git
cd dacpac-refactor-log-drift-investigation
bash scripts/repro.sh
```

**Expected**

The database still matches its v1 registration. Publish should rename the column, record the operation in `dbo.__RefactorLog` and update the registration.

**Actual**

`DeployReport` plans one `Rename` for `[dbo].[Student].[GivenName]`. Publish exits 1 before changing the table.

```text
Initializing deployment (Failed)
*** Could not deploy package.
Error SQL0: Database has drifted from its registered data-tier application.
```

`DriftReport` returns the same empty result before and after the failure.

```xml
<DriftReport xmlns="http://schemas.microsoft.com/sqlserver/dac/DriftReport/2012/02">
  <Additions />
  <Removals />
  <Modifications />
</DriftReport>
```

The script exits 0 when it verifies this failure. As a control, `bash scripts/repro.sh no-refactorlog` publishes the same v2 model with the same flags. It succeeds by rebuilding the empty table.

**Did this occur in prior versions?**

Yes. An [earlier CI run](https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation/actions/runs/49682499830) reproduced the error on all nine SqlPackage versions tested on Azure SQL, from 162.1.167 to 170.6.60. Version 170.6.60 also reproduced it on SQL Server 2022 and 2025.

A [comment on #18](https://github.com/microsoft/DacFx/issues/18#issuecomment-1783861345) mentions the same message when publishing an unchanged dacpac twice. In this example republishing v1 succeeds. The failure appears with the pending rename in v2.
