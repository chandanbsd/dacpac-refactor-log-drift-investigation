#!/usr/bin/env bash
# Usage: scripts/repro.sh [refactorlog | no-refactorlog | workaround]
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

scenario=${1:-refactorlog}
skip=False
block=True
plan=Rename
case "$scenario" in
  refactorlog) ;;
  no-refactorlog) skip=True; plan=TableRebuild ;;
  workaround) block=False ;;
  *) fail "Unknown scenario: $scenario" ;;
esac

start "$scenario"
build v1 v1
build v2 v2 "-p:SkipRefactorLog=$skip"

echo "Registering v1 (dbo.Student.FirstName)"
register_v1 publish-v1

# Leave the table empty so the control needs no data-loss overrides.
drift before
echo "DriftReport before: empty"
options=("/SourceFile:$out/v2/StudentDb.dacpac" /p:RegisterDataTierApplication=True
         "/p:BlockWhenDriftDetected=$block")
run plan /Action:DeployReport "${options[@]}" "/OutputPath:$out/plan.xml"
python3 scripts/check_report.py "$out/plan.xml" "$plan"
echo "DeployReport: $plan"

echo "Publishing v2 (RegisterDataTierApplication=True, BlockWhenDriftDetected=$block)"
rc=0
run publish-v2 /Action:Publish "${options[@]}" "/DiagnosticsFile:$out/diagnostics.log" || rc=$?
echo "Publish v2 exit: $rc"
drift after
echo "DriftReport after: empty"

sql "$db" "SELECT STRING_AGG(name, ', ') WITHIN GROUP (ORDER BY column_id)
  FROM sys.columns WHERE object_id = OBJECT_ID('dbo.Student');
  IF OBJECT_ID('dbo.__RefactorLog') IS NULL SELECT 'No dbo.__RefactorLog'
  ELSE SELECT OperationKey FROM dbo.__RefactorLog;" | tee "$out/state.txt"

if [[ $scenario == refactorlog ]]; then
  (( rc != 0 )) || fail "NOT REPRODUCED: Publish v2 succeeded"
  expect_drift_error "$rc" publish-v2
  grep -Fxq 'StudentId, FirstName, LastName' "$out/state.txt" || fail "Expected the original columns"
  grep -Fxq 'No dbo.__RefactorLog' "$out/state.txt" || fail "Unexpected refactor log"
  summary "REPRODUCED: Publish blocked the rename (SQL0, exit 1). Both drift reports are empty."
else
  (( rc == 0 )) || fail "Expected v2 to publish successfully"
  grep -Fxq 'StudentId, GivenName, LastName' "$out/state.txt" || fail "Expected the new columns"
  if [[ $scenario == workaround ]]; then
    grep -Fixq 3f6d2a4e-8b1c-4e7a-9d5f-2c8b7a1e6f40 "$out/state.txt" || fail "Missing rename key"
    run republish-v2 /Action:Publish "/SourceFile:$out/v2/StudentDb.dacpac" \
      /p:RegisterDataTierApplication=True /p:BlockWhenDriftDetected=True
    summary "CONTROL PASSED: v2 applied the rename and published again with drift blocking enabled."
  else
    grep -Fxq 'No dbo.__RefactorLog' "$out/state.txt" || fail "Unexpected refactor log"
    summary "CONTROL PASSED: v2 without the refactorlog rebuilt the empty table."
  fi
fi
