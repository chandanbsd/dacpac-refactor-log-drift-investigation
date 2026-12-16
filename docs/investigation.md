# Additional checks

The [main reproduction](../README.md) is enough to see the failure. Both v2 builds use
[one project](../db/v2/StudentDb.sqlproj). Setting `SkipRefactorLog=true` omits `refactor.xml`
from the dacpac. The two `model.xml` files are identical.

## Run SqlPackage directly

To skip the container and scripts, set `$cs` to the connection string of a **new, empty
Azure SQL test database**. Run these commands from the repository root with the .NET 10 SDK.
The second publish exits 1. Run the last command even after that error and compare the two XML files.

```bash
dotnet tool restore
dotnet build db/v1/StudentDb.sqlproj -o artifacts/v1
dotnet build db/v2/StudentDb.sqlproj -o artifacts/v2
dotnet sqlpackage /Action:Publish /SourceFile:artifacts/v1/StudentDb.dacpac "/TargetConnectionString:$cs" /p:RegisterDataTierApplication=True /p:BlockWhenDriftDetected=True
dotnet sqlpackage /Action:DriftReport "/TargetConnectionString:$cs" /OutputPath:artifacts/before.xml
dotnet sqlpackage /Action:Publish /SourceFile:artifacts/v2/StudentDb.dacpac "/TargetConnectionString:$cs" /p:RegisterDataTierApplication=True /p:BlockWhenDriftDetected=True
dotnet sqlpackage /Action:DriftReport "/TargetConnectionString:$cs" /OutputPath:artifacts/after.xml
```

## What changes the result?

[`scripts/cases.sh`](../scripts/cases.sh) starts each case with a fresh database and a registered
v1. Unless shown otherwise, registration and drift blocking are both enabled. The script checks
each result and saves the reports and a Markdown table.

| Case | Change after registering v1 | DriftReport | Publish |
|---|---|---|---|
| A, B | Republish v1 or add a nullable column | Empty | Succeeds |
| C | v2 without the refactorlog, empty table | Empty | Rebuilds the table |
| D | v2 with the column rename | Empty | Blocked for drift |
| E | D with `BlockWhenDriftDetected=False` | Empty | Succeeds |
| F, G | Rename the table or move it to another schema via a refactorlog | Empty | Blocked for drift |
| H | Rename a column of a table absent from the target | Empty | Succeeds |
| J | D with `RegisterDataTierApplication=False` | Empty | Succeeds |
| T1 | Add `Student.Notes` outside DacFx, then republish v1 | Lists `Notes` | Blocked for drift |
| T2 | T1 with `RegisterDataTierApplication=False` | Lists `Notes` | Succeeds |

`scripts/repro.sh workaround` checks that the drift report is empty, publishes v2 once with
blocking disabled, verifies the key in `dbo.__RefactorLog`, then republishes with blocking
enabled. Both publishes succeed. This is a diagnostic control. The separate report cannot
protect against a schema change between the check and the publish.

## Other targets and versions

Run `SQL_SERVICE=sqlserver2022 scripts/repro.sh` or `SQL_SERVICE=sqlserver2025 scripts/repro.sh`
on Linux x64. To use an installed SqlPackage version, set `SQLPACKAGE` to its executable path.
The [workflow](../.github/workflows/repro.yml) runs the rename and no-refactorlog control on
Azure SQL by default. Manual runs can select another engine and include the extra cases.

[Run 49682499830](https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation/actions/runs/49682499830)
used the [earlier scripts](https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation/tree/06b66587ecdd23160a48287f5f7c3f73b6aaae32).
Those jobs propagated SqlPackage's exit 1 when the bug reproduced. That example inserted a
row and used data-loss overrides in the no-refactorlog control. The current example leaves
the table empty so both variants can use identical publish options.

- SqlPackage 170.6.60 reproduced the error on [Azure SQL 12.0.2000.8](https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation/actions/runs/49682499830/job/153035238470#step:7:1),
  [SQL Server 2022 16.0.4335.5](https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation/actions/runs/49682499830/job/153035237983#step:7:1)
  and [SQL Server 2025 17.0.5075.4](https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation/actions/runs/49682499830/job/153035238688#step:7:1).
- On Azure SQL the same error also occurred with 162.1.167, 162.2.111, 162.3.566,
  162.4.92, 162.5.57, 170.0.94, 170.3.93 and 170.5.96.
