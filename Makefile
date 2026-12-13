.PHONY: build spm run install test icon app release clean

ARCH ?= $(shell uname -m)
TARGET_TRIPLE := $(ARCH)-apple-macos15.0
MODULE_CACHE := bin/module-cache
BUNDLE_ID := io.github.vishisht245.HeadPilot

build:
	@mkdir -p bin/modules $(MODULE_CACHE) build/HeadPilot.app/Contents/MacOS build/HeadPilot.app/Contents/Resources
	swiftc -module-cache-path $(MODULE_CACHE) -target $(TARGET_TRIPLE) Sources/HeadPilotCore/*.swift -parse-as-library -emit-module -emit-module-path bin/modules/HeadPilotCore.swiftmodule -emit-library -static -o bin/libHeadPilotCore.a -module-name HeadPilotCore
	swiftc -module-cache-path $(MODULE_CACHE) -target $(TARGET_TRIPLE) -O -I bin/modules -L bin -lHeadPilotCore \
		Sources/HeadPilot/*.swift \
		Sources/HeadPilot/Overlay/*.swift \
		Sources/HeadPilot/Services/*.swift \
		Sources/HeadPilot/Views/*.swift \
		-framework AppKit -framework CoreGraphics -framework Carbon -framework MediaPlayer \
		-framework AVFoundation -framework CoreMotion -framework SwiftUI -framework SceneKit \
		-framework IOBluetooth -framework CoreBluetooth -framework CoreAudio \
		-framework ServiceManagement -framework Security \
		-o bin/HeadPilot
	cp bin/HeadPilot build/HeadPilot.app/Contents/MacOS/HeadPilot
	@if [ -x bin/sony-head-tracker-macos ]; then \
		cp bin/sony-head-tracker-macos build/HeadPilot.app/Contents/Resources/sony-head-tracker-macos; \
		chmod +x build/HeadPilot.app/Contents/Resources/sony-head-tracker-macos; \
	fi
	cp Resources/AppIcon.icns build/HeadPilot.app/Contents/Resources/AppIcon.icns 2>/dev/null || true
	cp docs/gestures.html build/HeadPilot.app/Contents/Resources/gestures.html
	cp Resources/Info.plist build/HeadPilot.app/Contents/Info.plist
	printf 'APPL????' > build/HeadPilot.app/Contents/PkgInfo
	@if [ -f build/HeadPilot.app/Contents/Resources/sony-head-tracker-macos ]; then \
		codesign --force --sign - build/HeadPilot.app/Contents/Resources/sony-head-tracker-macos; \
	fi
	codesign --force --sign - --entitlements Resources/HeadPilot.entitlements --requirements '=designated => identifier "$(BUNDLE_ID)"' build/HeadPilot.app

spm:
	swift build

run: build
	@killall -TERM HeadPilot AirCursor-XM5 AirCursor 2>/dev/null || true
	@sleep 0.5
	@killall -9 HeadPilot AirCursor-XM5 AirCursor sony-head-tracker-macos 2>/dev/null || true
	open build/HeadPilot.app

# Installing to /Applications keeps Accessibility permissions stable and enables Launch at Login.
install: build
	@killall -TERM HeadPilot AirCursor-XM5 AirCursor 2>/dev/null || true
	@sleep 0.5
	@killall -9 HeadPilot AirCursor-XM5 AirCursor sony-head-tracker-macos 2>/dev/null || true
	rm -rf /Applications/HeadPilot.app /Applications/AirCursor-XM5.app /Applications/AirCursor.app
	cp -R build/HeadPilot.app /Applications/
	open /Applications/HeadPilot.app

test:
	swift test

icon:
	swift scripts/make-icon.swift "$(CURDIR)"

app:
	scripts/build-app.sh

release:
	scripts/release.sh

clean:
	rm -rf .build build bin/HeadPilot bin/AirCursor* bin/libHeadPilotCore.a bin/libAirCursorCore.a bin/modules $(MODULE_CACHE)
