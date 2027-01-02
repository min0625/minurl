IMAGE ?= minurl
VERSION ?= $(shell git describe --tags --exact-match 2>/dev/null || git rev-parse --short HEAD)
# Leading "v" is stripped at every use, so a VERSION given on the command line is
# normalized too: release.yml publishes 1.2.3 for tag v1.2.3, and both the image
# tag and `minurl version` have to match that.
IMAGE_TAG ?= $(patsubst v%,%,$(VERSION))
COMMIT ?= $(shell git rev-parse HEAD)
LDFLAGS ?= -s -w -X main.version=$(patsubst v%,%,$(VERSION)) -X main.commit=$(COMMIT)
DOCKER_VOLUME ?= minurl-data:/data
DOCKER_PORT ?= 8888:8888
NEW_FROM_REV ?= HEAD
OPENAPI_DIR ?= docs/openapi
KIOTA_DIR ?= pkg/kiota/go/gen/client
BIN_DIR ?= bin
OUT_BINARY ?= $(BIN_DIR)/minurl
VERBOSE ?= 0
# Set INTEGRATION_TEST=1 to also run the PostgreSQL and MySQL integration tests (requires Docker).
INTEGRATION_TEST ?= 0

GO_TEST_FLAGS := -race -failfast
ifneq ($(filter 1 yes true y on,$(VERBOSE)),)
GO_TEST_FLAGS += -v
endif

GOLANGCI_LINT_FLAGS := --new-from-rev=$(NEW_FROM_REV)
ifneq ($(filter 1 yes true y on,$(VERBOSE)),)
GOLANGCI_LINT_FLAGS += -v
endif

.PHONY: docker-build
docker-build:
	docker build --build-arg LDFLAGS='$(LDFLAGS)' -t $(IMAGE):$(IMAGE_TAG) .

.PHONY: docker-run
docker-run:
	docker run --rm -p $(DOCKER_PORT) -v $(DOCKER_VOLUME) $(IMAGE):$(IMAGE_TAG)

.PHONY: build
build:
	mkdir -p $(BIN_DIR)
	CGO_ENABLED=0 go build -trimpath -ldflags="$(LDFLAGS)" -o $(OUT_BINARY) ./cmd/minurl

# golangci-lint also fails on an unknown revision, but it reports every issue in the repository. This
# guard gives a clear message instead.
.PHONY: check-rev
check-rev:
	@git rev-parse --verify --quiet '$(NEW_FROM_REV)^{commit}' >/dev/null || \
		{ echo "NEW_FROM_REV=$(NEW_FROM_REV) is not a valid revision" >&2; exit 1; }

# Tidy first: a stale go.mod fails the type check, and then --fix repairs nothing. Tidy again after:
# exptostd can replace the last x/exp import. The final lint reports what --fix could not repair.
.PHONY: fix
fix: check-rev
	go mod tidy
	golangci-lint run $(GOLANGCI_LINT_FLAGS) --fix ./...
	go mod tidy
	@$(MAKE) --no-print-directory lint

.PHONY: lint
lint: check-rev
	golangci-lint config verify
	golangci-lint run $(GOLANGCI_LINT_FLAGS) ./...

.PHONY: test
test:
	INTEGRATION_TEST=$(INTEGRATION_TEST) go test $(GO_TEST_FLAGS) ./...

.PHONY: cover
cover:
	INTEGRATION_TEST=$(INTEGRATION_TEST) go test -race -covermode=atomic -coverpkg=./... -coverprofile=coverage.out ./...
	go tool cover -func=coverage.out

.PHONY: cover-html
cover-html: cover
	go tool cover -html=coverage.out -o coverage.html

.PHONY: check-tidy
check-tidy:
	go mod tidy -diff

# The Dockerfile cannot read go.mod, and CI does not build the image on pull requests.
.PHONY: check-go-version
check-go-version:
	@mod=$$(sed -n 's/^go //p' go.mod); image=$$(sed -n 's/^FROM golang:\([0-9.]*\).*/\1/p' Dockerfile); \
	[ -n "$$mod" ] && [ "$$mod" = "$$image" ] || \
		{ echo "Go versions differ: go.mod has '$$mod', Dockerfile has '$$image'" >&2; exit 1; }

# NEW_FROM_REV, INTEGRATION_TEST and VERBOSE given on the command line reach the `make lint` and
# `make test` hooks through MAKEFLAGS.
.PHONY: check
check:
	prek run --all-files --show-diff-on-failure

# Also checks that the generated files are up to date.
.PHONY: ci
ci: check gen
	git diff --exit-code

.PHONY: gen
gen: openapi kiota

.PHONY: openapi
openapi:
	go run ./cmd/minurl openapi --out $(OPENAPI_DIR)

.PHONY: kiota
kiota: openapi
	kiota generate \
		--language Go \
		--openapi $(OPENAPI_DIR)/openapi.json \
		--clean-output \
		--output $(KIOTA_DIR) \
		--class-name MinURLClient \
		--namespace-name github.com/min0625/minurl/$(KIOTA_DIR) \
		--exclude-backward-compatible
