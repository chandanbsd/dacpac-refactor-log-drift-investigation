#!/usr/bin/env bash
# Reproduces: SqlPackage Publish fails with "Database has drifted from its registered
# data-tier application" when the dacpac carries a refactorlog operation that has not
# been applied yet, while DriftReport on the same database reports no drift.
#
# Usage:
#   scripts/repro.sh                 # v1 -> v2 (column rename recorded in a refactorlog)
#   scripts/repro.sh no-refactorlog  # control: v1 -> same rename without a refactorlog
#   scripts/repro.sh workaround      # v1 -> v2 with BlockWhenDriftDetected=False, after
#                                    # checking DriftReport is empty; then v2 again with True
#
# Exit code: the exit code of the "Publish v2" step (non-zero = publish failed), or of the
# second Publish v2 in the workaround scenario; 2 if setup failed before that step.

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

SCENARIO="${1:-refactorlog}"
case "$SCENARIO" in
  refactorlog)    V2_PROJECT=v2;                 V2_EXTRA=() ;;
  # Without a refactorlog the rename is a drop + add of a column: allow the data loss, and let
  # DacFx supply a default so the new NOT NULL column can be added to a table that has a row.
  no-refactorlog) V2_PROJECT=v2-no-refactorlog;  V2_EXTRA=(/p:BlockOnPossibleDataLoss=False /p:GenerateSmartDefaults=True) ;;
  workaround)     V2_PROJECT=v2;                 V2_EXTRA=() ;;
  *) echo "Unknown scenario '$SCENARIO' (expected: refactorlog | no-refactorlog | workaround)" >&2; exit 2 ;;
esac
V2_BLOCK=True; [[ "$SCENARIO" == workaround ]] && V2_BLOCK=False

# A new database per run, so re-running against a persisted volume never reuses state.
DB_NAME="${DB_NAME:-StudentDb_$(date -u +%Y%m%d%H%M%S)}"
OUT="${OUT_DIR:-$REPO_ROOT/artifacts/$SQL_SERVICE/$SCENARIO/$DB_NAME}"
mkdir -p "$OUT" "$BUILD_DIR"

group "Environment"
note "scenario        : $SCENARIO"
note "SQL service     : $SQL_SERVICE ($SQL_HOST,$SQL_PORT)"
note "database        : $DB_NAME"
note "schema provider : $DSP"
note "SqlPackage      : ${SQLPACKAGE[*]} -> $(sqlpackage_version)"
note "dotnet SDK      : $(dotnet --version)"
note "output folder   : $OUT"
sql master "SELECT @@VERSION AS version; SELECT SERVERPROPERTY('EngineEdition') AS engine_edition;" | tee "$OUT/server-version.txt" || exit 2
endgroup

group "Build dacpacs (db/v1 and db/$V2_PROJECT)"
V1_DACPAC="$(build v1)" || exit 2
V2_DACPAC="$(build "$V2_PROJECT")" || exit 2
note "v1: $V1_DACPAC"
note "v2: $V2_DACPAC"
if unzip -p "$V2_DACPAC" refactor.xml >/dev/null 2>&1; then
  note "v2 dacpac contains refactor.xml:"; unzip -p "$V2_DACPAC" refactor.xml | sed 's/^/     /'
else
  note "v2 dacpac contains no refactor.xml"
fi
endgroup

group "Step 1: publish v1 and register it as a data-tier application"
publish "$OUT/1-publish-v1.log" "$V1_DACPAC" "$DB_NAME" || { echo "Step 1 failed" >&2; exit 2; }
endgroup

group "Step 2: add a row, so data loss would be visible"
sql "$DB_NAME" "INSERT INTO dbo.Student (FirstName, LastName) VALUES (N'Ada', N'Lovelace'); SELECT * FROM dbo.Student;" || exit 2
endgroup

group "Step 3: DriftReport before publishing v2 (expected: empty)"
drift_report "$OUT/3-drift-report-before.xml" "$DB_NAME" || exit 2
endgroup

group "Step 4: DeployReport for v2 (what Publish plans to do)"
sqlpackage "$OUT/4-deploy-report.log" /Action:DeployReport "/SourceFile:$V2_DACPAC" \
  "/TargetConnectionString:$(conn_str "$DB_NAME")" "/OutputPath:$OUT/4-deploy-report.xml" \
  /p:RegisterDataTierApplication=True /p:BlockWhenDriftDetected=True ${V2_EXTRA[@]+"${V2_EXTRA[@]}"} >/dev/null || exit 2
cat "$OUT/4-deploy-report.xml"; echo
endgroup

if [[ "$SCENARIO" == workaround ]] && ! drift_report_is_empty "$OUT/3-drift-report-before.xml"; then
  echo "DriftReport is not empty: the database really has drifted. Not applying the workaround." >&2; exit 2
fi

group "Step 5: publish v2 with RegisterDataTierApplication=True and BlockWhenDriftDetected=$V2_BLOCK"
BLOCK=$V2_BLOCK publish "$OUT/5-publish-v2.log" "$V2_DACPAC" "$DB_NAME" ${V2_EXTRA[@]+"${V2_EXTRA[@]}"} \
  "/DiagnosticsFile:$OUT/5-publish-v2.diagnostics.log"
PUBLISH_RC=$?
note "SqlPackage exit code: $PUBLISH_RC"
endgroup

group "Step 6: DriftReport after publishing v2"
drift_report "$OUT/6-drift-report-after.xml" "$DB_NAME" || exit 2
endgroup

group "Step 7: database state after publishing v2"
sql "$DB_NAME" "SELECT name AS student_columns FROM sys.columns WHERE object_id = OBJECT_ID(N'dbo.Student') ORDER BY column_id;
SELECT * FROM dbo.Student;
IF OBJECT_ID(N'dbo.__RefactorLog') IS NULL SELECT N'(dbo.__RefactorLog does not exist)' AS refactorlog_table
ELSE SELECT OperationKey AS applied_refactor_operations FROM dbo.__RefactorLog;" | tee "$OUT/7-database-state.txt"
endgroup

if [[ "$SCENARIO" == workaround ]]; then
  group "Step 8: publish v2 again, now with BlockWhenDriftDetected=True"
  publish "$OUT/8-republish-v2.log" "$V2_DACPAC" "$DB_NAME"
  REPUBLISH_RC=$?
  note "SqlPackage exit code: $REPUBLISH_RC"
  endgroup
  {
    echo "### $SQL_SERVICE / workaround"
    echo
    echo "| | |"
    echo "|---|---|"
    echo "| SqlPackage | \`$(sqlpackage_version)\` |"
    echo "| DriftReport before Publish v2 empty | $(drift_report_is_empty "$OUT/3-drift-report-before.xml" && echo yes || echo no) |"
    echo "| Publish v2 with BlockWhenDriftDetected=False exit code | $PUBLISH_RC |"
    echo "| DriftReport after Publish v2 empty | $(drift_report_is_empty "$OUT/6-drift-report-after.xml" && echo yes || echo no) |"
    echo "| Publish v2 again with BlockWhenDriftDetected=True exit code | $REPUBLISH_RC |"
    echo
  } | tee "$OUT/summary.md"
  [[ -n "${GITHUB_STEP_SUMMARY:-}" ]] && cat "$OUT/summary.md" >>"$GITHUB_STEP_SUMMARY"
  [[ $PUBLISH_RC -ne 0 ]] && exit "$PUBLISH_RC"
  exit "$REPUBLISH_RC"
fi

# ------------------------------------------------------------------ verdict ---
before_empty=no; drift_report_is_empty "$OUT/3-drift-report-before.xml" && before_empty=yes
after_empty=no;  drift_report_is_empty "$OUT/6-drift-report-after.xml"  && after_empty=yes
drift_error=no;  grep -q "Database has drifted from its registered data-tier application" "$OUT/5-publish-v2.log" && drift_error=yes
gate_passed=no;  grep -q "Initializing deployment (Complete)" "$OUT/5-publish-v2.log" && gate_passed=yes

if [[ $PUBLISH_RC -ne 0 && $drift_error == yes && $before_empty == yes && $after_empty == yes ]]; then
  verdict="REPRODUCED: Publish reported drift, but DriftReport is empty before and after."
elif [[ $PUBLISH_RC -eq 0 ]]; then
  verdict="NOT REPRODUCED: Publish v2 succeeded."
else
  verdict="DIFFERENT FAILURE: see $OUT/5-publish-v2.log"
fi

{
  echo "### $SQL_SERVICE / $SCENARIO"
  echo
  echo "| | |"
  echo "|---|---|"
  echo "| SqlPackage | \`$(sqlpackage_version)\` |"
  echo "| Schema provider | \`${DSP##*.}\` |"
  echo "| DriftReport before Publish v2 empty | $before_empty |"
  echo "| Publish v2 exit code | $PUBLISH_RC |"
  echo "| Publish v2 got past 'Initializing deployment' (drift check) | $gate_passed |"
  echo "| Publish v2 printed 'Database has drifted…' | $drift_error |"
  echo "| DriftReport after Publish v2 empty | $after_empty |"
  echo "| **Verdict** | **$verdict** |"
  echo
} | tee "$OUT/summary.md"
[[ -n "${GITHUB_STEP_SUMMARY:-}" ]] && cat "$OUT/summary.md" >>"$GITHUB_STEP_SUMMARY"

exit "$PUBLISH_RC"
