#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="Loft"
BIN_NAME="LoftApp"
INSTALL_DIR="${LOFT_INSTALL_DIR:-/Applications}"
SIGN_IDENTITY="${LOFT_SIGN_IDENTITY:-}"
SKIP_TESTS=false
LAUNCH_APP=true

if [ -z "${DEVELOPER_DIR:-}" ] && [ -d "/Applications/Xcode.app/Contents/Developer" ]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

usage() {
  cat <<'EOF'
Usage: ./scripts/install.sh [options]

Test, build, strip, sign, stage a verified Loft.app copy, request a normal quit
of the target app, then atomically install via renamex_np and relaunch.
Never force-quits and never silently falls back to ad-hoc signing.

Options:
  --sign <identity> Required signing identity (or set LOFT_SIGN_IDENTITY)
  --skip-tests      Skip L1/L3 tests before building
  --no-launch       Install without launching Loft.app afterward
  --dest <dir>      Target applications directory (default: /Applications)
  -h, --help        Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --sign)
      if [[ $# -lt 2 || -z "${2:-}" ]]; then
        echo "Error: --sign requires a codesigning identity" >&2
        exit 1
      fi
      SIGN_IDENTITY="$2"
      shift 2
      ;;
    --skip-tests)
      SKIP_TESTS=true
      shift
      ;;
    --no-launch)
      LAUNCH_APP=false
      shift
      ;;
    --dest)
      if [[ $# -lt 2 || -z "${2:-}" ]]; then
        echo "Error: --dest requires a directory path" >&2
        exit 1
      fi
      INSTALL_DIR="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ -z "$SIGN_IDENTITY" || "$SIGN_IDENTITY" == "-" ]]; then
  echo "Error: pass a valid --sign <identity> or set LOFT_SIGN_IDENTITY (ad-hoc '-' is forbidden)." >&2
  exit 1
fi

mkdir -p "$INSTALL_DIR"
INSTALL_DIR="$(cd "$INSTALL_DIR" && pwd -P)"
INSTALL_APP="${INSTALL_DIR%/}/${APP_NAME}.app"
cd "$ROOT_DIR"

if [[ "$INSTALL_DIR" -ef "$ROOT_DIR/build/release" || -L "$INSTALL_APP" ]]; then
  echo "Error: refuse to install over the build output or a symlink: $INSTALL_APP" >&2
  exit 1
fi
if [[ -e "$INSTALL_APP" && ! -x "$INSTALL_APP/Contents/MacOS/$BIN_NAME" ]]; then
  echo "Error: target is not a Loft application: $INSTALL_APP" >&2
  exit 1
fi

if [[ "$SKIP_TESTS" == false ]]; then
  echo "==> Running Loft tests..."
  swift test --filter LoftCoreTests
  swift test --filter LoftIntegrationTests
fi

echo "==> Building release binaries..."
swift build -c release --arch arm64 --product LoftApp \
  -Xswiftc -Osize -Xswiftc -gnone -Xswiftc -cross-module-optimization \
  -Xcc -Oz \
  -Xlinker -dead_strip -Xlinker -exported_symbol -Xlinker _main
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
TMP_B1="$(mktemp -d /tmp/loft-install-XXXXXX)"
STAGING_DIR=""
cleanup() {
  rm -rf "$TMP_B1"
  if [[ -n "$STAGING_DIR" && ! -f "$STAGING_DIR/.swapped" ]]; then
    rm -rf "$STAGING_DIR"
  fi
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

cp "$BIN_DIR/LoftApp" "$TMP_B1/LoftApp"
xcrun clang -arch arm64 -Oz -mmacosx-version-min=14.0 -Wl,-dead_strip \
  -o "$TMP_B1/loft" "$ROOT_DIR/scripts/loft-shim.c"
strip "$TMP_B1/LoftApp" "$TMP_B1/loft"
bash "$ROOT_DIR/scripts/build.sh" --prebuilt-dir "$TMP_B1" --sign "$SIGN_IDENTITY"

echo "==> Staging $INSTALL_APP..."
STAGING_DIR="$(mktemp -d "$INSTALL_DIR/.${APP_NAME}.staging.XXXXXXXX")"
STAGED_APP="$STAGING_DIR/${APP_NAME}.app"
ditto "$ROOT_DIR/build/release/${APP_NAME}.app" "$STAGED_APP"
codesign --verify --deep --strict "$STAGED_APP"

swift - "$STAGED_APP" "$INSTALL_APP" "$BIN_NAME" "$STAGING_DIR/.swapped" "$LAUNCH_APP" <<'SWIFT'
import AppKit
import Darwin

let staged = CommandLine.arguments[1]
let target = CommandLine.arguments[2]
let binName = CommandLine.arguments[3]
let swappedMarker = CommandLine.arguments[4]
let shouldLaunch = CommandLine.arguments[5] == "true"
let targetURL = URL(fileURLWithPath: target).resolvingSymlinksInPath()

func runningTargets() -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter {
        !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == targetURL.path
    }
}

let running = runningTargets()
if !running.isEmpty {
    print("==> Requesting running Loft.app to terminate cleanly...")
    let deadline = ProcessInfo.processInfo.systemUptime + 8
    for app in running { _ = app.terminate() }
    while running.contains(where: { !$0.isTerminated }) && ProcessInfo.processInfo.systemUptime < deadline {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    }
}
guard running.allSatisfy({ $0.isTerminated }), runningTargets().isEmpty else {
    fputs("Install aborted: quit Loft manually and retry.\n", stderr)
    exit(1)
}

let executable = target + "/Contents/MacOS/" + binName
var info = stat()
let exists = lstat(target, &info) == 0
guard exists ? ((info.st_mode & S_IFMT) == S_IFDIR && lstat(executable, &info) == 0 &&
                (info.st_mode & S_IFMT) == S_IFREG && access(executable, X_OK) == 0) : errno == ENOENT else {
    fputs("Install aborted: target path changed or is not a Loft bundle.\n", stderr)
    exit(1)
}
if exists {
    guard FileManager.default.createFile(atPath: swappedMarker, contents: Data()) else {
        fputs("Install aborted: unable to create rollback marker.\n", stderr)
        exit(1)
    }
}
let flags = UInt32(exists ? RENAME_SWAP : RENAME_EXCL)
guard renamex_np(staged, target, flags) == 0 else {
    try? FileManager.default.removeItem(atPath: swappedMarker)
    perror("Install failed without modifying target")
    exit(1)
}
if shouldLaunch {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    proc.arguments = [target]
    var launchOK = false
    do {
        try proc.run()
        proc.waitUntilExit()
        launchOK = (proc.terminationStatus == 0)
    } catch {
        launchOK = false
    }
    if !launchOK {
        if exists, renamex_np(staged, target, UInt32(RENAME_SWAP)) == 0 {
            try? FileManager.default.removeItem(atPath: swappedMarker)
            fputs("Launch failed; rolled back previous Loft.app.\n", stderr)
        } else if exists {
            fputs(
                "Launch failed and automatic rollback failed; previous Loft.app preserved at \(staged)\n",
                stderr
            )
        } else {
            fputs("Launch failed after initial install at \(target)\n", stderr)
        }
        exit(1)
    }
}
if exists {
    try? FileManager.default.removeItem(atPath: swappedMarker)
}
SWIFT

echo "==> Installed: $INSTALL_APP"
