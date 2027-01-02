#!/bin/bash
# One step of an automatic run on a cloud Mac: job.sh setup|fetch|build|sim|test|ipa
# Everything the caller needs to judge the run is left in $OUT: "step" (the last one begun), "done"
# (the ones finished), errors.txt (compile errors), and per set of tests N.exit, N.summary.json,
# N.tests.json and N.xcresult.
set -euo pipefail
OUT=${CI_OUT:-$RUNNER_TEMP/out}; mkdir -p "$OUT"
echo "$1" > "$OUT/step"
[ ! -f "$OUT/env" ] || . "$OUT/env"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
XCB="-workspace BitChord.xcworkspace -scheme BitChord -skipPackagePluginValidation -skipMacroValidation
  -packageDependencySCMToRegistryTransformation none -derivedDataPath .derived-ci
  -clonedSourcePackagesDirPath .spm COMPILER_INDEX_STORE_ENABLE=NO"

# Errors in our code, as opposed to a machine that gave up.
keep_errors() {
  sed "s#$PWD/##g" "$OUT/build.log" | grep -E '^[^ ]+:[0-9]+:[0-9]+: (fatal )?error: |^Undefined symbol|^ld: ' | sort -u | head -40 > "$OUT/errors.txt" || true
  cat "$OUT/errors.txt"
}

own_registry() {
  # One runner's package registry serves archives without submodules; an empty one of our own wins.
  CONF="$HOME/Library/org.swift.swiftpm/configuration"; mkdir -p "$CONF"
  echo '{"authentication":{},"registries":{},"version":1}' > "$CONF/registries.json"
}

case "$1" in
setup)
  # Xcode 27.0, which releases are built with, or else the newest 27.
  PICK=""; NEWEST=""
  for app in /Applications/Xcode*.app; do
    [ -d "$app" ] && [ ! -L "$app" ] || continue
    v=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
    case "$v" in
      27.0|27.0.*) PICK=$app ;;
      27.*) NEWEST=$(printf '%s\n%s\n' "$NEWEST" "$v $app" | sort -V | tail -1) ;;
    esac
  done
  PICK=${PICK:-${NEWEST#* }}
  [ -n "$PICK" ] || { echo "no Xcode 27 here"; exit 1; }
  echo "export DEVELOPER_DIR='$PICK/Contents/Developer'" >> "$OUT/env"
  export DEVELOPER_DIR="$PICK/Contents/Developer"
  xcodebuild -version | tee "$OUT/xcode.txt"; sysctl -n hw.ncpu hw.memsize
  command -v xcbeautify > /dev/null || brew install --quiet xcbeautify ;;

fetch)
  own_registry
  for try in 1 2 3; do
    # shellcheck disable=SC2086 # XCB is a list of flags
    if xcodebuild -resolvePackageDependencies $XCB; then try=ok; break; fi
    rm -rf .derived-ci .spm ~/Library/Caches/org.swift.swiftpm; sleep 10
  done
  [ "$try" = ok ] ;;

build)
  # shellcheck disable=SC2086
  xcodebuild build-for-testing $XCB -destination "generic/platform=iOS Simulator" \
    -jobs "$(sysctl -n hw.ncpu)" ARCHS=arm64 ONLY_ACTIVE_ARCH=NO 2>&1 \
    | tee "$OUT/build.log" | xcbeautify --quiet --is-ci || { keep_errors; exit 1; }
  rm "$OUT/build.log" ;;

sim)
  # The audio output comes first: a simulator that started without one never plays.
  if ! system_profiler SPAudioDataType | grep -q "Default Output Device: Yes"; then
    brew install --quiet blackhole-2ch switchaudio-osx
    sudo killall coreaudiod || true
    sleep 3
    SwitchAudioSource -t output -s "BlackHole 2ch"
  fi
  # 27.2 where it is installed: simulators on 27.0 can hang (actions/runner-images#15374).
  RUNTIMES=$(xcrun simctl list runtimes available | grep -oE 'com\.apple\.CoreSimulator\.SimRuntime\.iOS-27-[0-9]+' | sort -Vu)
  RUNTIME=$(grep -x '.*iOS-27-2' <<< "$RUNTIMES" || tail -1 <<< "$RUNTIMES")
  UDID=$(xcrun simctl create "iPhone 16" com.apple.CoreSimulator.SimDeviceType.iPhone-16 "$RUNTIME")
  echo "export SIM_UDID=$UDID" >> "$OUT/env"
  xcrun simctl boot "$UDID"
  xcrun simctl bootstatus "$UDID" -b > /dev/null
  # A new simulator can swamp the machine for 20 minutes, and tests started in that time hang
  # (actions/runner-images#15553).
  for _ in $(seq 75); do
    LOAD=$(sysctl -n vm.loadavg | awk '{print int($2)}')
    [ "$LOAD" -ge 15 ] || break
    sleep 20
  done
  echo "load $LOAD after ${SECONDS}s" ;;

test)
  xcrun simctl bootstatus "$SIM_UDID" -b > /dev/null
  XCTESTRUN=$(find .derived-ci/Build/Products -maxdepth 1 -name 'BitChord_BitChord_*.xctestrun' | head -1)
  BAD=0; N=0
  IFS=';' read -ra SETS <<< "$SELECT"
  for SET in "${SETS[@]}"; do
    N=$((N + 1)); CODE=0
    # A test may take 60 s, 180 s at most. xcodebuild waits 30 s for a busy simulator unless told otherwise.
    # shellcheck disable=SC2086
    xcodebuild test-without-building -xctestrun "$XCTESTRUN" $SET $ITERATIONS \
      -destination "id=$SIM_UDID" -destination-timeout 300 -resultBundlePath "$OUT/$N.xcresult" \
      -test-timeouts-enabled YES -default-test-execution-time-allowance 60 \
      -maximum-test-execution-time-allowance 180 -collect-test-diagnostics never \
      | xcbeautify --is-ci || CODE=$?
    xcrun xcresulttool get test-results summary --path "$OUT/$N.xcresult" > "$OUT/$N.summary.json" || CODE=99
    xcrun xcresulttool get test-results tests --path "$OUT/$N.xcresult" > "$OUT/$N.tests.json" || CODE=99
    TOTAL=$(jq -r '.totalTestCount // 0' "$OUT/$N.summary.json" || echo 0)
    echo "$CODE" > "$OUT/$N.exit"
    echo "set $N: $TOTAL tests, exit $CODE"
    # Nothing ran is not a pass.
    if [ "$CODE" != 0 ] || [ "${TOTAL:-0}" = 0 ]; then BAD=1; fi
  done
  [ "$BAD" = 0 ] ;;

ipa)
  own_registry
  JOBS=$(sysctl -n hw.ncpu) scripts/make-ipa.sh 2>&1 | tee "$OUT/build.log" || { keep_errors; exit 1; }
  rm "$OUT/build.log"
  mkdir -p "$OUT/app"; mv build/*.ipa "$OUT/app/"
  cp -R .derived-release/Build/Products/Release-iphoneos/*.dSYM "$OUT/app/"
  # Locked with a key made for this one run, so the upload is of no use to anyone else.
  openssl rand -hex 32 > "$RUNNER_TEMP/pass"
  tar -C "$OUT/app" -czf - . | openssl enc -aes-256-cbc -pbkdf2 -salt -pass "file:$RUNNER_TEMP/pass" -out "$OUT/app.enc"
  openssl pkeyutl -encrypt -pubin -inkey .ci/key.pub -in "$RUNNER_TEMP/pass" -out "$OUT/app.key"
  rm -rf "$OUT/app" "$RUNNER_TEMP/pass" ;;

*) echo "unknown step $1"; exit 2 ;;
esac
echo "$1" >> "$OUT/done"
