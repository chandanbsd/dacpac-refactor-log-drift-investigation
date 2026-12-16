# shellcheck shell=bash
# Shared helpers for repro.sh and cases.sh. Source this file; do not run it.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# ---------------------------------------------------------------- settings ---
# Every setting can be overridden with an environment variable.

# Host and port the SQL container publishes (see compose.yaml).
SQL_HOST="${SQL_HOST:-127.0.0.1}"
SQL_PORT="${SQL_PORT:-14333}"
SQL_USER="${SQL_USER:-sa}"
: "${MSSQL_SA_PASSWORD:?Set MSSQL_SA_PASSWORD (the same value you gave compose.yaml)}"

# Compose service that runs the target engine: azuresql | sqlserver2022 | sqlserver2025
SQL_SERVICE="${SQL_SERVICE:-azuresql}"

# DacFx schema provider used to build the dacpacs. Pick the one that matches the target.
#   azuresql       -> Microsoft.Data.Tools.Schema.Sql.SqlAzureV12DatabaseSchemaProvider
#   sqlserver2022  -> Microsoft.Data.Tools.Schema.Sql.Sql160DatabaseSchemaProvider
#   sqlserver2025  -> Microsoft.Data.Tools.Schema.Sql.Sql170DatabaseSchemaProvider
if [[ -z "${DSP:-}" ]]; then
  case "$SQL_SERVICE" in
    sqlserver2022) DSP=Microsoft.Data.Tools.Schema.Sql.Sql160DatabaseSchemaProvider ;;
    sqlserver2025) DSP=Microsoft.Data.Tools.Schema.Sql.Sql170DatabaseSchemaProvider ;;
    *)             DSP=Microsoft.Data.Tools.Schema.Sql.SqlAzureV12DatabaseSchemaProvider ;;
  esac
fi

# SqlPackage command. Defaults to the version pinned in dotnet-tools.json.
read -r -a SQLPACKAGE <<<"${SQLPACKAGE:-dotnet sqlpackage}"

# docker or podman. Only used to run sqlcmd inside the SQL container.
if [[ -z "${CONTAINER_CLI:-}" ]]; then
  if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then CONTAINER_CLI=docker
  elif command -v podman >/dev/null 2>&1; then CONTAINER_CLI=podman
  else CONTAINER_CLI=docker; fi
fi

BUILD_DIR="$REPO_ROOT/artifacts/build/$SQL_SERVICE"

# ------------------------------------------------------------------ output ---
if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
  group()    { echo "::group::$*"; }
  endgroup() { echo "::endgroup::"; }
else
  group()    { printf '\n\033[1m== %s\033[0m\n' "$*"; }
  endgroup() { :; }
fi
note() { printf '   %s\n' "$*"; }

# ----------------------------------------------------------------- helpers ---
conn_str() { # $1 = database name
  printf 'Server=%s,%s;Database=%s;User ID=%s;Password=%s;Encrypt=True;TrustServerCertificate=True;Connect Timeout=30' \
    "$SQL_HOST" "$SQL_PORT" "$1" "$SQL_USER" "$MSSQL_SA_PASSWORD"
}

# Run sqlcmd inside the SQL container. $1 = database, $2 = query.
sql() {
  local id
  id="$(cd "$REPO_ROOT" && $CONTAINER_CLI compose ps -q "$SQL_SERVICE" 2>/dev/null)"
  [[ -n "$id" ]] || { echo "SQL service '$SQL_SERVICE' is not running. Start it with: $CONTAINER_CLI compose up -d --wait $SQL_SERVICE" >&2; return 2; }
  $CONTAINER_CLI exec "$id" /bin/bash -c '
    for c in /opt/mssql-tools18/bin/sqlcmd /opt/mssql-tools/bin/sqlcmd; do [ -x "$c" ] && exec "$c" -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -C -b -W -s " | " -d "$1" -Q "SET NOCOUNT ON; $2"; done
    echo "sqlcmd not found in container" >&2; exit 2' _ "$1" "$2"
}

# Build one project in db/ into $BUILD_DIR/<name>/StudentDb.dacpac. $1 = path under db/.
build() {
  local proj="$1" out="$BUILD_DIR/${1//\//-}"
  dotnet build "$REPO_ROOT/db/$proj/StudentDb.sqlproj" -c Release -nologo -v quiet \
    "-p:DSP=$DSP" "-p:BaseIntermediateOutputPath=$out/obj/" -o "$out" >"$out.build.log" 2>&1 \
    || { cat "$out.build.log"; echo "Build of db/$proj failed" >&2; return 2; }
  echo "$out/StudentDb.dacpac"
}

# Run SqlPackage, tee output to a log file, return SqlPackage's exit code.
# $1 = log file, rest = SqlPackage arguments.
sqlpackage() {
  local log="$1"; shift
  "${SQLPACKAGE[@]}" "$@" 2>&1 | tee "$log"
  return "${PIPESTATUS[0]}"
}

# Publish with the options that matter for this repro. $1 = log, $2 = dacpac, $3 = db, rest = extra arguments.
# RegisterDataTierApplication and BlockWhenDriftDetected are True unless REGISTER=False or
# BLOCK=False is set for the call. Each property is passed exactly once.
publish() {
  local log="$1" dac="$2" db="$3"; shift 3
  sqlpackage "$log" /Action:Publish "/SourceFile:$dac" "/TargetConnectionString:$(conn_str "$db")" \
    "/p:RegisterDataTierApplication=${REGISTER:-True}" "/p:BlockWhenDriftDetected=${BLOCK:-True}" "$@"
}

# Write a drift report. $1 = output xml, $2 = db. Prints the report.
drift_report() {
  sqlpackage "${1%.xml}.log" /Action:DriftReport "/TargetConnectionString:$(conn_str "$2")" "/OutputPath:$1" >/dev/null \
    || { cat "${1%.xml}.log"; return 2; }
  cat "$1"; echo
}

# True when a drift report XML lists no additions, removals or modifications.
drift_report_is_empty() {
  ! grep -q '<Object ' "$1"
}

# Print a single SqlPackage version string.
sqlpackage_version() { "${SQLPACKAGE[@]}" /Version 2>/dev/null | tr -d '\r' | tail -1; }
