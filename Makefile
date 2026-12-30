# Xcode owns the application build settings. This file only exposes CLI commands.
.DEFAULT_GOAL := build
PROJECT := Parande.xcodeproj
SCHEME := Parande
CONFIGURATION ?= Debug
DERIVED_DATA := $(CURDIR)/build/derived-data
APP := $(DERIVED_DATA)/Build/Products/$(CONFIGURATION)/Parande.app
VERBOSE ?= 0
XCODEBUILD ?= xcodebuild
ifeq ($(VERBOSE),0)
    XCODEBUILD += -quiet
endif
SWIFTC ?= swiftc
SWIFT_FORMAT ?= swift-format
XCODE := $(XCODEBUILD) -project "$(PROJECT)" -scheme "$(SCHEME)" -configuration "$(CONFIGURATION)" -destination 'platform=macOS,arch=$(shell uname -m)' -derivedDataPath "$(DERIVED_DATA)"
TEST_DIR := build/portable-tests
SOURCES := $(shell find src -name '*.swift' -type f | sort)
CHECK := tests/RegressionCheck.swift
STORAGE := src/storage
EDITOR := src/editor
ifeq ($(shell uname -s),Darwin)
NOTE_CODEC := $(STORAGE)/RTFNoteCodec.swift
endif

.PHONY: all build run test test-appkit test-portable syntax release clean format
all: build
build:
	$(XCODE) build
run: build
	open "$(APP)"
test:
	$(XCODE) -parallel-testing-enabled NO test
test-appkit:
	$(XCODE) -parallel-testing-enabled NO -only-testing:ParandeTests/NativeRegressionTests/testAppKitFormattingUndo test
release:
	$(MAKE) build CONFIGURATION=Release
syntax:
	$(SWIFTC) -frontend -parse $(SOURCES) tests/*.swift
# Secondary regression harness for Linux or development without Xcode tests.
# Linux uses the injected test codec, never production RTF serialization.
test-portable: syntax
	mkdir -p "$(TEST_DIR)"
	$(SWIFTC) -swift-version 5 $(CHECK) $(STORAGE)/NotebookPaths.swift $(STORAGE)/Note.swift $(STORAGE)/NoteStore.swift $(STORAGE)/LocalFileSystem.swift $(NOTE_CODEC) tests/NoteStoreTests.swift -o "$(TEST_DIR)/notes"
	"$(TEST_DIR)/notes"
	$(SWIFTC) -swift-version 5 $(CHECK) $(EDITOR)/EditorLineIndex.swift $(EDITOR)/NoteFormattingRange.swift tests/EditorLineIndexTests.swift -o "$(TEST_DIR)/lines"
	"$(TEST_DIR)/lines"
	$(SWIFTC) -swift-version 5 $(CHECK) $(STORAGE)/NotebookPaths.swift $(STORAGE)/LocalFileSystem.swift $(STORAGE)/NotebookLock.swift src/workspace/Workspace.swift $(STORAGE)/DraftStore.swift tests/LocalFileSystemTests.swift -o "$(TEST_DIR)/filesystem"
	"$(TEST_DIR)/filesystem"
	$(SWIFTC) -swift-version 5 $(CHECK) $(EDITOR)/CodeLexer.swift $(EDITOR)/CodeEditing.swift tests/CodeEditorTests.swift -o "$(TEST_DIR)/code"
	"$(TEST_DIR)/code"
	$(SWIFTC) -swift-version 5 $(CHECK) $(STORAGE)/Note.swift $(STORAGE)/LocalFileSystem.swift src/workspace/Workspace.swift src/workspace/Search.swift $(EDITOR)/EditorLineIndex.swift tests/SearchTests.swift -o "$(TEST_DIR)/search"
	"$(TEST_DIR)/search"
format:
	$(SWIFT_FORMAT) format --in-place --recursive src tests
clean:
	rm -rf build
