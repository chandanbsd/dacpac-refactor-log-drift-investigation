#!/usr/bin/env bash
# Runs every case in the table below against its own new database and prints a
# Markdown table of the results. Each case:
#   1. publishes db/v1 with RegisterDataTierApplication=True
#   2. optionally runs a T-SQL statement against the database (to create real drift)
#   3. writes a DriftReport
#   4. publishes the case's dacpac with the Register and Block values from the table
#
# The script exits 0 when every case ran; it does not judge the results.
# Exit code 2 means a case could not be set up.

source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

RUN_ID="$(date -u +%Y%m%d%H%M%S)"
OUT="${OUT_DIR:-$REPO_ROOT/artifacts/$SQL_SERVICE/cases/$RUN_ID}"
mkdir -p "$OUT" "$BUILD_DIR"

# id | project under db/ | Register | Block | T-SQL for step 2 (optional) | description
CASES=(
  "A|v1|True|True||Same dacpac as registered (no changes)"
  "B|cases/add-column|True|True||New column, no refactorlog"
  "C|v2-no-refactorlog|True|True||Column rename WITHOUT refactorlog (drop + add)"
  "D|v2|True|True||Column rename WITH refactorlog (pending)"
  "E|v2|True|False||Column rename WITH refactorlog, BlockWhenDriftDetected=False"
  "F|cases/table-rename|True|True||Table rename WITH refactorlog (pending)"
  "G|cases/move-schema|True|True||Move schema WITH refactorlog (pending)"
  "H|cases/rename-new-object|True|True||Refactorlog rename of an object the target does not have"
  "J|v2|False|True||Column rename WITH refactorlog, RegisterDataTierApplication=False"
  "T1|v1|True|True|ALTER TABLE dbo.Student ADD Notes NVARCHAR(10) NULL;|Real drift (column added outside DacFx)"
  "T2|v1|False|True|ALTER TABLE dbo.Student ADD Notes NVARCHAR(10) NULL;|Real drift, RegisterDataTierApplication=False"
)

group "Environment"
note "SQL service     : $SQL_SERVICE ($SQL_HOST,$SQL_PORT)"
note "schema provider : $DSP"
note "SqlPackage      : $(sqlpackage_version)"
note "output folder   : $OUT"
endgroup

group "Build dacpacs"
V1_DACPAC="$(build v1)" || exit 2
built=" v1 "
for c in "${CASES[@]}"; do
  IFS='|' read -r _ proj _ _ _ _ <<<"$c"
  case "$built" in *" $proj "*) continue ;; esac
  dac="$(build "$proj")" || exit 2
  built="$built$proj "
  note "$proj -> $dac"
done
endgroup

TABLE="$OUT/cases.md"
{
  echo "### Case matrix: $SQL_SERVICE, SqlPackage \`$(sqlpackage_version)\`"
  echo
  echo "Every case starts from a new database where \`db/v1\` was published with \`RegisterDataTierApplication=True\`."
  echo
  echo "| Case | What step 4 publishes | Register | Block | DriftReport before step 4 | Step 4 result |"
  echo "|---|---|---|---|---|---|"
} >"$TABLE"

for c in "${CASES[@]}"; do
  IFS='|' read -r id proj register block tsql desc <<<"$c"
  db="Case${id}_$RUN_ID"
  group "Case $id: $desc"
  publish "$OUT/$id-1-publish-v1.log" "$V1_DACPAC" "$db" >/dev/null || { cat "$OUT/$id-1-publish-v1.log"; exit 2; }
  if [[ -n "$tsql" ]]; then sql "$db" "$tsql" || exit 2; fi
  drift_report "$OUT/$id-3-drift-report.xml" "$db" || exit 2
  if drift_report_is_empty "$OUT/$id-3-drift-report.xml"; then drift="empty"
  else drift="$(grep -o '<Object [^>]*>' "$OUT/$id-3-drift-report.xml" | sed -E 's/.*Name="([^"]*)" Parent="([^"]*)".*Type="([^"]*)".*/\2.\1 (\3)/' | paste -sd ';' - | sed 's/;/; /g')"; fi

  extra=()
  [[ "$proj" == v2-no-refactorlog ]] && extra+=(/p:BlockOnPossibleDataLoss=False)
  REGISTER="$register" BLOCK="$block" publish "$OUT/$id-4-publish.log" "$BUILD_DIR/${proj//\//-}/StudentDb.dacpac" "$db" ${extra[@]+"${extra[@]}"}
  rc=$?
  if [[ $rc -eq 0 ]]; then result="✅ published"
  else result="❌ exit $rc: $(grep -E '^(Error|\*\*\*|Unable)' "$OUT/$id-4-publish.log" | grep -v 'Could not deploy package' | head -1)"; fi
  endgroup
  echo "| $id | $desc (\`db/$proj\`) | $register | $block | $drift | $result |" >>"$TABLE"
done

echo >>"$TABLE"
cat "$TABLE"
[[ -n "${GITHUB_STEP_SUMMARY:-}" ]] && cat "$TABLE" >>"$GITHUB_STEP_SUMMARY"
exit 0
