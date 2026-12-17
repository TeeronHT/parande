APP := build/Yadegar.app
BIN := $(APP)/Contents/MacOS/Yadegar
SOURCES := $(wildcard Sources/*.swift)
ARCH ?= $(shell uname -m)
MIN_MACOS := 11.0
SDK = $(shell xcrun --sdk macosx --show-sdk-path)

.PHONY: all run clean
all: $(BIN)

$(BIN): $(SOURCES) Info.plist Makefile
	mkdir -p "$(APP)/Contents/MacOS"
	xcrun --sdk macosx swiftc -swift-version 5 -parse-as-library \
		-target $(ARCH)-apple-macosx$(MIN_MACOS) -sdk "$(SDK)" \
		$(SOURCES) -o "$(BIN)"
	cp Info.plist "$(APP)/Contents/Info.plist"
	codesign --force --sign - "$(APP)"

run: all
	open "$(APP)"

clean:
	rm -rf build
