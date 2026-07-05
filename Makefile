SHELL := /bin/bash

CONFIGURATION ?= debug
CODE_SIGN_IDENTITY ?= EditorBridge Local Code Signing
LOCAL_CODE_SIGN_IDENTITY ?= EditorBridge Local Code Signing
APP_NAME := EditorBridge
APP_DIR := .build/editorbridge/$(APP_NAME).app
APP_EXECUTABLE := $(APP_DIR)/Contents/MacOS/$(APP_NAME)
MCP_EXECUTABLE := .build/$(CONFIGURATION)/editorbridge-mcp

.DEFAULT_GOAL := help

.PHONY: help app build-app open-app run-app reveal-app clean-app signing-identity test mcp mcp-tcp plugin install-plugin clean

help:
	@printf "EditorBridge targets:\n"
	@printf "  make app             Build the menu bar app bundle\n"
	@printf "  make open-app        Build and open the menu bar app\n"
	@printf "  make run-app         Alias for open-app\n"
	@printf "  make reveal-app      Build and reveal the app bundle in Finder\n"
	@printf "  make clean-app       Remove the generated app bundle\n"
	@printf "  make signing-identity Create a stable local code-signing identity\n"
	@printf "  make test            Run the Swift test suite\n"
	@printf "  make mcp             Build the stdio MCP executable\n"
	@printf "  make mcp-tcp         Build and run MCP on an ephemeral localhost TCP port\n"
	@printf "  make plugin          Build the PiSwift tool plugin bundle\n"
	@printf "  make install-plugin  Build and install the PiSwift tool plugin bundle\n"
	@printf "  make clean           Remove SwiftPM build output\n"
	@printf "\nVariables:\n"
	@printf "  CONFIGURATION=debug|release (default: debug)\n"
	@printf "  CODE_SIGN_IDENTITY=<identity>|- (default: EditorBridge Local Code Signing)\n"

app: build-app

build-app:
	CONFIGURATION="$(CONFIGURATION)" CODE_SIGN_IDENTITY="$(CODE_SIGN_IDENTITY)" scripts/editorbridge/build-app.sh

open-app: build-app
	open "$(APP_DIR)"

run-app: open-app

reveal-app: build-app
	open -R "$(APP_DIR)"

clean-app:
	rm -rf "$(APP_DIR)"

signing-identity:
	scripts/editorbridge/create-local-codesign-identity.sh "$(LOCAL_CODE_SIGN_IDENTITY)"

test:
	swift test

mcp:
	swift build --product editorbridge-mcp --configuration "$(CONFIGURATION)"

mcp-tcp: mcp
	"$(MCP_EXECUTABLE)" --port 0

plugin:
	CONFIGURATION="$(CONFIGURATION)" scripts/editorbridge/build-piswift-tool-bundle.sh

install-plugin:
	CONFIGURATION="$(CONFIGURATION)" scripts/editorbridge/build-piswift-tool-bundle.sh --install

clean:
	swift package clean
	rm -rf .build/editorbridge
