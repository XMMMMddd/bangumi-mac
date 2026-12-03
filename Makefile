APP := .build/Bangumi Mac.app
SOURCE := Sources/BangumiMac/BangumiMacApp.swift
TARGET := $(shell uname -m)-apple-macos14.0

.PHONY: build run

build: $(SOURCE) Info.plist
	mkdir -p "$(APP)/Contents/MacOS"
	xcrun swiftc -swift-version 6 -target $(TARGET) -parse-as-library $(SOURCE) \
		-o "$(APP)/Contents/MacOS/BangumiMac"
	cp Info.plist "$(APP)/Contents/Info.plist"
	codesign --force --sign - "$(APP)"

run: build
	open "$(APP)"
