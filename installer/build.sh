#!/usr/bin/env bash
# Builds the Windows setup .exe on Linux (needs the "nsis" package: apt-get install nsis).
#
#   installer/build.sh release OUTDIR   normal build. The test switch is NOT in it.
#   installer/build.sh test OUTDIR      TEST build. Has the test-only "blocking OFF" switch.
#
# The repo files are never changed: the test build edits a copy in a temp folder.
set -euo pipefail

MODE="${1:?usage: build.sh release|test OUTDIR}"
OUT="${2:?usage: build.sh release|test OUTDIR}"
VERSION="${VERSION:-1.0.0}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

cp "$ROOT/FocusGuard.ps1" "$ROOT/FocusGuard.bat" "$ROOT/blocklist.txt" "$ROOT/README.txt" "$STAGE/"
[ -f "$ROOT/FocusGuard.sig" ] && cp "$ROOT/FocusGuard.sig" "$STAGE/" || true
mkdir -p "$OUT"

case "$MODE" in
  release)
    makensis -V1 -DVERSION="$VERSION" -DOUTDIR="$OUT" -DSRC="$STAGE" "$ROOT/installer/FocusGuard.nsi"
    ;;
  test)
    # The line ends with CRLF, so the match includes the \r.
    sed -i 's/^\$script:TestBuild  = \$false\r$/$script:TestBuild  = $true\r/' "$STAGE/FocusGuard.ps1"
    if ! grep -q '^\$script:TestBuild  = \$true' "$STAGE/FocusGuard.ps1"; then
      echo "ERROR: test switch line not found in FocusGuard.ps1; nothing built." >&2
      exit 1
    fi
    makensis -V1 -DVERSION="$VERSION" -DOUTDIR="$OUT" -DSRC="$STAGE" -DTESTBUILD=1 "$ROOT/installer/FocusGuard.nsi"
    ;;
  *)
    echo "ERROR: mode must be release or test" >&2
    exit 1
    ;;
esac
echo "built $MODE installer in $OUT"
