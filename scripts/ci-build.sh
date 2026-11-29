#!/usr/bin/env bash
# Builds every app in $APPS (comma list of folders) in $MODE (compile | snapshots | screens | testflight).
# Runs on the macOS runner from .github/workflows/ios.yml. One app failing does not stop
# the others; the step fails at the end if any did.
set -uo pipefail

ROOT="$(pwd)"
mkdir -p "$ROOT/logs"
FAILED=()

# Print the compiler's errors as GitHub annotations, so `gh run view --log-failed` shows them.
annotate() {
  grep -E "(error|fatal error): " "$1" | sed -E 's#^/Users/runner/work/[^/]+/[^/]+/##' | sort -u | head -60 | while IFS= read -r line; do
    echo "::error::$line"
  done
}

IFS=',' read -ra LIST <<< "$APPS"
for raw in "${LIST[@]}"; do
  app="$(echo "$raw" | xargs)"
  [ -n "$app" ] || continue
  echo "::group::$app ($MODE)"
  if [ ! -f "$ROOT/$app/app.env" ]; then
    echo "::error::$app/app.env is missing"
    FAILED+=("$app"); echo "::endgroup::"; continue
  fi
  (
    set -e
    cd "$ROOT/$app"
    # shellcheck disable=SC1091
    source ./app.env
    PROJECT_DIR="${PROJECT_DIR:-.}"
    if [ -f ./prebuild.sh ]; then bash ./prebuild.sh; fi
    cd "$PROJECT_DIR"
    xcodegen generate --quiet
    # Optional per-app step that edits the generated files (Workout bakes its sync links).
    if [ -f "$ROOT/$app/postgen.sh" ]; then bash "$ROOT/$app/postgen.sh"; fi
    LOG="$ROOT/logs/$app-$MODE.log"

    if [ "$MODE" = "compile" ]; then
      if ! xcodebuild -project "$SCHEME.xcodeproj" -scheme "$SCHEME" -configuration Debug \
            -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
            CODE_SIGNING_ALLOWED=NO build > "$LOG" 2>&1; then
        annotate "$LOG"
        tail -40 "$LOG"
        exit 1
      fi
      echo "$app compiles."
      exit 0
    fi

    if [ "$MODE" = "snapshots" ]; then
      if [ "${SNAPSHOTS:-0}" != "1" ]; then echo "$app has no snapshots."; exit 0; fi
      SIM=$(xcrun simctl list devices available | grep -oE 'iPhone [0-9]+ Pro \(' | sed 's/ ($//' | sort -V | tail -1)
      [ -n "$SIM" ] || SIM=$(xcrun simctl list devices available | grep -oE 'iPhone [^(]+\(' | sed 's/ ($//' | head -1)
      echo "Simulator: $SIM"
      OUT="$ROOT/logs/snapshots/$app"
      mkdir -p "$OUT"
      if ! TEST_RUNNER_SNAPSHOT_DIR="$OUT" xcodebuild -project "$SCHEME.xcodeproj" -scheme "$SCHEME" \
            -destination "platform=iOS Simulator,name=$SIM" CODE_SIGNING_ALLOWED=NO test > "$LOG" 2>&1; then
        annotate "$LOG"
        tail -60 "$LOG"
        exit 1
      fi
      ls -la "$OUT"
      exit 0
    fi

    if [ "$MODE" = "screens" ]; then
      # The app on the newest iPhone Pro simulator: launch, wait, screenshot. The PNG goes to
      # logs/screens and, because the account's artifact quota can be full, also into this log
      # as base64 between SCREEN-BEGIN/SCREEN-END markers (scripts/screens-from-log.mjs).
      SIM=$(xcrun simctl list devices available | grep -oE 'iPhone [0-9]+ Pro \(' | sed 's/ ($//' | sort -V | tail -1)
      UDID=$(xcrun simctl list devices available | grep -E "^ +$SIM \(" | head -1 | grep -oE '[0-9A-F]{8}-[0-9A-F-]{27}')
      echo "Simulator: $SIM $UDID"
      DD="$ROOT/build/dd-$app"
      if ! xcodebuild -project "$SCHEME.xcodeproj" -scheme "$SCHEME" -configuration Debug \
            -sdk iphonesimulator -destination "id=$UDID" -derivedDataPath "$DD" \
            CODE_SIGNING_ALLOWED=NO build > "$LOG" 2>&1; then
        annotate "$LOG"
        tail -40 "$LOG"
        exit 1
      fi
      APP_PATH=$(find "$DD/Build/Products" -maxdepth 2 -name "*.app" -path "*iphonesimulator*" | head -1)
      BID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP_PATH/Info.plist")
      xcrun simctl boot "$UDID" 2>/dev/null || true
      xcrun simctl bootstatus "$UDID" -b > /dev/null
      xcrun simctl status_bar "$UDID" override --time 9:41 --batteryState charged --batteryLevel 100 \
        --cellularMode active --cellularBars 4 --wifiBars 3 || true
      xcrun simctl install "$UDID" "$APP_PATH"
      # Permissions a screenshot would otherwise stop at, for example SCREEN_GRANT=location.
      if [ -n "${SCREEN_GRANT:-}" ]; then xcrun simctl privacy "$UDID" grant "$SCREEN_GRANT" "$BID" || true; fi
      OUT="$ROOT/logs/screens"
      mkdir -p "$OUT"
      shot() {
        xcrun simctl io "$UDID" screenshot "$OUT/$1.png" > /dev/null
        sips -s format jpeg -s formatOptions 70 -Z 1100 "$OUT/$1.png" --out "$OUT/$1.jpg" > /dev/null
        echo "SCREEN-BEGIN $1"
        base64 -i "$OUT/$1.jpg" | fold -w 120
        echo "SCREEN-END $1"
      }
      if [ -n "${SCREEN_LAUNCHES:-}" ]; then
        # One screenshot per named launch, "name:launch arguments;..." from app.env (Focus: the
        # search field, a blocked search, Google results, YouTube results). Dark only.
        xcrun simctl ui "$UDID" appearance dark || true
        IFS=';' read -ra LAUNCHES <<< "$SCREEN_LAUNCHES"
        for spec in "${LAUNCHES[@]}"; do
          name="${spec%%:*}"
          args="${spec#*:}"
          # A leading @lat,lon puts the simulator there for this launch.
          if [ "${args:0:1}" = "@" ]; then
            loc="${args%% *}"
            args="${args#"$loc"}"
            xcrun simctl location "$UDID" set "${loc#@}" || true
          fi
          # shellcheck disable=SC2086
          xcrun simctl launch "$UDID" "$BID" $args > /dev/null
          sleep "${SCREEN_WAIT:-20}"
          shot "$app-$name"
          xcrun simctl terminate "$UDID" "$BID" || true
        done
      else
        for scheme in light dark; do
          xcrun simctl ui "$UDID" appearance "$scheme" || true
          xcrun simctl launch "$UDID" "$BID" > /dev/null
          sleep "${SCREEN_WAIT:-20}"
          shot "$app-$scheme"
          xcrun simctl terminate "$UDID" "$BID" || true
        done
      fi
      if [ -n "${SCREEN_VIDEO:-}" ]; then
        # Proof a video plays inside the app (Workout v34): one launch straight into the player.
        xcrun simctl ui "$UDID" appearance dark || true
        xcrun simctl launch "$UDID" "$BID" -moveVideoCheck || true
        sleep "${SCREEN_WAIT:-20}"
        shot "$app-video"
        xcrun simctl terminate "$UDID" "$BID" || true
        # A launch that never reached the screen left a crash report: print its reason.
        CRASH=$(ls -t "$HOME/Library/Logs/DiagnosticReports/" 2>/dev/null | grep -i "$SCHEME" | head -1)
        if [ -n "$CRASH" ]; then
          echo "Crash report: $CRASH"
          head -c 6000 "$HOME/Library/Logs/DiagnosticReports/$CRASH"; echo
        fi
        xcrun simctl spawn "$UDID" log show --last 2m --style compact           --predicate "process == \"$SCHEME\" AND (messageType == error OR messageType == fault)" 2>/dev/null | tail -40 || true
      fi
      if [ -n "${SCREEN_DB:-}" ]; then
        # Proof the baked sync works: count the rows the launch sync pulled into the app's database.
        DATA=$(xcrun simctl get_app_container "$UDID" "$BID" data)
        DB=$(find "$DATA" -name "$SCREEN_DB" | head -1)
        echo "Database: ${DB:-not found}"
        if [ -n "$DB" ]; then
          for t in $(sqlite3 "$DB" ".tables"); do echo "  $t: $(sqlite3 "$DB" "select count(*) from $t")"; done
        fi
      fi
      xcrun simctl uninstall "$UDID" "$BID" || true
      exit 0
    fi

    # testflight: profiles from App Store Connect, signed archive, upload.
    for id in $BUNDLE_IDS; do
      app-store-connect fetch-signing-files "$id" --type IOS_APP_STORE --create
    done
    keychain add-certificates
    xcode-project use-profiles --project "$SCHEME.xcodeproj"
    if ! xcode-project build-ipa --project "$SCHEME.xcodeproj" --scheme "$SCHEME" \
          --archive-xcargs "CURRENT_PROJECT_VERSION=$BUILD_NUMBER" > "$LOG" 2>&1; then
      annotate "$LOG"
      tail -60 "$LOG"
      exit 1
    fi
    IPA=$(ls build/ios/ipa/*.ipa | head -1)
    echo "Uploading $IPA as build $BUILD_NUMBER"
    app-store-connect publish --path "$IPA"
  ) || FAILED+=("$app")
  echo "::endgroup::"
done

if [ ${#FAILED[@]} -gt 0 ]; then
  echo "::error::Failed: ${FAILED[*]}"
  exit 1
fi
echo "All done: $APPS ($MODE)"
