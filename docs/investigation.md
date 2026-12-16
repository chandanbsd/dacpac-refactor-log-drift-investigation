# Investigation notes

These notes record what was checked, how, and what is still unknown. Every result here
was observed by running the commands in this repository. Nothing is inferred from memory
of how DacFx behaves.

## 1. The symptom

With a database registered as a data-tier application (`RegisterDataTierApplication=True`),
publishing a dacpac whose refactorlog contains an operation that has not been applied yet
fails during *Initializing deployment*:

```
Publishing to database 'StudentDb' on server '127.0.0.1,14333'.
Initializing deployment (Start)
Initializing deployment (Failed)
*** Could not deploy package.
Error SQL0: Database has drifted from its registered data-tier application.
```

On the same database, before and after the failed publish:

```xml
<DriftReport xmlns="http://schemas.microsoft.com/sqlserver/dac/DriftReport/2012/02">
  <Additions />
  <Removals />
  <Modifications />
</DriftReport>
```

The failed publish changes nothing: the column keeps its old name, the row is intact, and
`dbo.__RefactorLog` is not created.

## 2. What was ruled out

| Question | How it was checked | Result |
|---|---|---|
| Is the database registered? | `SELECT * FROM master.dbo.sysdac_instances` after publishing v1 (Azure SQL Database container) | Yes: `StudentDb`, version `1.0.0.0` |
| Does the build package the refactorlog correctly? | `unzip -p StudentDb.dacpac refactor.xml` | Yes: one `Rename Refactor` operation, as written in `StudentDb.refactorlog` |
| Does DacFx understand the refactorlog? | `/Action:DeployReport` | Yes: a single `Rename` of `[dbo].[Student].[GivenName]`, no drop/create |
| Does the dacpac deploy correctly at all? | Publish with `BlockWhenDriftDetected=False` (case E) | Yes: `sp_rename`, the row is kept, and `dbo.__RefactorLog` gets the operation key |
| Is the schema change itself reported as drift? | The same rename without a refactorlog (case C), and an unrelated new column (case B) | No: both pass the drift check |
| Does DriftReport detect drift at all? | `ALTER TABLE ... ADD` outside DacFx (case T1) | Yes: DriftReport lists the column and Publish blocks, which is correct |
| Is it specific to column renames? | Table rename (F) and move schema (G) via refactorlog | No: both fail the same way |
| Does any refactorlog operation trigger it? | A rename of an object that is not in the target (H) | No: H passes |
| Does it persist once the refactor is applied? | Publish v2 with `Block=False`, then publish v2 again with `Block=True` (`scripts/repro.sh workaround`) | No: the second publish succeeds |
| Do `/Action:Script` or `/Action:DeployReport` fail too? | Same dacpac and options | No: only `/Action:Publish` fails |
| Is it a recent regression? | Nine stable SqlPackage releases, 162.1.167 to 170.6.60 (README table) | No: all nine fail. Older releases fail earlier with #18 |
| Is it specific to Azure SQL Database? | The same repro against SQL Server 2022 and 2025 containers in GitHub Actions | No: same failure on all three engines |

## 3. Where the error comes from

* The message is raised by SqlPackage/DacFx during *Initializing deployment*, before any
  script runs. The SqlPackage diagnostics log (`5-publish-v2.diagnostics.log` in the artifacts) shows
  `Microsoft.SqlServer.Dac.DacServicesException: Could not deploy package. Error SQL0: Database has drifted from its registered data-tier application.`
  right after the model comparison (`CompareStore`) finishes. The diagnostics log does not
  say which elements were considered different.
* This logic is part of the DacFx engine (`Microsoft.SqlServer.Dac*.dll`,
  `Microsoft.Data.Tools.Schema.Sql.dll`), which ships in the `Microsoft.SqlServer.DacFx`
  and `Microsoft.SqlPackage` NuGet packages.
* The public repository <https://github.com/microsoft/DacFx> contains only the
  `Microsoft.Build.Sql` SDK and its templates (`src/`, `test/`) and the issue tracker. The engine source is not
  published there.
* The license that ships with SqlPackage (`license.txt` in the `Microsoft.SqlPackage` package,
  *Microsoft Software License Terms – Microsoft SQL Server Data-Tier Application Framework*)
  says you may not "reverse engineer, decompile or disassemble the software, or otherwise attempt
  to derive the source code for the software". The engine was therefore **not** decompiled or
  disassembled. Everything here comes from observing behaviour.

### Hypothesis (not verified against source)

The observed pattern (fails only when an operation is pending *and* its object exists in the
target, and succeeds once the operation is recorded in `__RefactorLog`) is consistent with
Publish applying the pending refactor operations to one side of the drift comparison (the target
model or the registered model) but not the other. DriftReport doesn't read a source dacpac, so
it has no refactor operations to apply, which would explain why it reports nothing.
Only the DacFx team can confirm or refute this.

## 4. Can a code fix be proposed upstream?

No, not as code:

* The defect is in the DacFx deployment engine, which isn't open source. Its license forbids the
  decompilation needed to write a patch against it.
* The only public code in microsoft/DacFx is the `Microsoft.Build.Sql` SDK. The SDK output is
  correct: the dacpac contains the expected `refactor.xml`, and the same dacpac deploys correctly
  with `BlockWhenDriftDetected=False`. Changing the SDK wouldn't fix the drift check, and
  any SDK-side workaround (for example, dropping the refactorlog) would turn the rename back into
  a destructive drop + add.

The upstream issue (draft in `docs/upstream-issue-draft.md`) therefore describes the expected
behaviour and the evidence. It doesn't propose a patch.

## 5. Environment used locally

* macOS 27.2 (arm64), Podman 6.1.4 with the docker-compose v5.7.0 provider
* .NET SDK 11.0.100 / 10.0.403, .NET runtime 10.0.15
* Microsoft.Build.Sql 2.4.0, SqlPackage 170.6.60.2 (`dotnet tool`)
* Target: `mcr.microsoft.com/mssql/azure-sql-db-server:latest`, `Microsoft SQL Azure (RTM) - 12.0.2000.8`, engine edition 5
* SQL Server images (`mcr.microsoft.com/mssql/server`) are linux/amd64 only and segfaulted
  under qemu on this Mac, so SQL Server 2022 and 2025 are tested only in GitHub Actions (ubuntu-24.04, x64).
* GitHub Actions: ubuntu-24.04 x64, SQL Server 2022 `16.0.4335.5` (RTM-CU28-GDR), SQL Server 2025
  `17.0.5075.4` (RTM-CU11-GDR), Azure SQL Database container `12.0.2000.8`.
  Run: https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation/actions/runs/49682499830
