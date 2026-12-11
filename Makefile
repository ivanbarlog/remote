.PHONY: build test lint fmt swift-build swift-test infra-build infra-test

HAVE_SWIFT := $(shell command -v swift 2>/dev/null)
HAVE_BUN := $(shell command -v bun 2>/dev/null)

build: swift-build infra-build
	go build -o bin/remote-agent ./cmd/remote-agent

test: swift-test infra-test
	go test ./...

lint:
	go vet ./...

fmt:
	gofmt -w .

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
