APP := build/Yadegar.app
BIN := $(APP)/Contents/MacOS/Yadegar
SOURCES := $(shell find Sources -name '*.swift' -type f | sort)
ARCH ?= $(shell uname -m)
MIN_MACOS := 11.0
SDK = $(shell xcrun --sdk macosx --show-sdk-path)
SWIFTC ?= swiftc
TEST_DIR := build/tests

.PHONY: all run clean test syntax test-appkit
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

syntax:
	$(SWIFTC) -frontend -parse $(SOURCES)

test: syntax
	mkdir -p "$(TEST_DIR)"
	$(SWIFTC) -swift-version 5 Sources/Storage/Note.swift Sources/Storage/NoteStore.swift Tests/NoteStoreTests.swift -o "$(TEST_DIR)/notes"
	"$(TEST_DIR)/notes"
	$(SWIFTC) -swift-version 5 Sources/Editor/EditorLineIndex.swift Sources/Editor/NoteFormattingRange.swift Tests/EditorLineIndexTests.swift -o "$(TEST_DIR)/lines"
	"$(TEST_DIR)/lines"
	$(SWIFTC) -swift-version 5 Sources/Storage/LocalFileSystem.swift Sources/Storage/NotebookLock.swift Sources/Workspace/Workspace.swift Tests/LocalFileSystemTests.swift -o "$(TEST_DIR)/filesystem"
	"$(TEST_DIR)/filesystem"

# Run on a Mac in a graphical login session; no real user documents or
# Yadegar application preferences are read or written by this test.
test-appkit:
	mkdir -p "$(TEST_DIR)"
	$(SWIFTC) -swift-version 5 Sources/Editor/NoteTextView.swift Sources/Editor/EditorLineIndex.swift Sources/Editor/NoteFormattingRange.swift Tests/AppKitFormattingTests.swift -o "$(TEST_DIR)/appkit-formatting"
	"$(TEST_DIR)/appkit-formatting"

clean:
	rm -rf build
