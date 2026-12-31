#!/usr/bin/env bash
# Headless Host + Settings in two processes. This test uses local build inputs
# only and never launches an input source, a panel or the installed Settings.
set -euo pipefail
if (( $# )); then echo "usage: $0" >&2; exit 2; fi
cd -P "$(dirname "${BASH_SOURCE[0]}")/.."
source tests/test_runner.sh
umask 077
[[ ! -L build ]] || { echo "refusing symlinked build directory" >&2; exit 1; }
mkdir -p build
# Foundation aliases /private/tmp to /tmp, which fails the Host's canonical
# path check. Keep an owner-only fixture with a short, non-aliased socket path.
scratch="$(mktemp -d "$PWD/build/zp.XXXXXX")"
readonly scratch
cleanup() {
  local status=$?
  trap - EXIT INT TERM HUP
  if [[ "${scratch%/*}" != "$PWD/build" || ! "${scratch##*/}" =~ ^zp\.[[:alnum:]]{6}$ ||
    ! -d "$scratch" || -L "$scratch" || ! -O "$scratch" ]] ||
    ! find -P "$scratch" -type d -exec chmod u+w {} + ||
    ! /bin/rm -r -- "$scratch" </dev/null; then
    echo "latency probe cleanup failed" >&2
    status=1
  fi
  exit "$status"
}
trap cleanup EXIT
socket="$scratch/ZP/State/settings-transaction.sock"
if (( $(printf '%s' "$socket" | wc -c) >= 104 )); then
  echo "latency probe needs a shorter checkout path for AF_UNIX" >&2
  exit 1
fi
export TMPDIR="$scratch/tmp/"
app="$scratch/ZP.app/Contents"
probe="$app/MacOS/ZP"
mkdir -p "$app/MacOS" "$app/Resources" "$scratch/modules" "$scratch/Library/Application Support" "$scratch/logs" "$TMPDIR"
for file in lib/librime.1.dylib lib/rime-plugins/librime-{lua,octagram,smart-english,predict}.dylib \
  data/plum/{linnet.smart.db,wanxiang-lts-zh-hans.gram} librime/dist/include/rime_api_stdbool.h; do
  [[ -s "$file" ]] || { echo "missing latency probe input: $file" >&2; exit 1; }
done

# Keep the actual product metadata accessors, replacing only the CLI entry.
# Compile the probe in the same source file as the fileprivate IPC dispatcher.
sed '/^@main$/d' sources/Main.swift > "$scratch/AppMetadata.swift"
cat sources/SquirrelApplicationRuntime.swift tests/LiveAppearanceLatencyProbe.swift > "$scratch/HostProbe.swift"
cat sources/Squirrel-Bridging-Header.h sources/LinnetSettings/Settings-Bridging-Header.h > "$scratch/Bridge.h"
host=()
for file in sources/*.swift; do
  case "$file" in
    sources/Main.swift|sources/SquirrelApplicationRuntime.swift|sources/ZIMEInstallTransaction.swift) continue ;;
  esac
  host+=("$file")
done
settings=(
  sources/LinnetSettings/{SettingsContract,PersonalDataStore,PersonalDataValidation}.swift
  sources/LinnetSettings/{LinnetSettingsDocument,LinnetSettingsDocumentStore,LinnetSettingsProjectionRenderer}.swift
  sources/LinnetSettings/{LinnetPortableJSONBudget,LinnetBackupStore,LinnetBackupStoreSupport}.swift
  sources/LinnetSettings/{HallelujahSubstitutionImporter,RimeUserDataBridge}.swift
  sources/LinnetSettings/{LinnetSettingsTransactionIPC,LinnetSettingsMutationLease,SettingsRuntimeReachability}.swift
  sources/LinnetSettings/{SettingsDataCoordinator,SettingsDataCoordinatorMutation,SettingsDataCoordinatorRuntime}.swift
  sources/LinnetSettings/{ZIMETranslationSettingsModel,LinnetSettingsUpdateChecker,LinnetStableRowTextBinding}.swift
  sources/LinnetSettings/{SettingsSessionState,SettingsPresentationStatus,SettingsMain,SettingsModelPresentation}.swift
)
linnet_test_run 420 xcrun swiftc -swift-version 5 -enable-bare-slash-regex -O -whole-module-optimization -num-threads 2 \
  -parse-as-library -warnings-as-errors -target "$(uname -m)-apple-macosx13.0" -sdk "$(xcrun --show-sdk-path)" \
  -module-cache-path "$scratch/modules" -import-objc-header "$scratch/Bridge.h" -I librime/dist/include \
  "${host[@]}" "${settings[@]}" "$scratch/AppMetadata.swift" "$scratch/HostProbe.swift" \
  tests/fixtures/SettingsRegistryFixture.swift lib/librime.1.dylib lib/rime-plugins/librime-*.dylib \
  -framework AppKit -framework InputMethodKit -framework SwiftUI -o "$probe"

cp data/squirrel.yaml "$app/Resources/"
info="$app/Info.plist"
plutil -create xml1 "$info"
plutil -insert CFBundleExecutable -string ZP "$info"
plutil -insert CFBundleIdentifier -string "io.zime.probe.${scratch##*.}" "$info"
plutil -insert CFBundleDisplayName -string ZP "$info"
plutil -insert CFBundlePackageType -string APPL "$info"
plutil -insert CFBundleShortVersionString -string 1.0.0 "$info"
plutil -insert CFBundleVersion -string 1 "$info"
plutil -insert InputMethodConnectionName -string ZIMELatencyFixture "$info"

revision="$(git rev-parse --verify HEAD 2>/dev/null || echo unknown)"
state="$(git --no-optional-locks status --porcelain --untracked-files=normal 2>/dev/null || echo unknown)"
if [[ "$state" != unknown ]]; then
  if [[ -n "$state" ]]; then state=dirty; else state=clean; fi
fi
echo "ZIME latency: macOS $(sw_vers -productVersion), $(uname -m), revision=$revision worktree=$state"
echo "Headless Rime + candidate snapshot + SettingsModel + AF_UNIX + Host activation. No IMK, window drawing or screen timing."
export HOME="$scratch" CFFIXED_USER_HOME="$scratch" RIME_LOG_DIR="$scratch/logs"
export DYLD_LIBRARY_PATH="$PWD/lib:$PWD/lib/rime-plugins"
linnet_test_run 300 "$probe"
