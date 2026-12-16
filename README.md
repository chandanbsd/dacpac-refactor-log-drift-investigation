<img src="assets/icon.svg" width="64" height="64" alt="">

# Refactorlog + BlockWhenDriftDetected: Publish reports drift that DriftReport doesn't

A minimal reproduction for a SqlPackage / DacFx behaviour:

> A database is registered as a data-tier application. The next dacpac renames a column and
> records the rename in a **refactorlog**. `SqlPackage /Action:Publish` with
> `/p:BlockWhenDriftDetected=True` fails with
> **`Error SQL0: Database has drifted from its registered data-tier application.`**
> But `SqlPackage /Action:DriftReport` on the same database, run right before and right after,
> reports **no drift**, and the failed publish leaves the database unchanged.

The example uses a single `dbo.Student` table, the [Azure SQL Database container](https://learn.microsoft.com/azure/azure-sql/database/azure-sql-database-container-quickstart)
(which also runs natively on Apple silicon), and SQL Server 2022/2025 containers, all started with Docker Compose.
The GitHub Actions workflow runs the same scripts and keeps every log and report as an artifact.

## What happens

| Step | Command | Result |
|---|---|---|
| 1 | Publish `db/v1` (`FirstName` column) with `RegisterDataTierApplication=True` | ✅ succeeds, the database is registered |
| 2 | Insert a row | |
| 3 | `DriftReport` | ✅ empty: `<Additions /><Removals /><Modifications />` |
| 4 | `DeployReport` for `db/v2` | ✅ one operation: `Rename [dbo].[Student].[GivenName]` |
| 5 | Publish `db/v2` (`FirstName` → `GivenName` via `StudentDb.refactorlog`) with `RegisterDataTierApplication=True`, `BlockWhenDriftDetected=True` | ❌ `Error SQL0: Database has drifted from its registered data-tier application.` exit code 1 |
| 6 | `DriftReport` | ✅ still empty |
| 7 | Inspect the database | unchanged: still `FirstName`, row intact, no `dbo.__RefactorLog` table |

Expected: step 5 succeeds (renames the column with `sp_rename` and records the refactor
operation in `dbo.__RefactorLog`), because nothing changed the database outside DacFx.

## What triggers it (case matrix)

Every case starts from a new database where `db/v1` was published with
`RegisterDataTierApplication=True`. SqlPackage 170.6.60; the results are identical on the Azure
SQL Database container (locally and in CI) and on SQL Server 2022 (CI). `scripts/cases.sh`
produces this table.

| Case | Step 4 publishes | Register | Block | DriftReport before | Step 4 result |
|---|---|---|---|---|---|
| A | same dacpac as registered | True | True | empty | ✅ |
| B | new nullable column, no refactorlog | True | True | empty | ✅ |
| C | column rename **without** refactorlog (drop + add) | True | True | empty | ✅ |
| **D** | **column rename with refactorlog (operation not yet applied)** | True | True | empty | ❌ drifted |
| E | same as D | True | **False** | empty | ✅ |
| **F** | **table rename with refactorlog** | True | True | empty | ❌ drifted |
| **G** | **move schema with refactorlog** | True | True | empty | ❌ drifted |
| H | refactorlog rename of an object the target does not have | True | True | empty | ✅ |
| J | same as D | **False** | True | empty | ✅ (see T2: the drift check does not run) |
| T1 | real drift: column added with `ALTER TABLE` outside DacFx | True | True | lists the column | ❌ drifted (correct) |
| T2 | real drift, as T1 | **False** | True | lists the column | ✅ (the drift check does not run) |

Observations:

* The false positive needs a refactorlog operation that has **not yet been applied** to the target
  (no row in `dbo.__RefactorLog`) **and** that refers to an object that **exists in the target**
  (D, F, G fail; H passes).
* Once the operation is recorded in `dbo.__RefactorLog` (after a publish with
  `BlockWhenDriftDetected=False`), later publishes of the same dacpac with
  `BlockWhenDriftDetected=True` succeed.
* The same schema change without a refactorlog (C) passes the drift check, so the schema
  change itself is not what is being reported.
* `DriftReport` does detect real drift (T1), so the drift report itself works.
* `/Action:Script` and `/Action:DeployReport` with the same options don't fail. Only
  `/Action:Publish` does.

## SqlPackage versions

Scenario D, Azure SQL Database container:

| SqlPackage | Result |
|---|---|
| 161.6374.0, 162.0.52 | fail earlier with `Unable to read data-tier application registration.` ([microsoft/DacFx#18](https://github.com/microsoft/DacFx/issues/18), fixed in 162.1.167), so this scenario can't be reached (local only) |
| 162.1.167, 162.2.111, 162.3.566, 162.4.92, 162.5.57, 170.0.94, 170.3.93, 170.5.96, 170.6.60 | ❌ `Database has drifted from its registered data-tier application.` (local and CI) |

In CI, the `sqlpackage-versions` job installs each release's own .NET runtime. Locally, releases
older than 170.3 ran on the .NET 10 runtime with `DOTNET_ROLL_FORWARD=Major`.

## Evidence from CI

[GitHub Actions run 49682499830](https://github.com/chandanbsd/dacpac-refactor-log-drift-investigation/actions/runs/49682499830), commit `06b6658`:

| Job | Expected | Result |
|---|---|---|
| `azuresql / refactorlog` (`12.0.2000.8`) | fail | ❌ REPRODUCED |
| `sqlserver2022 / refactorlog` (`16.0.4335.5`) | fail | ❌ REPRODUCED |
| `sqlserver2025 / refactorlog` (`17.0.5075.4`) | fail | ❌ REPRODUCED |
| `* / no-refactorlog` (all three targets) | pass | ✅ |
| `* / workaround` (all three targets) | pass | ✅ |
| `SqlPackage <version> / azuresql / refactorlog` (9 releases) | fail | ❌ REPRODUCED on all 9 |
| `Case matrix / azuresql`, `Case matrix / sqlserver2022` | table | same table as above on both |

Each job uploads its SqlPackage logs, drift and deploy reports, and the SqlPackage diagnostics log as an artifact.

## Run it locally

Prerequisites: Docker (or Podman with a compose provider) and the .NET 10 SDK.

```bash
export MSSQL_SA_PASSWORD='<a strong password>'   # used by compose.yaml and the scripts
dotnet tool restore                              # SqlPackage, pinned in dotnet-tools.json

docker compose up -d --wait azuresql             # Azure SQL Database container on 127.0.0.1:14333
scripts/repro.sh                                 # the bug (exits 1 while it reproduces)
scripts/repro.sh no-refactorlog                  # control: same rename without refactorlog
scripts/repro.sh workaround                      # see "Workaround" below
scripts/cases.sh                                 # the case matrix above
```

SQL Server targets (linux/amd64 images):

```bash
docker compose --profile sqlserver2022 up -d --wait sqlserver2022
SQL_SERVICE=sqlserver2022 scripts/repro.sh
```

Each run creates a new database (`StudentDb_<UTC timestamp>`) and writes every SqlPackage
log, the drift and deploy reports, and a SqlPackage diagnostics log under `artifacts/`.
The engine's data directory (`/var/opt/mssql`) is a named Docker volume, so you can
reconnect after a run, or after a container restart, and inspect the database and its
registration. `docker compose down -v` removes the containers and volumes.

| Variable | Default | Purpose |
|---|---|---|
| `MSSQL_SA_PASSWORD` | (required) | SA password for the container |
| `SQL_SERVICE` | `azuresql` | `azuresql`, `sqlserver2022` or `sqlserver2025` |
| `SQL_PORT` | `14333` | host port |
| `SQLPACKAGE` | `dotnet sqlpackage` | SqlPackage command, e.g. a path to another version |
| `DSP` | matches `SQL_SERVICE` | schema provider used to build the dacpacs |
| `CONTAINER_CLI` | `docker`, else `podman` | used to run `sqlcmd` inside the container |

## Workaround

Verified in this repo (case E, and `scripts/repro.sh workaround`):

1. Run `SqlPackage /Action:DriftReport` and continue only if it is empty. The DriftReport
   action does report real drift (case T1).
2. Publish the release that contains new refactorlog operations with
   `/p:BlockWhenDriftDetected=False` (keep `RegisterDataTierApplication=True`).
3. Later publishes can use `BlockWhenDriftDetected=True` again.

`RegisterDataTierApplication=False` is **not** a workaround: with it, the drift check doesn't
run at all, even when the database really has drifted (case T2).

## Repository layout

```
db/v1/                    StudentDb: FirstName column (registered baseline)
db/v2/                    FirstName renamed to GivenName, recorded in StudentDb.refactorlog
db/v2-no-refactorlog/     same rename without a refactorlog (control)
db/cases/                 extra cases used by scripts/cases.sh
scripts/repro.sh          step-by-step reproduction
scripts/cases.sh          case matrix
compose.yaml              Azure SQL Database container, SQL Server 2022 / 2025, named volumes
.github/workflows/        CI: repro matrix, SqlPackage version matrix, case matrix
docs/                     investigation notes and the upstream issue draft
```
