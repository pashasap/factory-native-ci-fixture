#!/bin/bash
# The fuzz job (D-20261126-p-66, issue #90): one xcodebuild run of FuzzUITests per pass. `ci/fuzz-plan.sh` holds the
# plan the factory chose: FUZZ_SEED, FUZZ_SECONDS, FUZZ_MAX_ACTIONS, FUZZ_BOUND, FUZZ_PASSES (2: the second pass
# replays the first with the same seed) and, optionally, FUZZ_PREAMBLE_ID with the base64 step list FUZZ_PREAMBLE.
# Before each pass the app is uninstalled, so every pass starts from a fresh install and a normal launch. Nothing
# else is set: no launch argument, no file, no state. The plan reaches the test runner as TEST_RUNNER_FUZZ_*
# (xcodebuild hands TEST_RUNNER_* to the test runner). XCTest ends a pass that runs past FUZZ_SECONDS + 120 s; the
# runner stops it at FUZZ_SECONDS + 180 s. Crash reports of the app written during the job are kept in crashes/.
#   $1 = no pass starts later than this many seconds after JOB_T0.
set +e
CUTOFF=$1
. ci/fuzz-plan.sh
A=ci/fuzz-artifacts; mkdir -p $A/logs $A/traces $A/crashes $A/captures
rm -rf /tmp/fuzz /tmp/journeys; mkdir -p /tmp/fuzz
touch $A/.started
XTR=$(ls ci/DD/Build/Products/*.xctestrun | head -1)
APP=$(ls -d ci/*.xcodeproj | head -1); APP=$(basename "$APP" .xcodeproj)
ALLOW=$((FUZZ_SECONDS + 120)); STOP=$((FUZZ_SECONDS + 180))
xcrun simctl boot "$SIM_UDID" > /dev/null 2>&1 < /dev/null
xcrun simctl bootstatus "$SIM_UDID" -b > /dev/null < /dev/null
echo "TIMING booted at $(( $(date +%s) - JOB_T0 ))s" | tee -a $A/timing.txt
xcrun simctl ui "$SIM_UDID" appearance "${AUDIT_APPEARANCE:-light}" < /dev/null
for N in $(seq 1 "$FUZZ_PASSES"); do
  PASS=pass-$N
  now=$(( $(date +%s) - JOB_T0 ))
  if [ $now -gt $CUTOFF ]; then
    echo "OUTCOME cutoff at $CUTOFF s: fuzz $PASS and the passes after it did not start" | tee -a $A/outcome.txt
    break
  fi
  FRESH=1
  if ! xcrun simctl uninstall "$SIM_UDID" "com.example.$APP" >/dev/null 2>&1 </dev/null; then
    C=$(xcrun simctl get_app_container "$SIM_UDID" "com.example.$APP" data 2>/dev/null </dev/null)
    [ -n "$C" ] && FRESH=0
  fi
  rm -rf /tmp/journeys
  echo "FUZZ $PASS begin at ${now}s fresh=$FRESH seed=$FUZZ_SEED" | tee -a $A/timing.txt
  TEST_RUNNER_FUZZ_PASS=$PASS TEST_RUNNER_FUZZ_SEED=$FUZZ_SEED TEST_RUNNER_FUZZ_SECONDS=$FUZZ_SECONDS \
  TEST_RUNNER_FUZZ_MAX_ACTIONS=$FUZZ_MAX_ACTIONS TEST_RUNNER_FUZZ_BOUND=$FUZZ_BOUND \
  TEST_RUNNER_FUZZ_PREAMBLE_ID="$FUZZ_PREAMBLE_ID" TEST_RUNNER_FUZZ_PREAMBLE="$FUZZ_PREAMBLE" \
  TEST_RUNNER_JOURNEY_FRESH=$FRESH TEST_RUNNER_JOURNEY_APP_ID="com.example.$APP" NSUnbufferedIO=YES \
  xcodebuild test-without-building -xctestrun "$XTR" \
    -destination "platform=iOS Simulator,id=$SIM_UDID" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance $ALLOW -maximum-test-execution-time-allowance $ALLOW \
    -parallel-testing-enabled NO -resultBundlePath "$A/$PASS.xcresult" \
    "-only-testing:AuditStopsUITests/FuzzUITests/test_fuzz" > "$A/logs/$PASS.log" 2>&1 < /dev/null &
  pid=$!; waited=0
  while kill -0 $pid 2>/dev/null; do
    sleep 1; waited=$((waited+1))
    if [ $waited -ge $STOP ]; then
      echo "OUTCOME fuzz $PASS was stopped after $STOP s" | tee -a $A/outcome.txt
      kill $pid 2>/dev/null; sleep 5; kill -9 $pid 2>/dev/null; break
    fi
  done
  wait $pid 2>/dev/null
  rm -rf "$A/$PASS.xcresult"
  if [ "$N" = "1" ] && [ -d /tmp/journeys ]; then cp -R /tmp/journeys/. $A/captures/; fi
  echo "FUZZ $PASS end at $(( $(date +%s) - JOB_T0 ))s" | tee -a $A/timing.txt
done
cp -R /tmp/fuzz/. $A/traces/ 2>/dev/null
find ~/Library/Logs/DiagnosticReports -name "$APP*.ips" -newer $A/.started -exec cp {} $A/crashes/ \; 2>/dev/null
pkill -x AuditStopsUITests-Runner 2>/dev/null
xcrun simctl shutdown "$SIM_UDID" > /dev/null 2>&1 < /dev/null & p=$!
for _ in $(seq 1 15); do kill -0 $p 2>/dev/null || break; sleep 1; done
echo "TIMING fuzz done at $(( $(date +%s) - JOB_T0 ))s" | tee -a $A/timing.txt
true
