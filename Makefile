# ---------------------------------------------------------------
# Variables
# ---------------------------------------------------------------
CURPATH=$(PWD)
BIN_DIR=$(CURPATH)/bin

IMAGE_NAME ?= whereabouts
IMAGE_REGISTRY ?= ghcr.io/telekom
IMAGE_PULL_POLICY ?= Always
IMAGE_TAG ?= latest
COMPUTE_NODES ?= 2

OCI_BIN ?= docker
GO ?= go

# Tool versions. controller-gen, staticcheck, kustomize, yq and govulncheck
# are pinned by the tool directives in hack/gotools/go.mod (Dependabot-tracked).
GOTOOLS_MOD := hack/gotools/go.mod
GOLANGCI_LINT_VERSION ?= v2.15.0

# Resolved tool paths
CONTROLLER_GEN := $(BIN_DIR)/controller-gen
STATICCHECK := $(BIN_DIR)/staticcheck
KUSTOMIZE := $(BIN_DIR)/kustomize
GOLANGCI_LINT := $(BIN_DIR)/golangci-lint

# ---------------------------------------------------------------
# Version information
# ---------------------------------------------------------------
GIT_SHA := $(shell git rev-parse --short HEAD 2>/dev/null)
GIT_TREE_STATE := $(shell test -n "$$(git status --porcelain --untracked-files=no 2>/dev/null)" && echo dirty || echo clean)
GIT_TAG := $(shell git describe --tags --match 'v[0-9]*' --abbrev=0 --exact-match 2>/dev/null)
GIT_TAG_LAST := $(shell git describe --tags --match 'v[0-9]*' --abbrev=0 2>/dev/null)
VERSION ?= $(GIT_TAG_LAST)
RELEASE_STATUS := $(if $(strip $(GIT_TAG)),released,unreleased)
VERSION_PKG := github.com/telekom/whereabouts/pkg/version
LDFLAGS := -X $(VERSION_PKG).Version=$(VERSION) \
           -X $(VERSION_PKG).GitSHA=$(GIT_SHA) \
           -X $(VERSION_PKG).GitTreeState=$(GIT_TREE_STATE) \
           -X $(VERSION_PKG).ReleaseStatus=$(RELEASE_STATUS)

# ---------------------------------------------------------------
# General
# ---------------------------------------------------------------

.PHONY: help
help: ## Display this help.
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n"} /^[a-zA-Z_0-9-]+:.*?##/ { printf "  \033[36m%-20s\033[0m %s\n", $$1, $$2 } /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)

##@ Development

.PHONY: manifests
manifests: $(CONTROLLER_GEN) ## Generate CRDs, RBAC, and webhook manifests (config/).
	$(CONTROLLER_GEN) rbac:roleName=whereabouts-operator \
		crd:crdVersions=v1 \
		webhook \
		paths="./api/...;./internal/..." \
		output:crd:artifacts:config=config/crd/bases \
		output:rbac:artifacts:config=config/rbac \
		output:webhook:artifacts:config=config/webhook
	cp config/crd/bases/whereabouts.cni.cncf.io_*.yaml deployment/whereabouts-chart/crds/

.PHONY: generate
generate: $(CONTROLLER_GEN) ## Generate deepcopy and clientsets/informers/listers.
	$(CONTROLLER_GEN) object paths="./api/whereabouts.cni.cncf.io/..."
	hack/update-codegen.sh
	rm -rf github.com

.PHONY: generate-api
generate-api: manifests generate ## Generate all API artifacts (CRDs + deepcopy + clientsets).
	$(GO) mod vendor # refresh the vendored copy of the api module

.PHONY: verify-generate-api
verify-generate-api: generate-api ## Verify all generated API artifacts are committed.
	git diff --exit-code -- \
		api/whereabouts.cni.cncf.io \
		vendor/github.com/telekom/whereabouts/api \
		config \
		deployment/whereabouts-chart/crds \
		hack/openapi-violations.list \
		pkg/generated

.PHONY: verify-codegen
verify-codegen: ## Verify generated code is up to date.
	hack/verify-codegen.sh

.PHONY: verify-helm-webhook-failurepolicy
verify-helm-webhook-failurepolicy: ## Verify Helm webhooks render fail-open by default.
	hack/verify-helm-webhook-failurepolicy.sh

.PHONY: verify-helm-webhook-bypass-serviceaccount
verify-helm-webhook-bypass-serviceaccount: ## Verify Helm webhooks bypass the rendered CNI ServiceAccount.
	hack/verify-helm-webhook-bypass-serviceaccount.sh

.PHONY: verify-helm-service-cidrs
verify-helm-service-cidrs: ## Verify Helm operator service CIDR collision detection wiring.
	hack/verify-helm-service-cidrs.sh

.PHONY: verify-helm-imagepullsecrets
verify-helm-imagepullsecrets: ## Verify Helm imagePullSecrets render for all chart workloads.
	hack/verify-helm-imagepullsecrets.sh

.PHONY: verify-release-docs
verify-release-docs: ## Verify release docs and workflow guardrails.
	hack/verify-release-docs.sh

.PHONY: fmt
fmt: ## Run go fmt against code.
	$(GO) fmt ./...
	$(GO) -C api fmt ./...

.PHONY: vet
vet: ## Run go vet against code.
	$(GO) vet ./cmd/... ./pkg/... ./internal/...
	$(GO) -C api vet ./...

##@ Testing

.PHONY: test
test: build manifests generate vet lint-staticcheck ## Run unit tests (includes build, vet, staticcheck).
	$(GO) test -v -race -covermode=atomic -coverprofile=coverage.out \
		$$($(GO) list ./... | grep -v e2e | tr "\n" " ")

.PHONY: test-skip-static
test-skip-static: build vet ## Run tests without staticcheck (faster iteration).
	$(GO) test -v -race -covermode=atomic -coverprofile=coverage.out \
		$$($(GO) list ./... | grep -v e2e | tr "\n" " ")

.PHONY: test-envtest
test-envtest: ## Characterize IPAM, snapshot patches and certificate rotation against Kubernetes 1.37.0.
	mkdir -p $(BIN_DIR)/test-tmp
	TMPDIR=$(BIN_DIR)/test-tmp $(GO) test -mod=vendor -p=1 -tags=integration ./pkg/storage/kubernetes ./internal/controller ./internal/webhook/certrotator -run '^Test(Netutil|PatchHelperAPIContract|CertificateBootstrapAPIContract)' -count=1 -timeout=5m

##@ Linting

.PHONY: lint-staticcheck
lint-staticcheck: $(STATICCHECK) ## Run staticcheck.
	$(STATICCHECK) -checks=inherit,-SA1019 ./...
	cd api && $(STATICCHECK) -checks=inherit,-SA1019 ./...

.PHONY: lint
lint: $(GOLANGCI_LINT) ## Run golangci-lint.
	$(GOLANGCI_LINT) run --timeout=5m ./...
	cd api && $(GOLANGCI_LINT) run --timeout=5m ./...

.PHONY: lint-fix
lint-fix: $(GOLANGCI_LINT) ## Run golangci-lint with auto-fix.
	$(GOLANGCI_LINT) run --timeout=5m --fix ./...
	cd api && $(GOLANGCI_LINT) run --timeout=5m --fix ./...

##@ Build

.PHONY: build
build: ## Build CNI plugin, operator, and install-cni binaries.
	CGO_ENABLED=0 $(GO) build -trimpath -ldflags "$(LDFLAGS)" -o bin/whereabouts ./cmd/whereabouts/
	CGO_ENABLED=0 $(GO) build -trimpath -ldflags "$(LDFLAGS)" -o bin/whereabouts-operator ./cmd/operator/
	CGO_ENABLED=0 $(GO) build -trimpath -ldflags "$(LDFLAGS)" -o bin/install-cni ./cmd/install-cni/

.PHONY: run
run: ## Run the operator controller locally against the configured cluster.
	$(GO) run ./cmd/operator/ controller

.PHONY: docker-build
docker-build: ## Build container image.
	$(OCI_BIN) build --build-arg VERSION=$(IMAGE_TAG) --build-arg GIT_SHA=$(GIT_SHA) -t $(IMAGE_REGISTRY)/$(IMAGE_NAME):$(IMAGE_TAG) -f Dockerfile .

.PHONY: docker-push
docker-push: ## Push container image.
	$(OCI_BIN) push $(IMAGE_REGISTRY)/$(IMAGE_NAME):$(IMAGE_TAG)

.PHONY: docker-buildx
docker-buildx: ## Build and push container image for cross-platform support.
	$(OCI_BIN) buildx build --platform linux/amd64,linux/arm64 --push --build-arg VERSION=$(IMAGE_TAG) --build-arg GIT_SHA=$(GIT_SHA) -t $(IMAGE_REGISTRY)/$(IMAGE_NAME):$(IMAGE_TAG) -f Dockerfile .

##@ Deployment

.PHONY: install
install: manifests $(KUSTOMIZE) ## Install CRDs into the cluster.
	$(KUSTOMIZE) build config/crd | kubectl apply -f -

.PHONY: uninstall
uninstall: manifests $(KUSTOMIZE) ## Uninstall CRDs from the cluster.
	$(KUSTOMIZE) build config/crd | kubectl delete --ignore-not-found -f -

.PHONY: deploy
deploy: manifests $(KUSTOMIZE) ## Deploy controller to the cluster.
	$(KUSTOMIZE) build config/default | kubectl apply -f -

.PHONY: undeploy
undeploy: $(KUSTOMIZE) ## Undeploy controller from the cluster.
	$(KUSTOMIZE) build config/undeploy | kubectl delete --ignore-not-found -f -

.PHONY: kind
kind: ## Create a KinD cluster with whereabouts installed (kustomize).
	hack/e2e-setup-kind-cluster.sh -n $(COMPUTE_NODES)

.PHONY: kind-helm
kind-helm: ## Create a KinD cluster with whereabouts installed (Helm).
	hack/e2e-setup-kind-cluster-helm.sh -n $(COMPUTE_NODES)

##@ Dependencies

.PHONY: update-deps
update-deps: ## Update Go dependencies.
	$(GO) -C api mod tidy
	$(GO) mod tidy
	$(GO) mod vendor
	$(GO) mod verify

# ---------------------------------------------------------------
# Tool installation
# ---------------------------------------------------------------
$(BIN_DIR):
	@mkdir -p $(BIN_DIR)

$(CONTROLLER_GEN): $(GOTOOLS_MOD) | $(BIN_DIR)
	$(GO) -C hack/gotools build -o $@ sigs.k8s.io/controller-tools/cmd/controller-gen

$(STATICCHECK): $(GOTOOLS_MOD) | $(BIN_DIR)
	$(GO) -C hack/gotools build -o $@ honnef.co/go/tools/cmd/staticcheck

$(KUSTOMIZE): $(GOTOOLS_MOD) | $(BIN_DIR)
	$(GO) -C hack/gotools build -o $@ sigs.k8s.io/kustomize/kustomize/v5

.PHONY: kustomize
kustomize: $(KUSTOMIZE) ## Install kustomize binary.

$(GOLANGCI_LINT): | $(BIN_DIR)
	GOBIN=$(BIN_DIR) $(GO) install github.com/golangci/golangci-lint/v2/cmd/golangci-lint@$(GOLANGCI_LINT_VERSION)

YQ=$(BIN_DIR)/yq
$(YQ): $(GOTOOLS_MOD) | $(BIN_DIR); $(info installing yq)
	$(GO) -C hack/gotools build -o $@ github.com/mikefarah/yq/v4

# ---------------------------------------------------------------
# Release
# ---------------------------------------------------------------

##@ Release

.PHONY: chart-prepare-release
chart-prepare-release: | $(YQ) ; ## Prepare chart for release.
	@GITHUB_TAG="$${GITHUB_TAG}" GITHUB_REPO_OWNER="$${GITHUB_REPO_OWNER}" IMAGE_DIGEST="$${IMAGE_DIGEST}" hack/release/chart-update.sh

.PHONY: chart-push-release
chart-push-release: ## Push release chart.
	@GITHUB_TAG="$${GITHUB_TAG}" GITHUB_TOKEN="$${GITHUB_TOKEN}" GITHUB_REPO_OWNER="$${GITHUB_REPO_OWNER}" hack/release/chart-push.sh

.PHONY: verify-api-require
verify-api-require: ## Fail unless go.mod requires the api module at RELEASE_TAG (see api-release-pin).
	@# The tag comes from the environment (make exports command-line variables), not
	@# from recipe text, and must be SemVer. Only require directives count: awk compares
	@# exact fields, so exclude/replace/retract entries cannot satisfy the pin.
	@printf '%s\n' "$$RELEASE_TAG" | grep -qE '^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$$' || \
		{ echo "usage: make verify-api-require RELEASE_TAG=vX.Y.Z (a SemVer tag)" >&2; exit 1; }
	@if ! awk -v m=github.com/telekom/whereabouts/api -v v="$$RELEASE_TAG" ' \
		{ sub(/\/\/.*/, ""); n = split($$0, f, " ") } \
		n == 1 && f[1] == ")" { blk = ""; next } \
		n == 2 && f[2] == "(" { blk = f[1]; next } \
		blk == "require" && n == 2 && f[1] == m && f[2] == v { ok = 1 } \
		blk == "" && n == 3 && f[1] == "require" && f[2] == m && f[3] == v { ok = 1 } \
		END { exit !ok }' go.mod; then \
		echo "go.mod must require github.com/telekom/whereabouts/api $$RELEASE_TAG: consumers of the root module resolve the api module from that tag." >&2; \
		echo "Run: make api-release-pin RELEASE_TAG=$$RELEASE_TAG, commit, then tag." >&2; \
		exit 1; \
	fi

.PHONY: api-release-pin
api-release-pin: ## Pin go.mod to the api module at RELEASE_TAG before tagging a release.
	@test -n "$(RELEASE_TAG)" || { echo "usage: make api-release-pin RELEASE_TAG=vX.Y.Z" >&2; exit 1; }
	go mod edit -require=github.com/telekom/whereabouts/api@$(RELEASE_TAG)
	go mod vendor
