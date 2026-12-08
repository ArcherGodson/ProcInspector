# ProcInspector — SPM build helpers.
#
# NOTE: This machine uses Command Line Tools only (Xcode license not accepted).
# The CLT toolchain does not register Swift macro plugins (SwiftUIMacros,
# TestingMacros) for explicit module builds, so we pass -external-plugin-path
# flags pointing at the Xcode toolchain's plugin binaries (used read-only).

XCLIB := /Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer
PLUG  := $(XCLIB)/usr/lib/swift/host/plugins
TESTPLUG := /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
SRV   := /Library/Developer/CommandLineTools/usr/bin/swift-plugin-server
SWIFTC_FLAGS := -Xswiftc -external-plugin-path -Xswiftc "$(PLUG)\#$(SRV)" -Xswiftc -external-plugin-path -Xswiftc "$(TESTPLUG)\#$(SRV)"

APP    := ProcInspector
BINDIR := .build/out/Products
APP_BUNDLE := dist/$(APP).app
VERSION ?= 0.1.0
DMG    := dist/$(APP)-$(VERSION)-arm64.dmg

.PHONY: build run test app bundle dmg clean

build:
	swift build $(SWIFTC_FLAGS)

run:
	swift run $(SWIFTC_FLAGS) ProcInspectorApp

test:
	swift test $(SWIFTC_FLAGS)

## Release build + .app bundle in dist/ — runnable without Xcode/SwiftPM.
## The binary links only against /usr/lib/swift (OS runtime), so the bundle
## is self-contained; ad-hoc signature keeps Gatekeeper happy locally.
app bundle:
	swift build -c release $(SWIFTC_FLAGS)
	@rm -rf "$(APP_BUNDLE)"
	@mkdir -p "$(APP_BUNDLE)/Contents/MacOS" "$(APP_BUNDLE)/Contents/Resources"
	@cp "$(BINDIR)/Release/ProcInspectorApp" "$(APP_BUNDLE)/Contents/MacOS/$(APP)"
	@cp Resources/Info.plist "$(APP_BUNDLE)/Contents/Info.plist"
	@cp docs/screenshot.png "$(APP_BUNDLE)/Contents/Resources/" 2>/dev/null || true
	@codesign --force --deep --sign - "$(APP_BUNDLE)"
	@echo "Built $(APP_BUNDLE) — double-click to run, or: open $(APP_BUNDLE)"

## Compressed DMG with an /Applications symlink for drag-install.
## Override version: make dmg VERSION=0.2.0
dmg: bundle
	@rm -rf /tmp/$(APP)-dmg
	@mkdir -p /tmp/$(APP)-dmg
	@cp -R "$(APP_BUNDLE)" /tmp/$(APP)-dmg/
	@ln -s /Applications /tmp/$(APP)-dmg/Applications
	@hdiutil create -volname "$(APP)" -srcfolder /tmp/$(APP)-dmg -ov -format UDZO "$(DMG)" >/dev/null
	@rm -rf /tmp/$(APP)-dmg
	@echo "Built $(DMG)"

clean:
	swift package clean
	rm -rf dist
