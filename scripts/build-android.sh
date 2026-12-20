#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ANDROID_DIR="$ROOT_DIR/android"
DIST_DIR="$ROOT_DIR/dist"

if [ -z "${JAVA_HOME:-}" ]; then
    if [ -d "/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home" ]; then
        export JAVA_HOME="/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home"
    elif [ -d "/opt/homebrew/opt/openjdk@17" ]; then
        export JAVA_HOME="/opt/homebrew/opt/openjdk@17"
    fi
fi
export PATH="${JAVA_HOME:+$JAVA_HOME/bin:}$PATH"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
export ANDROID_SDK_ROOT="$ANDROID_HOME"

if [ ! -d "$ANDROID_HOME/platforms/android-35" ]; then
    echo "Android SDK platform 35 not found at $ANDROID_HOME. Run scripts/setup-android-env.sh first." >&2
    exit 1
fi

# Auto-generate a local gitignored release keystore so the minified APK can be sideloaded immediately
KEYSTORE_FILE="$ANDROID_DIR/ringbar-local-release.keystore"
KEYSTORE_PROPS="$ANDROID_DIR/keystore.properties"
if [ ! -f "$KEYSTORE_PROPS" ]; then
    echo "==> Generating local release signing keystore (gitignored)..."
    keytool -genkeypair -v \
        -keystore "$KEYSTORE_FILE" \
        -storepass ringbar-local-pass \
        -alias ringbar \
        -keypass ringbar-local-pass \
        -keyalg RSA \
        -keysize 2048 \
        -validity 10000 \
        -dname "CN=RingBar Local, O=RingBar, C=US" >/dev/null 2>&1
    cat > "$KEYSTORE_PROPS" <<EOF
storeFile=ringbar-local-release.keystore
storePassword=ringbar-local-pass
keyAlias=ringbar
keyPassword=ringbar-local-pass
EOF
fi

cd "$ANDROID_DIR"
echo "==> Running Android JVM unit tests & building minified Pure Java release APK..."
./gradlew test assembleRelease --no-daemon

APK_SRC="$ANDROID_DIR/app/build/outputs/apk/release/app-release.apk"
mkdir -p "$DIST_DIR"
cp "$APK_SRC" "$DIST_DIR/RingBar.apk"

echo ""
echo "Built Pure Java Android APK successfully:"
ls -lh "$DIST_DIR/RingBar.apk"
if [ -x "$ANDROID_HOME/build-tools/35.0.0/apksigner" ]; then
    "$ANDROID_HOME/build-tools/35.0.0/apksigner" verify "$DIST_DIR/RingBar.apk" && echo "APK signature verified."
fi
