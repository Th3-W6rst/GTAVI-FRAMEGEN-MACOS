#!/bin/zsh
# Builds FrameGen and assembles the app bundle in build.noindex (Spotlight ignores ".noindex" folders, so the
# Mac's search only shows the installed copy).
#   ./build.sh                       Build and sign build.noindex/FrameGen.app.
#   ./build.sh --install             Also copy it to /Applications, where Launchpad and Spotlight find it.
#   ./build.sh --install --no-build  Install the bundle already built, without compiling again.
# Signing uses $SIGN_IDENTITY if set ("-" forces ad hoc), otherwise the first "Apple Development" identity in the keychain, so
# macOS recognizes the app from one build to the next and keeps the camera permission. Without an identity
# the app is signed ad hoc, and macOS asks for the camera permission again after each build.
set -euo pipefail
cd "${0:A:h}"

install_app() {
    local destination="/Applications/${1:t}"
    # Copies next to the destination and swaps in one move: writing over an open app crashes it.
    rm -rf "$destination.new"
    ditto "$1" "$destination.new"
    rm -rf "$destination"
    mv "$destination.new" "$destination"
    echo "Installed: $destination"
}

app="build.noindex/FrameGen.app"
if [[ " $* " == *" --no-build "* ]]; then
    install_app "$app"
    exit 0
fi
mkdir -p "$app/Contents/MacOS"
cp Sources/Info.plist "$app/Contents/Info.plist"
swiftc -O -swift-version 5 -target arm64-apple-macos26.0 Sources/*.swift -o "$app/Contents/MacOS/FrameGen"

identity="${SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
    identity="$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ { print $2; exit }' || true)"
fi
if [[ -n "$identity" && "$identity" != "-" ]] && codesign --force --sign "$identity" "$app"; then
    echo "Signed with a development identity."
else
    codesign --force --sign - "$app"
    echo "Warning: no development identity; signed ad hoc, so macOS will ask for the camera permission again."
fi
echo "Done: $PWD/$app"
if [[ " $* " == *" --install "* ]]; then install_app "$app"; fi
