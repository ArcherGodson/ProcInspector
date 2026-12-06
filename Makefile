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
SWIFTC_FLAGS := -Xswiftc -external-plugin-path -Xswiftc "$(PLUG)#$(SRV)" \
                -Xswiftc -external-plugin-path -Xswiftc "$(TESTPLUG)#$(SRV)"

.PHONY: build run test clean

build:
	swift build $(SWIFTC_FLAGS)

run:
	swift run $(SWIFTC_FLAGS) ProcInspectorApp

test:
	swift test $(SWIFTC_FLAGS)

clean:
	swift package clean
