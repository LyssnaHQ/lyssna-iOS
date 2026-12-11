.DEFAULT_GOAL := all

BUILD := Build
MIN_IOS := 17.0
AVAILABILITY := -Xlinker -weak_framework -Xlinker Translation
SIM_ARCH ?= $(shell uname -m)
SIM_SDK = $(shell /usr/bin/xcrun --sdk iphonesimulator --show-sdk-path)
DEVICE_SDK := $(shell /usr/bin/xcrun --sdk iphoneos --show-sdk-path)
SHARED := $(wildcard Sources/Core/*.swift Sources/Views/*.swift)
HOST := $(wildcard Sources/Spotify/*.swift)
RESOURCES := $(wildcard Assets/LyssnaResources/* Assets/LyssnaResources/Fonts/*)
PREVIEW := $(BUILD)/LyssnaPreview.app
DEVICE := $(BUILD)/Lyssna.dylib
AUDIO_HEADER := Sources/Audio/CreatorAudioCodecs.h
AUDIO_SOURCES := $(AUDIO_HEADER) Sources/Audio/CreatorAudioCodecs.c Scripts/build-audio-codecs.sh
DEVICE_CODECS := $(BUILD)/LyssnaAudioCodecs.dylib
SIM_CODECS := $(BUILD)/SimulatorAudio/$(SIM_ARCH)/LyssnaAudioCodecs.dylib
ROMANIZATION_DIR := Sources/Romanization
RUST_CARGO ?= rustup run stable cargo
RUST_COMPILER ?= $(shell rustup which --toolchain stable rustc)
ROMANIZATION_SOURCES := $(wildcard $(ROMANIZATION_DIR)/src/*.rs) $(ROMANIZATION_DIR)/Cargo.toml $(ROMANIZATION_DIR)/Cargo.lock $(ROMANIZATION_DIR)/Romanization.h
SIM_RUST_TARGET := $(if $(filter arm64,$(SIM_ARCH)),aarch64-apple-ios-sim,x86_64-apple-ios)
DEVICE_ROMANIZATION := $(BUILD)/Romanization/aarch64-apple-ios/release/liblyric_romanize.a
SIM_ROMANIZATION := $(BUILD)/Romanization/$(SIM_RUST_TARGET)/release/liblyric_romanize.a
CYAN ?= cyan
LYSSNA_IPA_OUTPUT ?= $(if $(IPA_OUTPUT),$(IPA_OUTPUT),$(BUILD))

.PHONY: all simulator device ipa

all: simulator device

simulator: $(PREVIEW)/LyssnaPreview

device: $(DEVICE)

$(DEVICE_CODECS): $(AUDIO_SOURCES) Makefile
	/bin/bash Scripts/build-audio-codecs.sh iphoneos arm64 arm64-apple-ios$(MIN_IOS) "$@"

$(SIM_CODECS): $(AUDIO_SOURCES) Makefile
	/bin/bash Scripts/build-audio-codecs.sh iphonesimulator $(SIM_ARCH) $(SIM_ARCH)-apple-ios$(MIN_IOS)-simulator "$@"
	/usr/bin/codesign --force --sign - "$@"

$(DEVICE_ROMANIZATION): $(ROMANIZATION_SOURCES)
	IPHONEOS_DEPLOYMENT_TARGET=$(MIN_IOS) RUSTC="$(RUST_COMPILER)" $(RUST_CARGO) build --locked --release --manifest-path "$(ROMANIZATION_DIR)/Cargo.toml" --target-dir "$(BUILD)/Romanization" --target aarch64-apple-ios
	touch "$@"

$(SIM_ROMANIZATION): $(ROMANIZATION_SOURCES)
	IPHONEOS_DEPLOYMENT_TARGET=$(MIN_IOS) RUSTC="$(RUST_COMPILER)" $(RUST_CARGO) build --locked --release --manifest-path "$(ROMANIZATION_DIR)/Cargo.toml" --target-dir "$(BUILD)/Romanization" --target $(SIM_RUST_TARGET)
	touch "$@"

$(PREVIEW)/LyssnaPreview: $(SHARED) $(RESOURCES) Sources/Preview/PreviewApp.swift Sources/Preview/Info.plist $(SIM_CODECS) $(SIM_ROMANIZATION) Makefile
	mkdir -p "$(PREVIEW)"
	cp Sources/Preview/Info.plist "$(PREVIEW)/Info.plist"
	/usr/bin/ditto Assets/LyssnaResources "$(PREVIEW)/LyssnaResources"
	cp "$(SIM_CODECS)" "$(PREVIEW)/LyssnaAudioCodecs.dylib"
	cp "$(dir $(SIM_CODECS))LyssnaAudioCodecs.txt" "$(PREVIEW)/LyssnaResources/LyssnaAudioCodecs.txt"
	/usr/bin/xcrun --sdk iphonesimulator swiftc -sdk "$(SIM_SDK)" -target $(SIM_ARCH)-apple-ios$(MIN_IOS)-simulator -swift-version 5 -module-name LyssnaPreview $(AVAILABILITY) -import-objc-header "$(AUDIO_HEADER)" -o "$@" $(SHARED) Sources/Preview/PreviewApp.swift "$(SIM_CODECS)" "$(SIM_ROMANIZATION)"
	/usr/bin/codesign --force --sign - "$(PREVIEW)"

$(BUILD)/SpotifyHooks.o: Sources/Spotify/SpotifyHooks.m Makefile
	mkdir -p "$(BUILD)"
	/usr/bin/xcrun --sdk iphoneos clang -isysroot "$(DEVICE_SDK)" -target arm64-apple-ios$(MIN_IOS) -fobjc-arc -O2 -Wall -Wextra -c "$<" -o "$@"

$(DEVICE): $(SHARED) $(HOST) $(BUILD)/SpotifyHooks.o $(DEVICE_CODECS) $(DEVICE_ROMANIZATION) Makefile
	/usr/bin/xcrun --sdk iphoneos swiftc -sdk "$(DEVICE_SDK)" -target arm64-apple-ios$(MIN_IOS) -swift-version 5 -module-name Lyssna -O -emit-library $(AVAILABILITY) -import-objc-header "$(AUDIO_HEADER)" -Xlinker -install_name -Xlinker @rpath/Lyssna.dylib -o "$@" $(SHARED) $(HOST) $(BUILD)/SpotifyHooks.o "$(DEVICE_CODECS)" "$(DEVICE_ROMANIZATION)"

ipa: device
	@LYSSNA_BASE_IPA="$(LYSSNA_BASE_IPA)" python3 -B Scripts/build-ipa.py "$(SPOTIFY_IPA)" "$(LYSSNA_IPA_OUTPUT)" "$(DEVICE)" "$(CYAN)" "$(MIN_IOS)"
