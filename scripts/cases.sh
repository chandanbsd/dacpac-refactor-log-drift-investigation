#!/usr/bin/env bash
# Optional variations. Each case starts with a newly registered copy of v1.
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
start cases

build v1 v1
build v2 v2
build v2 without-log -p:SkipRefactorLog=true
for project in add-column table-rename move-schema rename-new-object; do
  build "cases/$project" "$project"
done

test_case() {
  local id=$1 project=$2 expected=$3 register=${4:-True} block=${5:-True} report=${6:-empty}
  local db="Case$id" rc=0
  echo "Running $id ($project)"
  register_v1 "$id-v1"
  if [[ $report == notes ]]; then
    sql "$db" "ALTER TABLE dbo.Student ADD Notes nvarchar(10) NULL;"
  fi
  drift "$id-before" "$report"
  run "$id-publish" /Action:Publish "/SourceFile:$out/$project/StudentDb.dacpac" \
    "/p:RegisterDataTierApplication=$register" "/p:BlockWhenDriftDetected=$block" || rc=$?
  if [[ $expected == blocked ]]; then
    expect_drift_error "$rc" "$id-publish"
  elif (( rc != 0 )); then
    fail "Case $id failed with exit $rc"
  fi
  summary "| $id | $project | $register | $block | $report | $expected |"
}

summary '| Case | Project | Register | Block | DriftReport | Publish |'
summary '|---|---|---|---|---|---|'
#         ID  Project            Result      Register Block  DriftReport
test_case A   v1                 published
test_case B   add-column         published
test_case C   without-log        published
test_case D   v2                 blocked
test_case E   v2                 published   True     False
test_case F   table-rename       blocked
test_case G   move-schema        blocked
test_case H   rename-new-object  published
test_case J   v2                 published   False
test_case T1  v1                 blocked     True     True   notes
test_case T2  v1                 published   False    True   notes
