# Draft: upstream issue for microsoft/DacFx

**Not filed.** File it manually at <https://github.com/microsoft/DacFx/issues/new?template=bug_report.md>.
The repository disables blank issues (`.github/ISSUE_TEMPLATE/config.yml`: `blank_issues_enabled: false`),
and the bug template adds the `bug` label.

Checklist from the repository's `CONTRIBUTING.md`, done on 2026-12-15:

- [x] Searched open and closed issues for duplicates (`refactorlog drift`, `refactor drift`, `BlockWhenDriftDetected`,
      `drifted from its registered`, `RegisterDataTierApplication refactor`, `__RefactorLog drift`, `drift`, `refactorlog`).
      Nothing matches. Related but different: #18 (registration could not be read, fixed in 162.1.167) and #581
      (a table rename recreates dependent views).
- [x] Tested with the latest release (SqlPackage 170.6.60).
- [x] One problem per issue.
- [x] Reproduction as copy-pasteable text plus a public repository.
- [x] Reproduced in GitHub Actions on all three targets and all nine SqlPackage releases: https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation/actions/runs/49682499830
- [ ] Re-check for duplicates right before filing.

---

**Title:** Publish with BlockWhenDriftDetected fails with "Database has drifted from its registered data-tier application" when the dacpac has an unapplied refactorlog operation, but DriftReport shows no drift

**Body:**

<!-- ⚠️⚠️ Do Not Delete This! bug_report_template ⚠️⚠️ -->
<!-- Please read our Rules of Conduct: https://opensource.microsoft.com/codeofconduct/ -->
<!-- Please search existing issues to avoid creating duplicates. -->
<!-- Also please test using the latest release to make sure your issue has not already been fixed. -->
<!-- To obtain your SqlPackage version, use sqlpackage.exe /Version -->

- SqlPackage or DacFx Version: SqlPackage 170.6.60.2 (`dotnet tool`). Also reproduced with 162.1.167, 162.2.111, 162.3.566, 162.4.92, 162.5.57, 170.0.94, 170.3.93 and 170.5.96
- .NET Framework (Windows-only) or .NET Core: .NET (SqlPackage dotnet tool; .NET 10.0.15 runtime for 170.6.60)
- Environment (local platform and source/target platforms):
  - Local: macOS 27.2 arm64, and GitHub Actions `ubuntu-24.04` x64
  - Source: SDK-style project, Microsoft.Build.Sql 2.4.0, `SqlAzureV12DatabaseSchemaProvider` (`Sql160` / `Sql170` for the SQL Server targets)
  - Targets (same result on all three):
    - Azure SQL Database container `mcr.microsoft.com/mssql/azure-sql-db-server:latest` (`Microsoft SQL Azure (RTM) - 12.0.2000.8`)
    - `mcr.microsoft.com/mssql/server:2022-latest` (`16.0.4335.5`, RTM-CU28-GDR)
    - `mcr.microsoft.com/mssql/server:2025-latest` (`17.0.5075.4`, RTM-CU11-GDR)

When a database is registered as a data-tier application, publishing a dacpac whose refactorlog contains an operation that hasn't been applied to the target yet fails in *Initializing deployment* with `Database has drifted from its registered data-tier application.` `/Action:DriftReport` on the same database, run immediately before and after, reports no drift, and nothing changed the database outside of SqlPackage.

Reproduction repository (scripts, Docker Compose, GitHub Actions logs): https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation
GitHub Actions run with failing publish logs, drift reports and diagnostics logs as artifacts: https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation/actions/runs/49682499830

**Steps to Reproduce:**

1. v1 project, `Tables/Student.sql`:
   ```sql
   CREATE TABLE [dbo].[Student]
   (
       [StudentId] INT           NOT NULL IDENTITY (1, 1),
       [FirstName] NVARCHAR (50) NOT NULL,
       [LastName]  NVARCHAR (50) NOT NULL,
       CONSTRAINT [PK_Student] PRIMARY KEY CLUSTERED ([StudentId] ASC)
   );
   ```
2. Publish v1 and register it:
   ```
   sqlpackage /Action:Publish /SourceFile:v1/StudentDb.dacpac /TargetConnectionString:"..." /p:RegisterDataTierApplication=True /p:BlockWhenDriftDetected=True
   ```
   Succeeds. `master.dbo.sysdac_instances` lists `StudentDb`.
3. `sqlpackage /Action:DriftReport /TargetConnectionString:"..." /OutputPath:drift.xml` gives `<Additions /><Removals /><Modifications />`.
4. v2 project: same table with `[FirstName]` renamed to `[GivenName]`, plus `<RefactorLog Include="StudentDb.refactorlog" />` in the `.sqlproj`:
   ```xml
   <?xml version="1.0" encoding="utf-8"?>
   <Operations Version="1.0" xmlns="http://schemas.microsoft.com/sqlserver/dac/Serialization/2012/02">
     <Operation Name="Rename Refactor" Key="3f6d2a4e-8b1c-4e7a-9d5f-2c8b7a1e6f40" ChangeDateTime="12/15/2026 12:00:00">
       <Property Name="ElementName" Value="[dbo].[Student].[FirstName]" />
       <Property Name="ElementType" Value="SqlSimpleColumn" />
       <Property Name="ParentElementName" Value="[dbo].[Student]" />
       <Property Name="ParentElementType" Value="SqlTable" />
       <Property Name="NewName" Value="GivenName" />
     </Operation>
   </Operations>
   ```
   `/Action:DeployReport` for v2 shows exactly one operation: `Rename [dbo].[Student].[GivenName]`.
5. Publish v2 with the same options:
   ```
   sqlpackage /Action:Publish /SourceFile:v2/StudentDb.dacpac /TargetConnectionString:"..." /p:RegisterDataTierApplication=True /p:BlockWhenDriftDetected=True
   ```

**Expected:** the column is renamed with `sp_rename`, the operation is recorded in `dbo.__RefactorLog`, and the registration is updated. The database hasn't drifted, as DriftReport confirms.

**Actual:**
```
Publishing to database 'StudentDb' on server '127.0.0.1,14333'.
Initializing deployment (Start)
Initializing deployment (Failed)
*** Could not deploy package.
Error SQL0: Database has drifted from its registered data-tier application.
```
Exit code 1. DriftReport afterwards is still empty, and the database is unchanged (still `FirstName`, no `dbo.__RefactorLog`).

**What triggers it.** Each case uses a new database with v1 published and registered, then publishes the dacpac in the "Publishes" column:

| Case | Publishes | Register | Block | DriftReport before | Result |
|---|---|---|---|---|---|
| A | same dacpac as registered | True | True | empty | ✅ |
| B | new nullable column, no refactorlog | True | True | empty | ✅ |
| C | column rename **without** refactorlog | True | True | empty | ✅ |
| D | column rename **with** refactorlog (not yet applied) | True | True | empty | ❌ drifted |
| E | same as D | True | False | empty | ✅ |
| F | table rename with refactorlog | True | True | empty | ❌ drifted |
| G | move schema with refactorlog | True | True | empty | ❌ drifted |
| H | refactorlog rename of an object the target doesn't have | True | True | empty | ✅ |
| T1 | v1 again after `ALTER TABLE ... ADD` outside DacFx (real drift) | True | True | lists the column | ❌ drifted (correct) |

* It only happens while the refactor operation is **pending** and its object **exists** in the target. After a publish with `BlockWhenDriftDetected=False` records the key in `dbo.__RefactorLog`, publishing the same dacpac with `BlockWhenDriftDetected=True` succeeds.
* The same schema change without a refactorlog (C) passes the drift check, so the change itself isn't being reported as drift.
* `/Action:Script` and `/Action:DeployReport` with the same options don't fail. Only `/Action:Publish` does.

**Workaround we use:** run `/Action:DriftReport`, and if it's empty, publish with `/p:BlockWhenDriftDetected=False` for the release that adds refactor operations. This loses drift protection for that one publish unless the DriftReport gate is kept.

**Did this occur in prior versions?  If not - which version(s) did it work in?**

We found no version where it works. 161.6374.0 and 162.0.52 can't reach this point: they fail earlier with `Unable to read data-tier application registration.` (#18). Every stable release from 162.1.167 through 170.6.60 (162.1.167, 162.2.111, 162.3.566, 162.4.92, 162.5.57, 170.0.94, 170.3.93, 170.5.96, 170.6.60) fails as described.

(DacFx/SqlPackage/SSMS/Azure Data Studio): SqlPackage (CLI, dotnet tool)
