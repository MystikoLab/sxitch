# Local builds for Sxitch.
#
# Build products go to build/DerivedData (gitignored), so the app path is the
# same on every machine.
#
# Signing: with no TEAM set, the project's own signing settings are used.
# To sign with your own Apple Development certificate, pass your team ID
# (the OU of the certificate, not the ID in its name). A stable signature
# keeps the Accessibility and Input Monitoring permissions across rebuilds.
#
#   make run TEAM=ABCDE12345
#   echo 'TEAM = ABCDE12345' > Local.mk    # gitignored, picked up automatically
#
# Extra xcodebuild settings go in XCODEFLAGS, e.g. a compile-only check
# without signing, as CI does:
#
#   make build XCODEFLAGS='CODE_SIGNING_ALLOWED=NO'

-include Local.mk

SCHEME := sxitch
PROJECT := sxitch.xcodeproj
APP_NAME := sxitch
DERIVED_DATA := build/DerivedData
PRODUCTS := $(DERIVED_DATA)/Build/Products

TEAM ?=
XCODEFLAGS ?=

SIGNING := $(if $(TEAM),DEVELOPMENT_TEAM=$(TEAM))
XCODEBUILD := xcodebuild -scheme $(SCHEME) -project $(PROJECT) \
	-derivedDataPath $(DERIVED_DATA) -quiet $(SIGNING) $(XCODEFLAGS)

# Path of the built executable for a configuration (Debug or Release).
binary = $(PRODUCTS)/$(1)/$(APP_NAME).app/Contents/MacOS/$(APP_NAME)

.DEFAULT_GOAL := build
.PHONY: build release run run-debug lint format clean help

build: ## Build the Debug configuration
	$(XCODEBUILD) -configuration Debug build

release: ## Build the Release configuration
	$(XCODEBUILD) -configuration Release build

run: release ## Build Release, quit any running Sxitch, and launch it
	pkill -x $(APP_NAME) || true
	$(call binary,Release)

run-debug: build ## Build Debug, quit any running Sxitch, and launch it
	pkill -x $(APP_NAME) || true
	$(call binary,Debug)

lint: ## Check formatting, as the PR workflow does
	swiftformat --lint .

format: ## Format all Swift sources
	swiftformat .

clean: ## Remove local build products
	rm -rf $(DERIVED_DATA)

help: ## List targets and variables
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*## "}; {printf "  %-10s %s\n", $$1, $$2}'
	@echo
	@echo "Variables: TEAM=<team id> (signing), XCODEFLAGS='<settings>' (extra xcodebuild settings)"
