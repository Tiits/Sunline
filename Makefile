# Sunline — common developer tasks. Run `make help` for the list.

PROJECT := Sunline.xcodeproj
SCHEME := Sunline
PACKAGE := Packages/SunlineCore
IMPORT_PACKAGE := Packages/SunlineImport
SIMULATOR_DESTINATION := generic/platform=iOS Simulator
FORMAT_PATHS := $(PACKAGE)/Sources $(PACKAGE)/Tests \
	$(IMPORT_PACKAGE)/Sources $(IMPORT_PACKAGE)/Tests Sunline

.DEFAULT_GOAL := help

.PHONY: help build test format lint package-build package-test import-build import-test app-build clean

help: ## List available targets
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) \
		| awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'

build: package-build import-build app-build ## Build the packages and the app

package-build: ## Build the SunlineCore package
	swift build --package-path $(PACKAGE)

import-build: ## Build the SunlineImport package (PDFKit; Apple platforms)
	swift build --package-path $(IMPORT_PACKAGE)

app-build: ## Build the app for the iOS Simulator (unsigned)
	xcodebuild build -project $(PROJECT) -scheme $(SCHEME) \
		-sdk iphonesimulator -destination '$(SIMULATOR_DESTINATION)' \
		CODE_SIGNING_ALLOWED=NO

test: package-test import-test ## Run the test suites

package-test: ## Run the SunlineCore tests (no simulator needed)
	swift test --package-path $(PACKAGE)

import-test: ## Run the SunlineImport tests (OFP extraction skips without the local PDF)
	swift test --package-path $(IMPORT_PACKAGE)

format: ## Format all Swift sources in place
	swift format --in-place --recursive --configuration .swift-format $(FORMAT_PATHS)

lint: ## Check formatting without modifying files
	swift format lint --strict --recursive --configuration .swift-format $(FORMAT_PATHS)

clean: ## Remove build artifacts
	swift package --package-path $(PACKAGE) clean
	swift package --package-path $(IMPORT_PACKAGE) clean
	rm -rf .build $(PACKAGE)/.build $(IMPORT_PACKAGE)/.build
