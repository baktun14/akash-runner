.PHONY: build runner-image push-image test lint clean run help

# Configuration
BINARY_NAME := akash-runner
RUNNER_IMAGE ?= ghcr.io/akash-network/akash-actions-runner
VERSION := $(shell git describe --tags --always --dirty 2>/dev/null || echo "dev")
GOFLAGS := -ldflags "-X main.version=$(VERSION)"

## Build

build:
	@echo "Building $(BINARY_NAME)..."
	@mkdir -p bin
	go build $(GOFLAGS) -o bin/$(BINARY_NAME) ./cmd/controller/

runner-image:
	@echo "Building runner image..."
	docker build -f docker/Dockerfile.runner -t $(RUNNER_IMAGE):$(VERSION) -t $(RUNNER_IMAGE):latest docker/

push-image: runner-image
	docker push $(RUNNER_IMAGE):$(VERSION)
	docker push $(RUNNER_IMAGE):latest

## Development

run: build
	./bin/$(BINARY_NAME)

test:
	go test -v -race ./...

lint:
	golangci-lint run ./...

clean:
	rm -rf bin/
	go clean

## Akash Deployment (Phase 1 — Manual)

deploy-manual:
	@echo "Deploying runner to Akash..."
	@echo "Make sure you've edited deploy/templates/runner.sdl.yaml with your config"
	akash tx deployment create deploy/templates/runner.sdl.yaml --from $${AKASH_KEY_NAME:-default}

## Help

help:
	@echo "Akash Actions Runner"
	@echo ""
	@echo "Build targets:"
	@echo "  build         - Build the controller binary"
	@echo "  runner-image  - Build the runner Docker image"
	@echo "  push-image    - Push runner image to registry"
	@echo "  run           - Build and run locally"
	@echo ""
	@echo "Development:"
	@echo "  test          - Run tests"
	@echo "  lint          - Run linter"
	@echo "  clean         - Clean build artifacts"
	@echo ""
	@echo "Deployment:"
	@echo "  deploy-manual - Deploy runner to Akash (Phase 1)"
