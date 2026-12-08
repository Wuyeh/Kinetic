#!/bin/zsh
# Explicit production-adapter benchmark; long-running and never part of normal CI.
set -euo pipefail
root="${0:A:h:h:h}"
stage="${1:-before}"
[[ "$stage" == before || "$stage" == after ]] || { print -u2 'Use before or after'; exit 64; }
cd "$root"
output="$root/.build/PerformanceMilestone"
mkdir -p "$output"
group="${2:-all}"
[[ "$group" == all || "$group" == switches || "$group" == lifetime || "$group" == preview || "$group" == resources || "$group" == policy || "$group" == modelSources ]] || { print -u2 'Use all, switches, lifetime, preview, resources, policy or modelSources'; exit 64; }
attempt="${3:-}"
[[ -z "$attempt" || "$attempt" =~ '^[a-zA-Z0-9]+$' ]] || { print -u2 'Attempt must contain only letters and digits'; exit 64; }
suffix="$stage-$group${attempt:+-$attempt}"
result="$output/Matrix-$suffix.xcresult"
[[ ! -e "$result" ]] || { print -u2 "Keep existing evidence: $result already exists"; exit 73; }
model_sharing=1
[[ "$stage" == before && "$group" == resources ]] && model_sharing=0
retain_model_source=0
[[ "$stage" == before && "$group" == modelSources ]] && retain_model_source=1
TEST_RUNNER_WPE_RETAIN_MODEL_SOURCE_BYTES="$retain_model_source" TEST_RUNNER_WPE_SHARE_IMMUTABLE_MODELS="$model_sharing" TEST_RUNNER_KINETIC_PERFORMANCE_BENCHMARK=1 TEST_RUNNER_KINETIC_PERFORMANCE_STAGE="$stage" TEST_RUNNER_KINETIC_PERFORMANCE_GROUP="$group" \
/usr/bin/caffeinate -di xcodebuild -workspace Kinetic.xcworkspace -scheme Kinetic -configuration Debug \
    -destination 'platform=macOS,arch=arm64' -derivedDataPath .build/DerivedData-Playlist \
    -clonedSourcePackagesDirPath .build/DerivedData-Merged/SourcePackages -disableAutomaticPackageResolution \
    ARCHS=arm64 ONLY_ACTIVE_ARCH=YES SWIFT_OPTIMIZATION_LEVEL=-O \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 1800 -maximum-test-execution-time-allowance 1800 \
    -parallel-testing-enabled NO -only-testing:KineticTests/PerformanceBaselineTests \
    -resultBundlePath "$result" test > "$output/matrix-$suffix.log" 2>&1
xcrun xcresulttool get test-results summary --path "$result" > "$output/summary-$suffix.json"
python3 - "$output/summary-$suffix.json" <<'PY'
import json,sys
s=json.load(open(sys.argv[1]))
assert s['result']=='Passed' and s['passedTests']==1 and s['skippedTests']==0, s
print('Performance matrix passed; no skipped benchmarks.')
PY
xcrun xcresulttool export attachments --path "$result" --output-path "$output/attachments-$suffix"
