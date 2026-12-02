.DEFAULT_GOAL := all

BUILD := Build
MIN_IOS := 17.0
AVAILABILITY := -Xlinker -weak_framework -Xlinker Translation
SIM_ARCH ?= $(shell uname -m)
SIM_SDK := $(shell /usr/bin/xcrun --sdk iphonesimulator --show-sdk-path)
DEVICE_SDK := $(shell /usr/bin/xcrun --sdk iphoneos --show-sdk-path)
SHARED := $(wildcard Sources/Core/*.swift Sources/Views/*.swift)
RESOURCES := $(wildcard Assets/LyssnaResources/* Assets/LyssnaResources/Fonts/*)
PREVIEW := $(BUILD)/LyssnaPreview.app
DEVICE := $(BUILD)/Lyssna.dylib
CYAN ?= cyan
LYSSNA_IPA_OUTPUT ?= $(if $(IPA_OUTPUT),$(IPA_OUTPUT),$(BUILD))

.PHONY: all simulator device ipa

all: simulator device

simulator: $(PREVIEW)/LyssnaPreview

device: $(DEVICE)

$(PREVIEW)/LyssnaPreview: $(SHARED) $(RESOURCES) Sources/Preview/PreviewApp.swift Sources/Preview/Info.plist Makefile
	mkdir -p "$(PREVIEW)"
	cp Sources/Preview/Info.plist "$(PREVIEW)/Info.plist"
	/usr/bin/ditto Assets/LyssnaResources "$(PREVIEW)/LyssnaResources"
	/usr/bin/xcrun --sdk iphonesimulator swiftc -sdk "$(SIM_SDK)" -target $(SIM_ARCH)-apple-ios$(MIN_IOS)-simulator -swift-version 5 -module-name LyssnaPreview $(AVAILABILITY) -o "$@" $(SHARED) Sources/Preview/PreviewApp.swift
	/usr/bin/codesign --force --sign - "$(PREVIEW)"

$(BUILD)/SpotifyHooks.o: Sources/Spotify/SpotifyHooks.m Makefile
	mkdir -p "$(BUILD)"
	/usr/bin/xcrun --sdk iphoneos clang -isysroot "$(DEVICE_SDK)" -target arm64-apple-ios$(MIN_IOS) -fobjc-arc -O2 -Wall -Wextra -c "$<" -o "$@"

$(DEVICE): $(SHARED) Sources/Spotify/SpotifyBridge.swift $(BUILD)/SpotifyHooks.o Makefile
	/usr/bin/xcrun --sdk iphoneos swiftc -sdk "$(DEVICE_SDK)" -target arm64-apple-ios$(MIN_IOS) -swift-version 5 -module-name Lyssna -O -emit-library $(AVAILABILITY) -Xlinker -install_name -Xlinker @rpath/Lyssna.dylib -o "$@" $(SHARED) Sources/Spotify/SpotifyBridge.swift $(BUILD)/SpotifyHooks.o

ipa: device
	@LYSSNA_BASE_IPA="$(LYSSNA_BASE_IPA)" python3 -B Scripts/build-ipa.py "$(SPOTIFY_IPA)" "$(LYSSNA_IPA_OUTPUT)" "$(DEVICE)" "$(CYAN)" "$(MIN_IOS)"
