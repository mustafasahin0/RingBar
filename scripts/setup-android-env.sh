#!/usr/bin/env bash
set -euo pipefail

export NONINTERACTIVE=1
unset HOMEBREW_ASK || true
ANDROID_SDK_ROOT="${ANDROID_HOME:-$HOME/Library/Android/sdk}"

if ! command -v brew >/dev/null 2>&1; then
    echo "Homebrew is required to install OpenJDK and Android CLI tools." >&2
    exit 1
fi

if [ ! -d "/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk" ] && ! /usr/libexec/java_home -v 17 >/dev/null 2>&1; then
    echo "==> Installing openjdk@17..."
    brew install openjdk@17
fi

if [ -d "/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home" ]; then
    export JAVA_HOME="/opt/homebrew/opt/openjdk@17/libexec/openjdk.jdk/Contents/Home"
elif [ -d "/opt/homebrew/opt/openjdk@17" ]; then
    export JAVA_HOME="/opt/homebrew/opt/openjdk@17"
fi
export PATH="$JAVA_HOME/bin:$PATH"

if ! command -v gradle >/dev/null 2>&1; then
    echo "==> Installing gradle (for generating Gradle wrapper)..."
    brew install gradle
fi

SDKMANAGER=""
for candidate in \
    "$ANDROID_SDK_ROOT/cmdline-tools/latest/bin/sdkmanager" \
    "/opt/homebrew/share/android-commandlinetools/cmdline-tools/latest/bin/sdkmanager" \
    "/opt/homebrew/bin/sdkmanager"; do
    if [ -x "$candidate" ]; then
        SDKMANAGER="$candidate"
        break
    fi
done

if [ -z "$SDKMANAGER" ]; then
    echo "==> Installing android-commandlinetools..."
    brew install --cask android-commandlinetools
    for candidate in \
        "/opt/homebrew/share/android-commandlinetools/cmdline-tools/latest/bin/sdkmanager" \
        "/opt/homebrew/bin/sdkmanager"; do
        if [ -x "$candidate" ]; then
            SDKMANAGER="$candidate"
            break
        fi
    done
fi

if [ -z "$SDKMANAGER" ]; then
    echo "Could not locate sdkmanager after installing android-commandlinetools." >&2
    exit 1
fi

mkdir -p "$ANDROID_SDK_ROOT"
echo "==> Installing Android SDK platform-tools, platforms;android-35, build-tools;35.0.0 into $ANDROID_SDK_ROOT..."
yes | "$SDKMANAGER" --sdk_root="$ANDROID_SDK_ROOT" --licenses >/dev/null 2>&1 || true
"$SDKMANAGER" --sdk_root="$ANDROID_SDK_ROOT" "platform-tools" "platforms;android-35" "build-tools;35.0.0"

echo ""
echo "Android environment ready!"
echo "  JAVA_HOME=$JAVA_HOME"
echo "  ANDROID_HOME=$ANDROID_SDK_ROOT"
java -version
