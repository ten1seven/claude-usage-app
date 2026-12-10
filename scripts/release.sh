#!/usr/bin/env bash
#
# Claude Usage release pipeline, adapted from Nordic Conditions'.
#
#   preflight (clean, on main, up to date with GitHub) → version bump → build (universal) → Developer ID sign → zip → notarize → staple
#   → re-zip → verify (Gatekeeper) → Sparkle-sign
#
# It does NOT touch docs/appcast.xml, the git tag or the GitHub release: those need release notes.
# The summary at the end prints the appcast values and the remaining steps.
#
# Usage:
#   scripts/release.sh 1.0.1        # full release build
#   scripts/release.sh --dry-run    # build, sign and zip the current version: no notarizing, no git writes
#
set -euo pipefail
cd "$(dirname "$0")/.."

# ---------------------------------------------------------------- config
readonly NOTARY_PROFILE="notarytool-profile"
readonly SPARKLE_ACCOUNT="claude-usage"   # keychain account holding this app's EdDSA key
readonly SPEC="project.yml"
readonly DERIVED="build/DerivedData"
readonly APP="build/release/ClaudeUsage.app"
# One file name for every release, so the site can link to releases/latest/download/<name>.
readonly ZIP="${PWD}/build/release/ClaudeUsage.zip"
readonly SPARKLE_BIN="${DERIVED}/SourcePackages/artifacts/sparkle/Sparkle/bin"
readonly LOG_DIR="build/logs"

step() { printf '\n\033[1;36m▸ %s\033[0m\n' "$*"; }
ok()   { printf '\033[0;32m  ✓ %s\033[0m\n' "$*"; }
die()  { printf '\n\033[0;31m✗ %s\033[0m\n' "$*" >&2; exit 1; }

run() {
  local name="$1"; shift
  local log="${LOG_DIR}/${name}.log"
  if ! "$@" >"$log" 2>&1; then
    printf '\n\033[0;31m  ── last 30 lines of %s ──\033[0m\n' "$log" >&2
    tail -30 "$log" >&2
    die "${name} failed. Full log: ${log}"
  fi
}

spec_value() { sed -n "s/^ *$1: \"\{0,1\}\([^\"]*\)\"\{0,1\}$/\1/p" "$SPEC" | head -1; }
current_version() { spec_value CFBundleShortVersionString; }
current_build()   { spec_value CFBundleVersion; }

# ------------------------------------------------------------------ args
VERSION=""
DRY_RUN=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY_RUN=1 ;;
    -h|--help) sed -n '2,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*)        echo "unknown flag: $arg" >&2; exit 2 ;;
    *)         VERSION="$arg" ;;
  esac
done
mkdir -p "$LOG_DIR"

if [[ $DRY_RUN -eq 1 ]]; then
  [[ -z "$VERSION" || "$VERSION" == "$(current_version)" ]] \
    || die "--dry-run builds the current version ($(current_version)) and never bumps. Drop '${VERSION}'."
  VERSION="$(current_version)"
  echo "DRY RUN: building ${VERSION}. No git writes, no notarization."
elif [[ -z "$VERSION" ]]; then
  die "No version given. Usage: scripts/release.sh 1.0.1   (current: $(current_version))"
elif [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  die "Version must look like 1.0.1 (got: ${VERSION})"
fi

# ------------------------------------------------------------- preflight
step "Preflight"
command -v xcodegen >/dev/null || die "xcodegen is required: brew install xcodegen"
IDENTITY="$(security find-identity -v -p codesigning | grep "Developer ID Application" | grep "(7G49Y875S8)" | head -1 | awk '{print $2}')"
[[ -n "$IDENTITY" ]] || die "No Developer ID Application certificate for team 7G49Y875S8 in the keychain"
ok "Developer ID certificate"

if [[ $DRY_RUN -eq 0 ]]; then
  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
    || die "notarytool profile '${NOTARY_PROFILE}' missing or rejected. Store it with:
  xcrun notarytool store-credentials \"${NOTARY_PROFILE}\" --apple-id EMAIL --team-id 7G49Y875S8"
  ok "Notary credential accepted"
  git diff --quiet && git diff --cached --quiet || die "Working tree is dirty. Commit or stash before releasing."
  ok "Working tree clean"

  # Another checkout (or session) may have released since this one last pulled. Releasing from a stale
  # main would reuse its build number and ship without its changes.
  [[ "$(git rev-parse --abbrev-ref HEAD)" == "main" ]] || die "Not on main. Release from main."
  git fetch -q origin main || die "Couldn't reach GitHub to check for newer commits."
  behind="$(git rev-list --count HEAD..origin/main)"
  [[ "$behind" -eq 0 ]] || die "GitHub's main has ${behind} commit(s) this checkout doesn't, possibly a release:
$(git log --oneline HEAD..origin/main | sed 's/^/  /')
Pull them first (git pull --rebase), then run this again."
  ok "Up to date with GitHub ($(git rev-list --count origin/main..HEAD) local commit(s) to push)"
fi

# --------------------------------------------------------- version bump
# Idempotent: re-running after a failure must not bump the build number twice.
if [[ $DRY_RUN -eq 0 ]]; then
  if [[ "$(current_version)" == "$VERSION" ]]; then
    step "Version already ${VERSION} (build $(current_build)), skipping bump"
  else
    NEXT_BUILD=$(( $(current_build) + 1 ))
    step "Bump to ${VERSION} (build ${NEXT_BUILD})"
    sed -i '' -E "s/^( *CFBundleShortVersionString: ).*/\1\"${VERSION}\"/; s/^( *CFBundleVersion: ).*/\1\"${NEXT_BUILD}\"/" "$SPEC"
    xcodegen generate >/dev/null
    git add "$SPEC" ClaudeUsage/Info.plist
    git commit -q -m "Bump version to ${VERSION} (build ${NEXT_BUILD})

Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>"
    ok "Committed $(git rev-parse --short HEAD)"
  fi
fi
readonly BUILD_NUM="$(current_build)"

# ---------------------------------------------------------- build & sign
step "Build (universal)"
xcodegen generate >/dev/null
run build xcodebuild -project ClaudeUsage.xcodeproj -scheme ClaudeUsage -configuration Release \
  -derivedDataPath "$DERIVED" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO build
rm -rf "$(dirname "$APP")"; mkdir -p "$(dirname "$APP")"
ditto "${DERIVED}/Build/Products/Release/ClaudeUsage.app" "$APP"
lipo -archs "$APP/Contents/MacOS/ClaudeUsage" | grep -q "x86_64 arm64\|arm64 x86_64" || die "The build isn't universal"
ok "Built $(lipo -archs "$APP/Contents/MacOS/ClaudeUsage")"

step "Sign with Developer ID"
# Inside-out, as Sparkle's docs describe for apps outside the sandbox: its helpers, the framework, then the
# app. Hardened runtime and a secure timestamp are required for notarization.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
SIGN=(codesign --force --options runtime --timestamp --sign "$IDENTITY")
{
  "${SIGN[@]}" "$SPARKLE/XPCServices/Installer.xpc"
  "${SIGN[@]}" --preserve-metadata=entitlements "$SPARKLE/XPCServices/Downloader.xpc"
  "${SIGN[@]}" "$SPARKLE/Autoupdate"
  "${SIGN[@]}" "$SPARKLE/Updater.app"
  "${SIGN[@]}" "$APP/Contents/Frameworks/Sparkle.framework"
  "${SIGN[@]}" "$APP"
} >"${LOG_DIR}/sign.log" 2>&1 || { tail -20 "${LOG_DIR}/sign.log" >&2; die "Signing failed"; }
run codesign-verify codesign --verify --deep --strict --verbose=2 "$APP"
ok "Signed and verified"

# COPYFILE_DISABLE + --norsrc keep AppleDouble "._" files out, which make Gatekeeper reject an embedded
# framework even when notarization passes.
zip_app() {
  rm -f "$ZIP"
  ( cd "$(dirname "$APP")" && COPYFILE_DISABLE=1 ditto -c -k --norsrc --keepParent "$(basename "$APP")" "$ZIP" )
}
step "Zip"
zip_app
ok "$(basename "$ZIP") ($(stat -f%z "$ZIP") bytes)"

# ------------------------------------------------- notarize, staple, verify
if [[ $DRY_RUN -eq 1 ]]; then
  step "DRY RUN: skipping notarize/staple/verify"
else
  step "Notarize (1–3 min)"
  status=0
  xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait >"${LOG_DIR}/notarize.log" 2>&1 || status=$?
  sed 's/^/  /' "${LOG_DIR}/notarize.log"
  if [[ $status -ne 0 ]] || ! grep -q "status: Accepted" "${LOG_DIR}/notarize.log"; then
    die "Notarization did not return Accepted. Details: xcrun notarytool log <id> --keychain-profile ${NOTARY_PROFILE}"
  fi
  ok "Notarization accepted"

  step "Staple and re-zip"
  run staple xcrun stapler staple "$APP"
  zip_app
  ok "$(basename "$ZIP") ($(stat -f%z "$ZIP") bytes)"

  step "Verify (Gatekeeper)"
  run stapler-validate xcrun stapler validate "$APP"
  spctl_out="$(spctl -a -vvv -t exec "$APP" 2>&1 || true)"
  printf '%s\n' "$spctl_out" | sed 's/^/  /'
  grep -q "accepted" <<<"$spctl_out" || die "spctl rejected the app. Do not publish."
  ok "Gatekeeper: accepted, notarized Developer ID"
fi

# -------------------------------------------------------- sparkle signature
step "Sparkle signature"
SIG_LINE="$("$SPARKLE_BIN/sign_update" --account "$SPARKLE_ACCOUNT" "$ZIP")"
ok "Signed for Sparkle"

cat <<SUMMARY

$(printf '\033[1;32m━━ Build ready ━━\033[0m')

  version   ${VERSION}  (build ${BUILD_NUM})
  zip       ${ZIP}
  appcast   ${SIG_LINE}

SUMMARY
if [[ $DRY_RUN -eq 0 ]]; then
  cat <<'NEXT'
Next:
  1. Add an <item> to docs/appcast.xml with the version, build, edSignature and length above
  2. git add docs/appcast.xml && git commit -m "Update appcast for vX.Y.Z"
  3. git tag vX.Y.Z && git push origin vX.Y.Z
  4. gh release create vX.Y.Z build/release/ClaudeUsage.zip --title "vX.Y.Z" --notes "..." --verify-tag
  5. git push origin main   (after the release exists, so the appcast never points at a missing zip)
NEXT
fi
