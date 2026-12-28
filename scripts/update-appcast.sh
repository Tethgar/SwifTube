#!/bin/bash
# Regenerates appcast.xml at the repository root from a release DMG.
#
# Usage:
#   scripts/update-appcast.sh <SwifTube-X.Y.Z.dmg> [tag] [release-notes.html]
#
# The DMG is published as an asset of the GitHub release named <tag>
# (defaults to vX.Y.Z). The archive is signed with the EdDSA private key
# stored in the login Keychain by Sparkle's generate_keys tool. Set
# ALLOW_UNSIGNED=1 only to bootstrap an appcast from a build that predates
# the Sparkle signing key.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SPARKLE_BIN="${SPARKLE_BIN:-$ROOT/build/SourcePackages/artifacts/sparkle/Sparkle/bin}"
GENERATE_APPCAST="$SPARKLE_BIN/generate_appcast"
APPCAST="$ROOT/appcast.xml"
REPO="Tethgar/SwifTube"

usage() {
    echo "Usage: $0 <SwifTube-X.Y.Z.dmg> [tag] [release-notes.html]" >&2
    exit 64
}

[[ $# -ge 1 ]] || usage
DMG_PATH="$1"
[[ -f "$DMG_PATH" ]] || { echo "error: DMG not found: $DMG_PATH" >&2; exit 66; }
[[ -x "$GENERATE_APPCAST" ]] || {
    echo "error: Sparkle tools not found at $SPARKLE_BIN" >&2
    echo "Run: xcodebuild -project SwifTube.xcodeproj -scheme SwifTube -resolvePackageDependencies -derivedDataPath build" >&2
    exit 69
}

DMG_NAME="$(basename "$DMG_PATH")"
if [[ "$DMG_NAME" =~ ^SwifTube-(.+)\.dmg$ ]]; then
    VERSION="${BASH_REMATCH[1]}"
else
    echo "error: DMG name must look like SwifTube-<version>.dmg" >&2
    exit 65
fi

TAG="${2:-v$VERSION}"
NOTES_PATH="${3:-}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/swiftube-appcast.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

cp "$DMG_PATH" "$WORK/$DMG_NAME"
OUTPUT="$WORK/appcast.xml"
GENERATE_ARGS=(
    --maximum-versions 1
    --maximum-deltas 0
    --download-url-prefix "https://github.com/$REPO/releases/download/$TAG/"
    -o "$OUTPUT"
)
if [[ -n "$NOTES_PATH" ]]; then
    [[ -f "$NOTES_PATH" ]] || { echo "error: release notes not found: $NOTES_PATH" >&2; exit 66; }
    NOTES_EXT="$(printf '%s' "${NOTES_PATH##*.}" | tr '[:upper:]' '[:lower:]')"
    case "$NOTES_EXT" in
        html|md|txt) ;;
        *) echo "error: release notes must be .html, .md, or .txt: $NOTES_PATH" >&2; exit 65 ;;
    esac
    cp "$NOTES_PATH" "$WORK/${DMG_NAME%.dmg}.$NOTES_EXT"
    GENERATE_ARGS+=(--embed-release-notes)
fi

"$GENERATE_APPCAST" "${GENERATE_ARGS[@]}" "$WORK"

# Generate in the temp directory first so a failed or unsigned run never
# replaces the committed feed.
if ! grep -q 'sparkle:edSignature=' "$OUTPUT"; then
    if [[ "${ALLOW_UNSIGNED:-0}" == "1" ]]; then
        echo "warning: appcast.xml has no EdDSA signature (ALLOW_UNSIGNED=1; bootstrap only)" >&2
    else
        echo "error: appcast.xml was generated without an EdDSA signature." >&2
        echo "The DMG's app must contain the SUPublicEDKey matching the private key in your login Keychain." >&2
        exit 1
    fi
fi

mv "$OUTPUT" "$APPCAST"
echo "Wrote $APPCAST for $DMG_NAME (tag $TAG)."
echo "Upload $DMG_NAME to the GitHub release, then commit appcast.xml."
