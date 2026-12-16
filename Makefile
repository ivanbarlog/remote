.PHONY: build test swift-build swift-test infra-build infra-test ios-project ios-build ios-test

HAVE_SWIFT := $(shell command -v swift 2>/dev/null)
HAVE_BUN := $(shell command -v bun 2>/dev/null)

build: swift-build infra-build

test: swift-test infra-test

swift-build:
ifdef HAVE_SWIFT
	swift build --package-path swift
else
	@echo "swift not found, skipping"
endif

swift-test:
ifdef HAVE_SWIFT
	swift test --package-path swift
else
	@echo "swift not found, skipping"
endif

infra-build:
ifdef HAVE_BUN
	cd infra && bun install --frozen-lockfile 2>/dev/null || bun install
	cd infra && bun run typecheck
else
	@echo "bun not found, skipping"
endif

infra-test:
ifdef HAVE_BUN
	cd infra && bun test
else
	@echo "bun not found, skipping"
endif

# SwiftTerm (pinned to an exact version in ios/project.yml) ships a build plugin. Xcode asks to trust it
# interactively, so the command line skips that check.
IOS_FLAGS := CODE_SIGNING_ALLOWED=NO -skipPackagePluginValidation

ios-project:
	cd ios && mise exec -- xcodegen generate --quiet

ios-build: ios-project
	cd ios && xcodebuild build -project Remote.xcodeproj -scheme Remote -destination 'generic/platform=iOS Simulator' $(IOS_FLAGS)

ios-test: ios-project
	cd ios && xcodebuild test -project Remote.xcodeproj -scheme Remote -destination "platform=iOS Simulator,name=$${IOS_SIMULATOR:-iPhone 16}" $(IOS_FLAGS)
