CC := clang
SDK := $(shell xcrun --show-sdk-path)
MIN_MACOS := 13.0

CFLAGS_COMMON := -fobjc-arc -mmacosx-version-min=$(MIN_MACOS) -isysroot $(SDK) -Wall -Wextra -Werror

CORE_SRCS := src/RBCrypto.m src/RBProtocol.m src/RBStore.m src/RBEventRouter.m src/RBLanServer.m src/RBUpdater.m
APP_SRCS := $(CORE_SRCS) src/RBBleServer.m src/RBCallBanner.m src/RBNotifier.m src/RBPairingWindow.m src/RBStatusBar.m src/RBAppDelegate.m src/main.m

APP_FRAMEWORKS := -framework Foundation -framework AppKit -framework QuartzCore -framework Network -framework CoreBluetooth -framework UserNotifications -framework Security -framework ServiceManagement
TEST_FRAMEWORKS := -framework Foundation -framework AppKit -framework Network -framework Security

.PHONY: all release universal test clean

all: release

release: build/RingBar

build/RingBar: $(APP_SRCS) src/*.h
	@mkdir -p build
	$(CC) $(CFLAGS_COMMON) -Oz -flto=thin -fvisibility=hidden -Wl,-dead_strip $(APP_SRCS) $(APP_FRAMEWORKS) -o build/RingBar
	strip -x build/RingBar

universal: $(APP_SRCS) src/*.h
	@mkdir -p build
	$(CC) $(CFLAGS_COMMON) -arch arm64 -Oz -flto=thin -fvisibility=hidden -Wl,-dead_strip $(APP_SRCS) $(APP_FRAMEWORKS) -o build/RingBar-arm64
	$(CC) $(CFLAGS_COMMON) -arch x86_64 -Oz -flto=thin -fvisibility=hidden -Wl,-dead_strip $(APP_SRCS) $(APP_FRAMEWORKS) -o build/RingBar-x86_64
	lipo -create build/RingBar-arm64 build/RingBar-x86_64 -output build/RingBar
	strip -x build/RingBar
	rm -f build/RingBar-arm64 build/RingBar-x86_64

build/test_ringbar: $(CORE_SRCS) tests/test_ringbar.m src/*.h
	@mkdir -p build
	$(CC) $(CFLAGS_COMMON) -O1 $(CORE_SRCS) tests/test_ringbar.m $(TEST_FRAMEWORKS) -o build/test_ringbar

test: build/test_ringbar
	./build/test_ringbar ../protocol/test-vectors.json

clean:
	rm -rf build
