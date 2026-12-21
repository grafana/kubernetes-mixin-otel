BIN_DIR ?= $(shell pwd)/tmp/bin

JSONNET_VENDOR=vendor
GRAFANA_DASHBOARD_LINTER_VERSION ?= 0.1.0
# version in the filename so a bump re-downloads instead of reusing the old binary
GRAFANA_DASHBOARD_LINTER_BIN=$(BIN_DIR)/dashboard-linter-$(GRAFANA_DASHBOARD_LINTER_VERSION)
MIXTOOL_VERSION ?= 3a8bcbe73b71cbaa4c8646a9d23fca5a4bd693b0
MIXTOOL_BIN=$(BIN_DIR)/mixtool-$(MIXTOOL_VERSION)
JB_BIN=$(BIN_DIR)/jb
JSONNET_BIN=$(BIN_DIR)/jsonnet
JSONNETLINT_BIN=$(BIN_DIR)/jsonnet-lint
JSONNETFMT_BIN=$(BIN_DIR)/jsonnetfmt
TOOLING=$(JB_BIN) $(JSONNETLINT_BIN) $(JSONNET_BIN) $(JSONNETFMT_BIN)

# OS/ARCH detection for the precompiled tool releases (dashboard-linter, promtool).
HOST_OS := $(shell uname -s | tr '[:upper:]' '[:lower:]')
HOST_RAW_ARCH := $(shell uname -m)
ifeq ($(HOST_RAW_ARCH),x86_64)
HOST_ARCH := amd64
else ifeq ($(HOST_RAW_ARCH),aarch64)
HOST_ARCH := arm64
else ifeq ($(HOST_RAW_ARCH),arm64)
HOST_ARCH := arm64
else
HOST_ARCH := $(HOST_RAW_ARCH)
endif
DASHBOARD_LINTER_TARBALL := dashboard-linter_$(GRAFANA_DASHBOARD_LINTER_VERSION)_$(HOST_OS)_$(HOST_ARCH).tar.gz
DASHBOARD_LINTER_BASE_URL := https://github.com/grafana/dashboard-linter/releases/download/v$(GRAFANA_DASHBOARD_LINTER_VERSION)

PROMETHEUS_VERSION ?= 3.17.0
PROMTOOL_BIN=$(BIN_DIR)/promtool-$(PROMETHEUS_VERSION)
PROMETHEUS_TARBALL := prometheus-$(PROMETHEUS_VERSION).$(HOST_OS)-$(HOST_ARCH).tar.gz
PROMETHEUS_BASE_URL := https://github.com/prometheus/prometheus/releases/download/v$(PROMETHEUS_VERSION)

JSONNETFMT_ARGS=-n 2 --max-blank-lines 2 --string-style s --comment-style s
OUT_DIR ?=dashboards_out
RULES_OUT_DIR ?=rules_out

JSONNET_SOURCES := $(shell find . -name 'vendor' -prune -o \( -name '*.libsonnet' -o -name '*.jsonnet' \) -print)

.PHONY: dev
dev: generate lint
	@cd scripts && ./lgtm.sh && \
	echo '' && \
	echo '╔═══════════════════════════════════════════════════════════════╗' && \
	echo '║             🚀 Development Environment Ready! 🚀              ║' && \
	echo '║                                                               ║' && \
	echo '║   Run `make dev-port-forward`                                 ║' && \
	echo '║   Grafana will be available at http://localhost:3000          ║' && \
	echo '║                                                               ║' && \
	echo '║   Data will be available in a few minutes.                    ║' && \
	echo '║                                                               ║' && \
	echo '║   Dashboards will refresh every 10s, run `make generate`      ║' && \
	echo '║   and refresh your browser to see the changes.                ║' && \
	echo '║                                                               ║' && \
	echo '╚═══════════════════════════════════════════════════════════════╝'

.PHONY: dev-port-forward
dev-port-forward:
	kubectl --context k3d-kubernetes-mixin-otel wait --for=condition=Ready pods -l app=lgtm --timeout=300s
	kubectl --context k3d-kubernetes-mixin-otel port-forward service/lgtm 3000:3000 4317:4317 4318:4318 9090:9090

.PHONY: dev-down
dev-down:
	k3d cluster delete kubernetes-mixin-otel

ENABLE_BEYLA ?= false
.PHONY: kwok
kwok: generate
	@cd scripts && NODE_COUNT=$(NODE_COUNT) POD_COUNT=$(POD_COUNT) KWOK_DEFAULT_NAMESPACE_PODS=$(KWOK_DEFAULT_NAMESPACE_PODS) CLUSTER_NAME=$(CLUSTER_NAME) ENABLE_BEYLA=$(ENABLE_BEYLA) ./run-kwok-env.sh && \
	echo '' && \
	echo '╔════════════════════════════════════════════════════════╗' && \
	echo '║           🚀 KWOK Environment Ready! 🚀                ║' && \
	echo '╠════════════════════════════════════════════════════════╣' && \
	echo '║  Grafana:     http://localhost:3001                    ║' && \
	echo '║  Prometheus:  http://localhost:8889/metrics            ║' && \
	echo '╠════════════════════════════════════════════════════════╣' && \
	printf '║  Cluster:     %-40s ║\n' '$(CLUSTER_NAME)' && \
	printf '║  Nodes/Pods:  %-40s ║\n' '$(NODE_COUNT) nodes, $(POD_COUNT) pods' && \
	printf '║  Context:     %-40s ║\n' 'kwok-$(CLUSTER_NAME)' && \
	printf '║  Beyla:       %-40s ║\n' '$(ENABLE_BEYLA)' && \
	echo '╠════════════════════════════════════════════════════════╣' && \
	echo '║  Run `make kwok-down` to tear down                     ║' && \
	echo '╚════════════════════════════════════════════════════════╝'

.PHONY: kwok-down
kwok-down:
	@docker rm -f kwok-otel-collector kwok-stats-proxy kwok-beyla lgtm 2>/dev/null || true
	@for c in $$(docker ps -a -q --filter "name=kwok-hostmetrics" 2>/dev/null); do docker rm -f $$c 2>/dev/null || true; done
	@for c in $$(docker network inspect kwok-$(CLUSTER_NAME) --format '{{range .Containers}}{{.Name}} {{end}}' 2>/dev/null); do docker rm -f $$c 2>/dev/null || true; done
	@kwokctl delete cluster --name $(CLUSTER_NAME) 2>/dev/null || true
	@echo "KWOK environment torn down"

.PHONY: kwok-stats-proxy-rm
kwok-stats-proxy-rm:
	@docker rm -f kwok-stats-proxy 2>/dev/null || true

.PHONY: kwok-beyla
kwok-beyla:
	@cd scripts && ./run-kwok-beyla.sh

.PHONY: kwok-beyla-rm
kwok-beyla-rm:
	@docker stop kwok-beyla --timeout 3 2>/dev/null || true
	@docker rm -f kwok-beyla 2>/dev/null || true

# Default scale: 1 node, 12–13 pods (14 containers) from cluster-workloads covering all 6 workload kinds. Override for larger: make kwok NODE_COUNT=50 POD_COUNT=200
NODE_COUNT ?= 1
CLUSTER_NAME ?= queries-testing
KWOK_DEFAULT_NAMESPACE_PODS ?= 2

.PHONY: kwok-nodes
kwok-nodes:
	@cd scripts && CLUSTER_NAME=$(CLUSTER_NAME) ./scale-kwok-nodes.sh $(NODE_COUNT)

# POD_COUNT=0 uses only cluster-workloads for exact parity with dev
POD_COUNT ?= 0
.PHONY: kwok-pods
kwok-pods:
	@cd scripts && KWOK_DEFAULT_NAMESPACE_PODS=$(KWOK_DEFAULT_NAMESPACE_PODS) CLUSTER_NAME=$(CLUSTER_NAME) ./create-kwok-pods.sh $(POD_COUNT)

.PHONY: kwok-resource-usage
kwok-resource-usage:
	@cd scripts && CLUSTER_NAME=$(CLUSTER_NAME) ./apply-kwok-resource-usage.sh

.PHONY: kwok-annotate-nodes
kwok-annotate-nodes:
	@cd scripts && CLUSTER_NAME=$(CLUSTER_NAME) ./annotate-kwok-nodes.sh

.PHONY: kwok-cluster-workloads
kwok-cluster-workloads:
	@cd scripts && CLUSTER_NAME=$(CLUSTER_NAME) ./apply-kwok-cluster-workloads.sh

.PHONY: kwok-setup
kwok-setup:
	@$(MAKE) kwok-nodes NODE_COUNT=$(NODE_COUNT) CLUSTER_NAME=$(CLUSTER_NAME)
	@KWOK_DEFAULT_NAMESPACE_PODS=$(KWOK_DEFAULT_NAMESPACE_PODS) $(MAKE) kwok-pods POD_COUNT=$(POD_COUNT) CLUSTER_NAME=$(CLUSTER_NAME)
	@$(MAKE) kwok-resource-usage CLUSTER_NAME=$(CLUSTER_NAME)
	@$(MAKE) kwok-annotate-nodes CLUSTER_NAME=$(CLUSTER_NAME)
	@$(MAKE) kwok-cluster-workloads CLUSTER_NAME=$(CLUSTER_NAME)

.PHONY: clean-dashboards
clean-dashboards:
	rm -f $(OUT_DIR)/*.json*
	rm -f $(OUT_DIR)/.dashboards-generated

.PHONY: clean-rules
clean-rules:
	rm -f $(RULES_OUT_DIR)/prometheus_alerts.yaml

.PHONY: generate
generate: $(OUT_DIR)/.dashboards-generated $(RULES_OUT_DIR)/prometheus_alerts.yaml

$(JSONNET_VENDOR): $(JB_BIN) jsonnetfile.json
	$(JB_BIN) install

$(BIN_DIR):
	mkdir -p $(BIN_DIR)

$(TOOLING): scripts/tools.go scripts/go.mod scripts/go.sum | $(BIN_DIR)
	@echo Installing tools from scripts/tools.go
	@cd scripts && go list -e -mod=mod -tags tools -f '{{ range .Imports }}{{ printf "%s\n" .}}{{end}}' ./ | xargs -tI % go build -mod=mod -o $(BIN_DIR) %

$(MIXTOOL_BIN): | $(BIN_DIR)
	@echo "Installing mixtool $(MIXTOOL_VERSION)"
	@tmp=$$(mktemp -d) && \
		GOBIN=$$tmp go install github.com/monitoring-mixins/mixtool/cmd/mixtool@$(MIXTOOL_VERSION) && \
		mv $$tmp/mixtool $@

# Install dashboard-linter from the precompiled release (upstream-recommended path).
# Verifies the archive against the published checksums.txt before extracting.
$(GRAFANA_DASHBOARD_LINTER_BIN): | $(BIN_DIR)
	@echo "Installing dashboard-linter v$(GRAFANA_DASHBOARD_LINTER_VERSION) ($(HOST_OS)_$(HOST_ARCH))"
	@tmp=$$(mktemp -d) && \
		curl -sSfL "$(DASHBOARD_LINTER_BASE_URL)/$(DASHBOARD_LINTER_TARBALL)" -o "$$tmp/$(DASHBOARD_LINTER_TARBALL)" && \
		curl -sSfL "$(DASHBOARD_LINTER_BASE_URL)/checksums.txt" -o "$$tmp/checksums.txt" && \
		(cd "$$tmp" && grep " $(DASHBOARD_LINTER_TARBALL)$$" checksums.txt | shasum -a 256 -c -) && \
		tar -xzf "$$tmp/$(DASHBOARD_LINTER_TARBALL)" -C "$$tmp" dashboard-linter && \
		mv "$$tmp/dashboard-linter" $(GRAFANA_DASHBOARD_LINTER_BIN) && \
		rm -rf "$$tmp"

# Install promtool from the precompiled Prometheus release.
# Verifies the archive against the published sha256sums.txt before extracting.
$(PROMTOOL_BIN): | $(BIN_DIR)
	@echo "Installing promtool v$(PROMETHEUS_VERSION) ($(HOST_OS)_$(HOST_ARCH))"
	@tmp=$$(mktemp -d) && \
		curl -sSfL "$(PROMETHEUS_BASE_URL)/$(PROMETHEUS_TARBALL)" -o "$$tmp/$(PROMETHEUS_TARBALL)" && \
		curl -sSfL "$(PROMETHEUS_BASE_URL)/sha256sums.txt" -o "$$tmp/sha256sums.txt" && \
		(cd "$$tmp" && grep " $(PROMETHEUS_TARBALL)$$" sha256sums.txt | shasum -a 256 -c -) && \
		tar -xzf "$$tmp/$(PROMETHEUS_TARBALL)" -C "$$tmp" --strip-components=1 \
			prometheus-$(PROMETHEUS_VERSION).$(HOST_OS)-$(HOST_ARCH)/promtool && \
		mv "$$tmp/promtool" $(PROMTOOL_BIN) && \
		rm -rf "$$tmp"

.PHONY: fmt
fmt: jsonnet-fmt

.PHONY: jsonnet-fmt
jsonnet-fmt: $(JSONNETFMT_BIN)
	@find . -name 'vendor' -prune -o -name '*.libsonnet' -print -o -name '*.jsonnet' -print | \
		xargs -n 1 -- $(JSONNETFMT_BIN) $(JSONNETFMT_ARGS) -i

$(OUT_DIR)/.dashboards-generated: $(JSONNET_BIN) $(JSONNET_VENDOR) $(JSONNET_SOURCES)
	@mkdir -p $(OUT_DIR)
	@$(JSONNET_BIN) -J vendor -m $(OUT_DIR) lib/dashboards.jsonnet
	@touch $@

$(RULES_OUT_DIR)/prometheus_alerts.yaml: $(JSONNET_BIN) $(JSONNET_VENDOR) $(JSONNET_SOURCES)
	@mkdir -p $(RULES_OUT_DIR)
	@$(JSONNET_BIN) -J vendor -S -m $(RULES_OUT_DIR) lib/alerts.jsonnet
	@touch $@

.PHONY: lint
lint: jsonnet-lint dashboards-lint mixtool-lint

.PHONY: mixtool-lint
mixtool-lint: $(MIXTOOL_BIN) $(JSONNET_VENDOR)
	@$(MIXTOOL_BIN) lint -J vendor mixin.libsonnet

.PHONY: jsonnet-lint
jsonnet-lint: $(JSONNETLINT_BIN) $(JSONNET_VENDOR)
	@find . -name 'vendor' -prune -o -name '*.libsonnet' -print -o -name '*.jsonnet' -print | \
		xargs -n 1 -- $(JSONNETLINT_BIN) -J vendor

$(OUT_DIR)/.lint: $(OUT_DIR)/.dashboards-generated
	@cp .lint $@

.PHONY: dashboards-lint
dashboards-lint: $(GRAFANA_DASHBOARD_LINTER_BIN) $(OUT_DIR)/.lint
	# Replace $$interval:$$resolution var with $$__rate_interval to make dashboard-linter happy.
	@sed -i -e 's/$$interval:$$resolution/$$__rate_interval/g' $(OUT_DIR)/*.json
	@find $(OUT_DIR) -name '*.json' -print0 | xargs -n 1 -0 $(GRAFANA_DASHBOARD_LINTER_BIN) lint --strict

.PHONY: test
test: test-jsonnet test-jsonnet-errors test-alerts test-workload-queries test-workload-info

JSONNET_TESTS = $(wildcard tests/jsonnet/*_test.libsonnet)

.PHONY: test-jsonnet
test-jsonnet: $(JSONNET_BIN) $(JSONNET_VENDOR)
	@echo "Running jsonnet query tests..."
	@for f in $(JSONNET_TESTS); do $(JSONNET_BIN) -J vendor $$f || exit 1; done
	@$(JSONNET_BIN) -J vendor lib/dashboards.jsonnet > /dev/null
	@echo "All tests passed!"

JSONNET_ERROR_TESTS = $(wildcard tests/jsonnet/errors/*_test.libsonnet)

.PHONY: test-jsonnet-errors
test-jsonnet-errors: $(JSONNET_BIN) $(JSONNET_VENDOR)
	@echo "Running jsonnet error tests..."
	@for file in $(JSONNET_ERROR_TESTS); do \
		want=$$(sed -n 's|^// expect: ||p' $$file); \
		if [ -z "$$want" ]; then \
			echo "FAIL: $$file has no '// expect: <error substring>' line"; exit 1; \
		fi; \
		if out=$$($(JSONNET_BIN) -J vendor $$file 2>&1); then \
			echo "FAIL: $$file evaluated cleanly, expected an assert"; exit 1; \
		fi; \
		case "$$out" in \
			*"$$want"*) echo "PASS: $$file asserts with '$$want'" ;; \
			*) echo "FAIL: $$file wrong error"; echo "  want: $$want"; echo "  got:  $$out"; exit 1 ;; \
		esac; \
	done
	@echo "All error tests passed!"

.PHONY: test-alerts
test-alerts: $(PROMTOOL_BIN) $(RULES_OUT_DIR)/prometheus_alerts.yaml
	@echo "Checking alert rules..."
	@$(PROMTOOL_BIN) check rules $(RULES_OUT_DIR)/prometheus_alerts.yaml
	@echo "Running alert unit tests..."
	@for t in tests/promtool/*-test.yaml; do $(PROMTOOL_BIN) test rules $$t || exit 1; done

.PHONY: test-workload-queries
test-workload-queries: $(JSONNET_BIN) $(JSONNET_VENDOR) $(PROMTOOL_BIN)
	@echo "Running workload PromQL unit tests..."
	@mkdir -p tmp
	@$(JSONNET_BIN) -J vendor -S tests/promtool/workloads/render_workload_queries_test.jsonnet > tmp/workloads-test.yaml
	@$(PROMTOOL_BIN) test rules tmp/workloads-test.yaml

.PHONY: test-workload-info
test-workload-info: $(JSONNET_BIN) $(JSONNET_VENDOR) $(PROMTOOL_BIN)
	@mkdir -p tmp/workload-info
	@$(JSONNET_BIN) -J vendor -S -m tmp/workload-info tests/promtool/workloads/render_workload_info_queries_test.jsonnet > /dev/null
	@echo "Checking workload dashboard queries (workloadInfoMode: 'targetInfo')..."
	@$(PROMTOOL_BIN) check rules --enable-feature=promql-experimental-functions tmp/workload-info/workload_queries.yaml
	@echo "Running workload PromQL unit tests (workloadInfoMode: 'targetInfo')..."
	@$(PROMTOOL_BIN) test rules --enable-feature=promql-experimental-functions tmp/workload-info/workload-info-test.yaml
