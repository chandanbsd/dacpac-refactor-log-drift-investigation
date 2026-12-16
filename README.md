# SqlPackage blocks a column rename despite an empty DriftReport

The first publish registers [v1](db/v1/Tables/Student.sql) on an empty database. [v2](db/v2/Tables/Student.sql)
renames `dbo.Student.FirstName` to `GivenName` using [one refactorlog entry](db/v2/StudentDb.refactorlog).
Both publishes use `RegisterDataTierApplication=True` and `BlockWhenDriftDetected=True`.

**Expected** — The schema still matches the v1 registration, so Publish should apply the rename.

**Observed with SqlPackage 170.6.60.2** — DeployReport plans one `Rename`. Publish exits 1 during
initialization. DriftReport is empty on the same database both before and after.

```text
Initializing deployment (Failed)
*** Could not deploy package.
Error SQL0: Database has drifted from its registered data-tier application.
```

```xml
<DriftReport xmlns="http://schemas.microsoft.com/sqlserver/dac/DriftReport/2012/02">
  <Additions />
  <Removals />
  <Modifications />
</DriftReport>
```

## Reproduce

Use Bash on Linux or macOS with Docker or Podman, the .NET 10 SDK (runtime 10.0.15 or a
later 10.0 patch), Python 3 and OpenSSL. From the repository root, run

```bash
scripts/repro.sh
```

The [script](scripts/repro.sh) restores the pinned SqlPackage tool, builds both projects and
runs a disposable [Azure SQL Database container](https://learn.microsoft.com/azure/azure-sql/database/azure-sql-database-container-quickstart)
on localhost with `ACCEPT_EULA=Y`. It removes the container on exit and prints the directory
under `artifacts/` containing the logs, XML reports and database state.

The script prints **`REPRODUCED` and exits 0** only after checking the exact publish error, the
planned rename, both empty reports and the original columns. An unexpected success or failed check exits nonzero.

For a control, run `scripts/repro.sh no-refactorlog`. It builds the same v2 project without
the refactorlog and uses identical publish settings. Publish succeeds by rebuilding the empty
table. This would risk data loss on a populated table.

[Direct CLI commands](docs/investigation.md#run-sqlpackage-directly) · [Additional checks and CI logs](docs/investigation.md#what-changes-the-result) · [Upstream issue draft](docs/upstream-issue-draft.md)
