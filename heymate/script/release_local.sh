#!/usr/bin/env bash
# Builds, signs, notarizes and publishes a HeyMate release from this Mac.
#
# It runs the same steps and checks as .github/workflows/release.yml, but in a
# persistent clone with a warm Xcode build cache, so only changed code is
# compiled. Apple's notarization (twice: app, then DMG) is the slow part left.
#
# What gets released: the current origin/main commit, never local edits. The
# clone lives in ~/Library/Caches/HeyMateRelease, apart from the shared
# checkout and any work in progress there.
#
# One-time setup on this Mac (see heymate/docs/releasing.md):
#   1. "Developer ID Application" certificate for team 7YQZYBU8Y7 in the
#      login keychain.
#   2. Notary credentials saved under the profile name heymate-notary:
#        xcrun notarytool store-credentials heymate-notary ...
#   3. HeyMate's Sparkle EdDSA private key in the login keychain (the key the
#      app's SUPublicEDKey matches; the script checks it).
#   4. brew install create-dmg
#   5. Optional: Chrome Web Store API credentials in the keychain
#        python3 -I heymate/script/chrome_store.py setup
#      After publishing, a newer heymate/browser/extension version is then
#      uploaded and submitted for review. Without them that step is skipped.
#
# Usage:
#   heymate/script/release_local.sh              build, notarize, ask, publish
#   heymate/script/release_local.sh --yes        publish without asking
#   heymate/script/release_local.sh --no-publish stop before uploading
#   heymate/script/release_local.sh --build-only build and verify, no Apple calls
#   heymate/script/release_local.sh --build-only --ref staging
#                        build and verify origin/staging on this Mac before
#                        merging it (only main is ever published)
set -euo pipefail

REPO="UmarSiddiqui/heymate"
APP_NAME="HeyMate"
SCHEME="HeyMate"
# Changing the team changes the designated requirement and resets users'
# macOS permission grants.
HEYMATE_TEAM_ID="7YQZYBU8Y7"
NOTARY_PROFILE="${HEYMATE_NOTARY_PROFILE:-heymate-notary}"
SPARKLE_FEED_URL="https://github.com/$REPO/releases/latest/download/appcast.xml"
SPARKLE_PUBLIC_ED_KEY="Ei6V7FaIyqPSDeHkBYubrNFdTaLQWBHKiPizFIWvUmI="
CACHE="${HEYMATE_RELEASE_CACHE:-$HOME/Library/Caches/HeyMateRelease}"
SRC="$CACHE/src"
DERIVED_DATA="$CACHE/DerivedData"
WORK="$CACHE/work"

PUBLISH=ask
BUILD_ONLY=false
REF=main
NEXT_IS_REF=false
for ARG in "$@"; do
  if [ "$NEXT_IS_REF" = true ]; then REF="$ARG"; NEXT_IS_REF=false; continue; fi
  case "$ARG" in
    --yes) PUBLISH=yes ;;
    --no-publish) PUBLISH=no ;;
    --build-only) BUILD_ONLY=true; PUBLISH=no ;;
    --ref) NEXT_IS_REF=true ;;
    --ref=*) REF="${ARG#--ref=}" ;;
    -h|--help) sed -n '2,32p' "$0"; exit 0 ;;
    *) echo "Unknown option: $ARG" >&2; exit 2 ;;
  esac
done
[ "$NEXT_IS_REF" = false ] || { echo "--ref needs a branch name." >&2; exit 2; }
[[ "$REF" =~ ^[A-Za-z0-9._/-]+$ ]] || { echo "invalid --ref: $REF" >&2; exit 2; }
# Only main is ever published; any other branch is a build check.
if [ "$REF" != main ] && [ "$BUILD_ONLY" = false ]; then
  echo "--ref $REF needs --build-only: releases always come from main." >&2
  exit 2
fi

START=$SECONDS
step() { printf '\n==> [%dm%02ds] %s\n' $(((SECONDS - START) / 60)) $(((SECONDS - START) % 60)) "$*"; }
fail() { echo "error: $*" >&2; exit 1; }

mkdir -p "$CACHE"
LOCK="$CACHE/lock"
mkdir "$LOCK" 2>/dev/null || fail "another local release is running (remove $LOCK if not)."
MOUNT=""
cleanup() {
  [ -n "$MOUNT" ] && hdiutil detach "$MOUNT" >/dev/null 2>&1 || true
  rm -rf "$LOCK"
}
trap cleanup EXIT

# ── Preflight: fail in seconds, not after a build ────────────────────────────
step "Checking tools and credentials"
for TOOL in git gh xcodebuild python3 xmllint shasum; do
  command -v "$TOOL" >/dev/null || fail "$TOOL is not installed."
done
gh auth status >/dev/null 2>&1 || fail "gh is not signed in (gh auth login)."
IDENTITY=$(security find-identity -v -p codesigning \
  | awk -v team="($HEYMATE_TEAM_ID)" '/Developer ID Application:/ && index($0, team) && !found { print $2; found = 1 }')
[ -n "$IDENTITY" ] || fail "no Developer ID Application certificate for team $HEYMATE_TEAM_ID in the keychain."
if [ "$BUILD_ONLY" = false ]; then
  command -v create-dmg >/dev/null || fail "create-dmg is missing (brew install create-dmg)."
  xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null 2>&1 \
    || fail "notary profile '$NOTARY_PROFILE' is missing or rejected. See heymate/docs/releasing.md."
  ACTIVE_CI=$(gh run list --repo "$REPO" --workflow release.yml --limit 5 --json status \
    -q '[.[] | select(.status != "completed")] | length')
  [ "$ACTIVE_CI" = 0 ] || fail "a GitHub release run is still going; wait for it so versions do not collide."
fi
# An empty key builds an app that can never send usage counts, and nothing
# about that build looks wrong. Only the public project token belongs in it.
POSTHOG_API_KEY=$(gh variable get POSTHOG_API_KEY --repo "$REPO" 2>/dev/null || true)
POSTHOG_HOST=$(gh variable get POSTHOG_HOST --repo "$REPO" 2>/dev/null || true)
[[ "$POSTHOG_API_KEY" == phc_* ]] \
  || fail "the POSTHOG_API_KEY repository variable is missing or not a public phc_ token; this build would send no analytics."
xcodebuild -version | sed -n 1p

# ── Source: origin/main (or --ref) in the persistent clone ───────────────────
step "Checking out origin/$REF"
if [ ! -d "$SRC/.git" ]; then
  git clone --quiet "https://github.com/$REPO.git" "$SRC"
fi
git -C "$SRC" fetch --quiet --force --tags origin "+refs/heads/$REF:refs/remotes/origin/$REF"
SHA=$(git -C "$SRC" rev-parse "origin/$REF")
# A detached checkout only rewrites files that changed, so Xcode's cache stays valid.
git -C "$SRC" checkout --quiet --force --detach "$SHA"
git -C "$SRC" clean -ffdxq
EXISTING=$(git -C "$SRC" tag --points-at "$SHA" --list 'v*' | sed -n 1p)
if [ -n "$EXISTING" ]; then
  [ "$BUILD_ONLY" = true ] || fail "origin/$REF ($(git -C "$SRC" rev-parse --short "$SHA")) is already released as $EXISTING."
  echo "origin/$REF is already released as $EXISTING; building it anyway (--build-only)."
fi
cd "$SRC"

# ── Version: next build number after the newest tag ──────────────────────────
PROJECT="heymate/HeyMate.xcodeproj"
MARKETING=$(sed -n 's/.*MARKETING_VERSION = \([0-9.]*\);/\1/p' "$PROJECT/project.pbxproj" | sed -n 1p)
PREVIOUS_TAG=$(git tag --list 'v*' --sort=-v:refname | sed -n 1p)
LAST_BUILD=$(git tag --list 'v*' | sed -n 's/^v[0-9]*\.[0-9]*\.\([0-9]*\)$/\1/p' | sort -n | sed -n '$p')
BUILD=$(( ${LAST_BUILD:-0} + 1 ))
VERSION="$MARKETING.$BUILD"
TAG="v$VERSION"
echo "Releasing HeyMate $VERSION from $(git rev-parse --short "$SHA") (previous: ${PREVIOUS_TAG:-none})"

rm -rf "$WORK"
mkdir -p "$WORK/dist"
DIST="$WORK/dist"

# ── Pinned Node for both architectures (Intel copy runs under Rosetta) ───────
NODE_VERSION=$(sed -n "s/.*node-version: '\([0-9.]*\)'.*/\1/p" .github/workflows/release.yml | sed -n 1p)
[ -n "$NODE_VERSION" ] || fail "could not read the pinned Node version from release.yml."
node_dir() {
  local ARCH="$1" DIR="$CACHE/node/v$NODE_VERSION-$1"
  if [ ! -x "$DIR/bin/node" ]; then
    local NAME="node-v$NODE_VERSION-darwin-$ARCH" TMP
    TMP=$(mktemp -d)
    curl -fsSL "https://nodejs.org/dist/v$NODE_VERSION/$NAME.tar.gz" -o "$TMP/$NAME.tar.gz"
    curl -fsSL "https://nodejs.org/dist/v$NODE_VERSION/SHASUMS256.txt" -o "$TMP/SHASUMS256.txt"
    (cd "$TMP" && grep " $NAME.tar.gz\$" SHASUMS256.txt | shasum -a 256 -c - >/dev/null) \
      || fail "checksum mismatch for $NAME.tar.gz"
    tar -xzf "$TMP/$NAME.tar.gz" -C "$TMP"
    mkdir -p "$(dirname "$DIR")"
    rm -rf "$DIR"
    mv "$TMP/$NAME" "$DIR"
    rm -rf "$TMP"
  fi
  echo "$DIR"
}
if [ "$(uname -m)" = arm64 ] && ! arch -x86_64 /usr/bin/true 2>/dev/null; then
  fail "Rosetta is needed to prepare the Intel agent harness (softwareupdate --install-rosetta)."
fi
NODE_ARM=$(node_dir arm64)
NODE_X64=$(node_dir x64)

step "Testing and preparing the Pi harness (arm64 + x86_64)"
(
  export PATH="$NODE_ARM/bin:$PATH"
  python3 heymate/scripts/pi-runtime-tests.py >/dev/null
  cd heymate/agent-runtime
  npm ci --ignore-scripts --no-audit --no-fund --silent
  npm test --silent >/dev/null
)
for PAIR in "arm64:$NODE_ARM" "x86_64:$NODE_X64"; do
  ARCH="${PAIR%%:*}" NODE_HOME="${PAIR#*:}"
  python3 heymate/scripts/pi-runtime-build.py --out "$WORK/pi-universal/$ARCH" \
    --node "$NODE_HOME/bin/node" --npm "$NODE_HOME/bin/npm"
  python3 heymate/scripts/pi-runtime-stage.py --source "$WORK/pi-universal/$ARCH" \
    --destination "$WORK/verify-$ARCH/MateAgent" --verify-only
done
python3 -c 'import json,pathlib,sys; r=pathlib.Path(sys.argv[1]); m=json.loads((r/"arm64/manifest.json").read_text()); (r/"manifest.json").write_text(json.dumps({"schema":1,"engine":"heymate-pi","sourceCommit":m["sourceCommit"],"payloads":{"arm64":"arm64","x86_64":"x86_64"}}))' "$WORK/pi-universal"
python3 heymate/scripts/pi-runtime-stage.py --source "$WORK/pi-universal" \
  --destination "$WORK/verify/MateAgent" --verify-only
export HEYMATE_PI_RUNTIME="$WORK/pi-universal"

step "Preparing the pinned Phonon speech runtime"
python3 heymate/scripts/phonon-runtime-tests.py >/dev/null 2>&1 || python3 heymate/scripts/phonon-runtime-tests.py
python3 heymate/scripts/phonon-runtime.py --out "$WORK/PhononRuntime"
export HEYMATE_PHONON_RUNTIME="$WORK/PhononRuntime"

# ── Build ────────────────────────────────────────────────────────────────────
step "Building universal HeyMate $VERSION (warm cache)"
APP="$DERIVED_DATA/Build/Products/Release/$APP_NAME.app"
# Fresh bundle every time: a stapled ticket from the last release must not linger.
# Compiled objects stay in Intermediates, which is what makes this fast.
rm -rf "$APP"
# Flags match release.yml; see the comments there for why each one exists.
HEYMATE_SECURE_TIMESTAMP=YES xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -destination 'generic/platform=macOS' \
  -derivedDataPath "$DERIVED_DATA" \
  -onlyUsePackageVersionsFromResolvedFile \
  ARCHS="arm64 x86_64" \
  ONLY_ACTIVE_ARCH=NO \
  ENABLE_CODE_COVERAGE=NO \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  CODE_SIGN_IDENTITY="$IDENTITY" \
  DEVELOPMENT_TEAM="$HEYMATE_TEAM_ID" \
  OTHER_CODE_SIGN_FLAGS='$(inherited) --timestamp' \
  PROVISIONING_PROFILE_SPECIFIER= \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD" \
  POSTHOG_API_KEY="$POSTHOG_API_KEY" \
  POSTHOG_HOST="$POSTHOG_HOST" \
  SPARKLE_FEED_URL="$SPARKLE_FEED_URL" \
  SPARKLE_PUBLIC_ED_KEY="$SPARKLE_PUBLIC_ED_KEY" \
  build > "$WORK/build.log" 2>&1 || {
    grep -E "error:" "$WORK/build.log" | sed -n 1,50p || true
    tail -40 "$WORK/build.log"
    fail "build failed (full log: $WORK/build.log)"
  }
grep -E "\*\* BUILD" "$WORK/build.log"

step "Re-signing Sparkle helpers with secure timestamps"
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework/Versions/B"
test -d "$SPARKLE"
codesign -f -s "$IDENTITY" -o runtime --timestamp "$SPARKLE/XPCServices/Installer.xpc"
codesign -f -s "$IDENTITY" -o runtime --timestamp --preserve-metadata=entitlements "$SPARKLE/XPCServices/Downloader.xpc"
codesign -f -s "$IDENTITY" -o runtime --timestamp "$SPARKLE/Autoupdate"
codesign -f -s "$IDENTITY" -o runtime --timestamp "$SPARKLE/Updater.app"
codesign -f -s "$IDENTITY" -o runtime --timestamp "$APP/Contents/Frameworks/Sparkle.framework"
codesign -f -s "$IDENTITY" -o runtime --timestamp \
  --preserve-metadata=identifier,entitlements,requirements,flags "$APP"
codesign --verify --deep --strict "$APP"

step "Verifying the app, Pi harness and embedded agent runner"
source heymate/script/code_signature_checks.sh
heymate_verify_embedded_agent_runner "$APP" release
python3 heymate/scripts/pi-runtime-stage.py --source "$APP/Contents/Resources/MateAgent" \
  --destination "$WORK/verify-app/MateAgent" --verify-only
# Startup/protocol smoke with the signed bundled Node, both architectures.
python3 heymate/scripts/pi-runtime-smoke.py --root "$APP/Contents/Resources/MateAgent/arm64"
python3 heymate/scripts/pi-runtime-smoke.py --root "$APP/Contents/Resources/MateAgent/x86_64"
codesign --verify --deep --strict "$APP"
heymate_require_developer_id "$APP" "$HEYMATE_TEAM_ID" \
  || fail "HeyMate is not signed with the team $HEYMATE_TEAM_ID Developer ID certificate."
heymate_require_hardened_runtime "$APP"
heymate_require_notarizable_bundle "$APP" || fail "nested code would fail notarization (see list above)."
heymate_reject_debug_entitlements_in_bundle "$APP" || fail "a release binary carries get-task-allow."
for BINARY in "$APP/Contents/MacOS/$APP_NAME" "$APP/Contents/Helpers/HeyMateAgentRunner"; do
  if otool -l "$BINARY" | grep -q __llvm_prf; then
    fail "$BINARY was built with code coverage instrumentation."
  fi
done
[ "$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")" = "x86_64 arm64" ] \
  || [ "$(lipo -archs "$APP/Contents/MacOS/$APP_NAME")" = "arm64 x86_64" ] \
  || fail "the app is not universal."
[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")" = "$VERSION" ] \
  || fail "the built app does not report version $VERSION."
[ "$(/usr/libexec/PlistBuddy -c 'Print POSTHOG_API_KEY' "$APP/Contents/Info.plist")" = "$POSTHOG_API_KEY" ] \
  || fail "the built app does not carry the PostHog project token."

if [ "$BUILD_ONLY" = true ]; then
  step "Build-only run finished: $APP"
  exit 0
fi

# ── Sparkle key must match the one installed apps trust ──────────────────────
SPARKLE_BIN=$(find "$DERIVED_DATA/SourcePackages/artifacts" -path '*Sparkle/bin' -type d -not -path '*old_dsa*' | sed -n 1p)
test -x "$SPARKLE_BIN/sign_update" || fail "Sparkle's sign_update tool is missing."
KEYCHAIN_PUBLIC=$("$SPARKLE_BIN/generate_keys" -p 2>/dev/null | sed -n '$p' | tr -d '[:space:]')
[ "$KEYCHAIN_PUBLIC" = "$SPARKLE_PUBLIC_ED_KEY" ] \
  || fail "the Sparkle key in this keychain does not match SUPublicEDKey; installed apps would reject the update."

step "Notarizing and stapling HeyMate.app"
export NOTARY_KEYCHAIN_PROFILE="$NOTARY_PROFILE"
ZIP="$WORK/$APP_NAME-notarize.zip"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
.github/scripts/notarize.sh "$ZIP" "$WORK/notary/app" > "$WORK/notary-app.log" \
  || { cat "$WORK/notary-app.log"; fail "app notarization failed."; }
rm -f "$ZIP"
xcrun stapler staple "$APP" >/dev/null
xcrun stapler validate "$APP" >/dev/null
codesign --verify --deep --strict "$APP"

step "Packaging HeyMate.dmg"
DMG="$DIST/$APP_NAME.dmg"
create-dmg \
  --volname "$APP_NAME" \
  --window-pos 200 120 \
  --window-size 660 400 \
  --icon-size 100 \
  --text-size 13 \
  --icon "$APP_NAME.app" 160 200 \
  --hide-extension "$APP_NAME.app" \
  --app-drop-link 500 200 \
  --background heymate/dmg-background.png \
  --no-internet-enable \
  "$DMG" "$APP" > "$WORK/create-dmg.log" 2>&1 \
  || { tail -20 "$WORK/create-dmg.log"; fail "create-dmg failed."; }
hdiutil verify "$DMG" >/dev/null
MOUNT=$(mktemp -d)
hdiutil attach "$DMG" -readonly -nobrowse -mountpoint "$MOUNT" >/dev/null
cmp heymate/dmg-background.png "$MOUNT/.background/dmg-background.png"
test "$(readlink "$MOUNT/Applications")" = /Applications
codesign --verify --deep --strict "$MOUNT/$APP_NAME.app"
hdiutil detach "$MOUNT" >/dev/null
MOUNT=""

step "Signing, notarizing and stapling HeyMate.dmg"
codesign --force --sign "$IDENTITY" --timestamp "$DMG"
codesign --verify --strict -R="anchor apple generic and certificate leaf[subject.OU] = \"$HEYMATE_TEAM_ID\"" "$DMG"
.github/scripts/notarize.sh "$DMG" "$WORK/notary/dmg" > "$WORK/notary-dmg.log" \
  || { cat "$WORK/notary-dmg.log"; fail "DMG notarization failed."; }
xcrun stapler staple "$DMG" >/dev/null
xcrun stapler validate "$DMG" >/dev/null
codesign --verify --strict "$DMG"
spctl --assess --type open --context context:primary-signature "$DMG"
MOUNT=$(mktemp -d)
hdiutil attach "$DMG" -readonly -nobrowse -mountpoint "$MOUNT" >/dev/null
spctl --assess --type execute "$MOUNT/$APP_NAME.app" || fail "Gatekeeper rejects the app inside $APP_NAME.dmg."
xcrun stapler validate "$MOUNT/$APP_NAME.app" >/dev/null \
  && syspolicy_check distribution "$MOUNT/$APP_NAME.app" >/dev/null \
  || fail "the app inside $APP_NAME.dmg fails Apple's distribution check."
hdiutil detach "$MOUNT" >/dev/null
MOUNT=""
(cd "$DIST" && shasum -a 256 "$APP_NAME.dmg" > "$APP_NAME.dmg.sha256")

step "Signing the update and writing appcast.xml"
# sign_update reads the EdDSA private key from the login keychain.
SIGNATURE=$("$SPARKLE_BIN/sign_update" "$DMG")
echo "$SIGNATURE" | grep -q 'sparkle:edSignature=' || fail "sign_update produced no signature."
DMG_URL="https://github.com/$REPO/releases/download/$TAG/$APP_NAME.dmg"
cat > "$DIST/appcast.xml" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" version="2.0">
  <channel>
    <title>HeyMate</title>
    <link>https://sayheymate.com</link>
    <language>en</language>
    <item>
      <title>HeyMate $VERSION</title>
      <pubDate>$(date -u '+%a, %d %b %Y %H:%M:%S +0000')</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.2</sparkle:minimumSystemVersion>
      <sparkle:releaseNotesLink>https://github.com/$REPO/releases/tag/$TAG</sparkle:releaseNotesLink>
      <enclosure url="$DMG_URL" type="application/x-apple-diskimage" $SIGNATURE />
    </item>
  </channel>
</rss>
EOF
xmllint --noout "$DIST/appcast.xml"

GITHUB_REPOSITORY="$REPO" .github/scripts/release-notes.sh "$VERSION" "$PREVIOUS_TAG" > "$WORK/notes.md"

# ── Publish ──────────────────────────────────────────────────────────────────
if [ "$PUBLISH" = no ]; then
  step "Ready, not published: $DIST"
  exit 0
fi
if [ "$PUBLISH" = ask ]; then
  echo
  cat "$WORK/notes.md"
  printf '\nPublish HeyMate %s to every user now? [y/N] ' "$VERSION"
  read -r ANSWER
  [ "$ANSWER" = y ] || [ "$ANSWER" = Y ] || { echo "Not published. Files: $DIST"; exit 0; }
fi

step "Publishing $TAG"
gh release create "$TAG" \
  "$DMG" "$DIST/$APP_NAME.dmg.sha256" "$DIST/appcast.xml" \
  --repo "$REPO" \
  --target "$SHA" \
  --title "HeyMate $VERSION" \
  --notes-file "$WORK/notes.md" \
  --latest

ASSETS=$(gh release view "$TAG" --repo "$REPO" --json assets -q '[.assets[].name] | sort | join(" ")')
[ "$ASSETS" = "HeyMate.dmg HeyMate.dmg.sha256 appcast.xml" ] || fail "unexpected release assets: $ASSETS"

# The app is out at this point, so a Store problem only warns.
step "Chrome Web Store: submitting the extension if its version is newer"
python3 -I heymate/script/chrome_store.py publish --dir heymate/browser/extension --if-configured \
  || echo "warning: the Chrome extension was not submitted; run heymate/script/chrome_store.py publish after fixing the error above." >&2
step "Released HeyMate $VERSION: https://github.com/$REPO/releases/tag/$TAG"
