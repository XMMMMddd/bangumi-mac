APP := .build/Bangumi Mac.app
SOURCES := $(wildcard Sources/BangumiMac/*.swift)
WATCH_SHARED := $(wildcard Sources/WatchShared/*.swift)
CHROME_HOST := $(APP)/Contents/Helpers/BangumiMacChromeHost
ARTWORK := .build/Artwork
ARCHS ?= $(shell uname -m)
SIGN_IDENTITY ?= -
VERSION := $(shell /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
RELEASE_DIR := .build/releases
DMG := $(RELEASE_DIR)/Bangumi-Mac-$(VERSION).dmg
# The macOS 27.2 Command Line Tools omit the SwiftUI State macro plugin.
SDK ?= $(shell xcrun --sdk macosx26.5 --show-sdk-path 2>/dev/null || xcrun --sdk macosx --show-sdk-path)

.PHONY: build run chrome-host artwork release

build: $(SOURCES) $(WATCH_SHARED) Sources/ChromeHost/ChromeHost.swift Resources/BilibiliBangumiMap.json Info.plist LICENSE artwork
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Helpers" "$(APP)/Contents/Resources"
	@set -eu; \
	obj=$$(mktemp -d); trap 'rm -rf "$$obj"' EXIT; \
	for arch in $(ARCHS); do \
		mkdir "$$obj/$$arch"; \
		xcrun swiftc -sdk "$(SDK)" -swift-version 6 -target "$$arch-apple-macos14.0" -parse-as-library \
			$(SOURCES) $(WATCH_SHARED) -o "$$obj/$$arch/BangumiMac"; \
		xcrun swiftc -sdk "$(SDK)" -swift-version 6 -target "$$arch-apple-macos14.0" -parse-as-library \
			Sources/ChromeHost/ChromeHost.swift $(WATCH_SHARED) -o "$$obj/$$arch/BangumiMacChromeHost"; \
	done; \
	xcrun lipo -create "$$obj"/*/BangumiMac -output "$(APP)/Contents/MacOS/BangumiMac"; \
	xcrun lipo -create "$$obj"/*/BangumiMacChromeHost -output "$(CHROME_HOST)"
	cp Info.plist "$(APP)/Contents/Info.plist"
	cp "$(ARTWORK)/BangumiIcon.icns" "$(ARTWORK)/MenuBarTemplate.png" "$(APP)/Contents/Resources/"
	cp Resources/BilibiliBangumiMap.json Resources/BilibiliBangumiMap-Attribution.txt "$(APP)/Contents/Resources/"
	cp LICENSE "$(APP)/Contents/Resources/"
	rsync -a --delete ChromeExtension/ "$(APP)/Contents/Resources/ChromeExtension/"
	codesign --force --sign "$(SIGN_IDENTITY)" "$(CHROME_HOST)"
	codesign --force --sign "$(SIGN_IDENTITY)" "$(APP)"

artwork: Artwork/DrawIcons.swift
	xcrun swift Artwork/DrawIcons.swift "$(ARTWORK)"
	iconutil -c icns "$(ARTWORK)/BangumiIcon.iconset" -o "$(ARTWORK)/BangumiIcon.icns"

run: build
	open "$(APP)"

chrome-host: build
	"$(CHROME_HOST)" --register ChromeExtension/manifest.json

release:
	mkdir -p "$(RELEASE_DIR)"
	@set -eu; \
	stage=$$(mktemp -d); trap 'rm -rf "$$stage"' EXIT; \
	mkdir "$$stage/image"; \
	$(MAKE) build APP="$$stage/image/Bangumi Mac.app" ARCHS="arm64 x86_64"; \
	ln -s /Applications "$$stage/image/Applications"; \
	hdiutil create -quiet -ov -volname "Bangumi Mac $(VERSION)" -fs HFS+ \
		-format UDZO -srcfolder "$$stage/image" "$(DMG)"; \
	printf '%s\n' "$(DMG)"
