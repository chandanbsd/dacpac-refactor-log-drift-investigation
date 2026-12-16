# shellcheck shell=bash
# Common setup for repro.sh and the optional cases.sh.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
db=StudentDb

fail() { echo "ERROR: $*" >&2; exit 1; }

start() {
  local service="${SQL_SERVICE:-azuresql}" image provider endpoint
  case "$service" in
    azuresql)
      # Multi-architecture image index (amd64 and arm64).
      image=azure-sql-db-server@sha256:a3591ad6a6b0e47e768de141cd211c0bef2bf0b739cec0ff21b777894d6b411a
      provider=SqlAzureV12 ;;
    sqlserver2022) image=server:2022-CU28-GDR1-ubuntu-22.04; provider=Sql160 ;;
    sqlserver2025) image=server:2025-CU11-GDR1-ubuntu-24.04; provider=Sql170 ;;
    *) fail "Unknown SQL_SERVICE: $service" ;;
  esac
  dsp="Microsoft.Data.Tools.Schema.Sql.${provider}DatabaseSchemaProvider"

  mkdir -p artifacts
  out=$(mktemp -d "$PWD/artifacts/$service-$1-XXXXXX")
  echo "Logs and reports: $out"
  command -v python3 >/dev/null || fail "Python 3 is required to check the XML reports"
  if [[ -n "${SQLPACKAGE:-}" ]]; then
    package=("$SQLPACKAGE")
  else
    dotnet tool restore
    package=(dotnet tool run sqlpackage --)
  fi
  dotnet --version >"$out/dotnet-version.txt"
  "${package[@]}" /Version >"$out/sqlpackage-version.txt"
  echo ".NET SDK $(cat "$out/dotnet-version.txt"), SqlPackage $(cat "$out/sqlpackage-version.txt")"

  # Only use a fresh local container. Let the runtime allocate an unused loopback port.
  cli=${CONTAINER_CLI:-docker}
  if [[ -z "${CONTAINER_CLI:-}" ]] && ! docker info >/dev/null 2>&1; then cli=podman; fi
  command -v "$cli" >/dev/null || fail "Start Docker or Podman first"
  password="Aa1.$(openssl rand -hex 16)"
  if [[ -n "${GITHUB_ACTIONS:-}" ]]; then echo "::add-mask::$password"; fi
  echo "Starting $service with $cli"
  container=$(MSSQL_SA_PASSWORD="$password" "$cli" run -d -e ACCEPT_EULA=Y \
    -e MSSQL_SA_PASSWORD -p 127.0.0.1::1433 "mcr.microsoft.com/mssql/$image")
  trap '"$cli" rm -fv "$container" >/dev/null' EXIT
  endpoint=$("$cli" port "$container" 1433/tcp)
  server="127.0.0.1,${endpoint##*:}"
  for ((i=0; i<60; i++)); do
    if sql master "SELECT @@VERSION;" >"$out/server-version.txt" 2>&1; then
      head -1 "$out/server-version.txt"
      return
    fi
    sleep 2
  done
  cat "$out/server-version.txt" >&2
  "$cli" logs --tail 20 "$container" >&2
  fail "SQL did not become ready"
}

sql() {
  SQLCMDPASSWORD="$password" "$cli" exec -e SQLCMDPASSWORD "$container" \
    /opt/mssql-tools18/bin/sqlcmd -S localhost -U sa -C -b -l 5 -t 120 -W -h -1 \
    -d "$1" -Q "SET NOCOUNT ON; $2"
}

# Build db/<project> into a separate directory for each variant.
build() {
  local project=$1 dest="$out/$2"
  shift 2
  dotnet build "db/$project/StudentDb.sqlproj" -c Release -o "$dest" \
    "-p:DSP=$dsp" "-p:BaseIntermediateOutputPath=$dest/obj/" "$@" \
    >"$dest.build.log" 2>&1 || { cat "$dest.build.log" >&2; fail "Build failed: $project"; }
}

# All actions for a case use the same database and save the unabridged CLI output.
run() {
  local log=$1
  shift
  "${package[@]}" "$@" \
    "/TargetConnectionString:Server=$server;Database=$db;User ID=sa;Password=$password;Encrypt=True;TrustServerCertificate=True;Connect Timeout=30" \
    >"$out/$log.log" 2>&1 || { local rc=$?; cat "$out/$log.log" >&2; return "$rc"; }
}

register_v1() {
  # Avoid intermittent login failures when SqlPackage connects to a missing database.
  sql master "CREATE DATABASE [$db];"
  run "$1" /Action:Publish "/SourceFile:$out/v1/StudentDb.dacpac" \
    /p:RegisterDataTierApplication=True /p:BlockWhenDriftDetected=True
}

drift() {
  run "$1" /Action:DriftReport "/OutputPath:$out/$1.xml"
  python3 scripts/check_report.py "$out/$1.xml" "${2:-empty}"
}

expect_drift_error() {
  [[ $1 == 1 ]] || fail "Expected the drift error (exit 1), got Publish exit $1"
  grep -Fq 'Error SQL0: Database has drifted from its registered data-tier application.' "$out/$2.log" \
    || fail "Publish failed for a different reason"
}

summary() {
  echo "$*" | tee -a "$out/summary.md"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then echo "$*" >>"$GITHUB_STEP_SUMMARY"; fi
}
