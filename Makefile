.PHONY: build test swift-build swift-test infra-build infra-test ios-project ios-build ios-test ios-signing ios-device mac-app sign-agent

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
IOS_FLAGS := -skipPackagePluginValidation

ios-project:
	cd ios && mise exec -- xcodegen generate --quiet

ios-build: ios-project
	cd ios && xcodebuild build -project Remote.xcodeproj -scheme Remote -destination 'generic/platform=iOS Simulator' $(IOS_FLAGS)

ios-test: ios-project
	cd ios && xcodebuild test -project Remote.xcodeproj -scheme Remote -destination "platform=iOS Simulator,name=$${IOS_SIMULATOR:-iPhone 16}" $(IOS_FLAGS)

# Writes ios/Local.xcconfig with your team id. TEAM=ABCDE12345 sets it; without TEAM it reads the
# team (OU) of the first "Apple Development" certificate in your keychain.
ios-signing:
	@team="$(TEAM)"; \
	if [ -z "$$team" ]; then \
	  team=$$(security find-certificate -c "Apple Development" -p 2>/dev/null | openssl x509 -noout -subject -nameopt multiline 2>/dev/null | awk -F' = ' '/organizationalUnitName/{print $$2; exit}'); \
	fi; \
	if [ -z "$$team" ]; then echo "No Apple Development certificate yet. Pick your Personal Team once in Xcode (Signing & Capabilities), or pass TEAM=..."; exit 1; fi; \
	printf 'DEVELOPMENT_TEAM = %s\n' "$$team" > ios/Local.xcconfig; \
	echo "ios/Local.xcconfig: DEVELOPMENT_TEAM = $$team"

# Builds for and installs on a connected iPhone. DEVICE is the id from `xcrun devicectl list devices`.
IOS_DERIVED := ios/build
ios-device: ios-project
	@test -n "$(DEVICE)" || { echo "set DEVICE=<id> (xcrun devicectl list devices)"; exit 1; }
	cd ios && xcodebuild build -project Remote.xcodeproj -scheme Remote -configuration Debug -destination "id=$(DEVICE)" -derivedDataPath build -allowProvisioningUpdates $(IOS_FLAGS)
	xcrun devicectl device install app --device "$(DEVICE)" $(IOS_DERIVED)/Build/Products/Debug-iphoneos/Remote.app

# The Mac menu bar app. It drives remote-agent, which is installed to ~/.local/bin first, because the launchd services
# it creates record the agent's path. The app lands in ~/Applications.
mac-app: ios-project
	swift build --package-path swift -c release --product remote-agent
	mkdir -p $(HOME)/.local/bin $(HOME)/Applications
	cp swift/.build/release/remote-agent $(HOME)/.local/bin/remote-agent
	$(MAKE) --no-print-directory sign-agent
	cd ios && xcodebuild build -project Remote.xcodeproj -scheme RemoteMac -configuration Release -derivedDataPath build-mac $(IOS_FLAGS)
	rm -rf "$(HOME)/Applications/Remote for Mac.app"
	cp -R "ios/build-mac/Build/Products/Release/Remote for Mac.app" $(HOME)/Applications/
	@echo "installed ~/Applications/Remote for Mac.app"

# Signs the installed agent with your Apple Development certificate when there is one. The Keychain remembers
# "Always Allow" per signing identity, so a rebuilt agent then reads its token without asking again. Ad-hoc otherwise.
sign-agent:
	@identity=$$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/{print $$2; exit}'); \
	codesign -f -s "$${identity:--}" --identifier sk.barlog.remote-agent $(HOME)/.local/bin/remote-agent; \
	echo "signed ~/.local/bin/remote-agent with $${identity:-an ad-hoc signature}"
