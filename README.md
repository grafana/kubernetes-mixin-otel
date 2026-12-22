# kubernetes-mixin-otel

## Local development

Run the following command to setup a local [k3d](https://k3d.io/stable/) cluster:

```shell
make dev
```

You should see the following output if successful:

```shell
╔═══════════════════════════════════════════════════════════════╗
║             🚀 Development Environment Ready! 🚀              ║
║                                                               ║
║   Run `make dev-port-forward`                                 ║
║   Grafana will be available at http://localhost:3000          ║
║                                                               ║
║   Data will be available in a few minutes.                    ║
║                                                               ║
╚═══════════════════════════════════════════════════════════════╝
```

To delete the cluster, run the following:

```shell
make dev-down
```

## KWOK (lightweight alternative)

For a lightweight simulated cluster (no real containers), use [KWOK](https://kwok.sigs.k8s.io/):

```shell
make kwok
```

This creates a simulated Kubernetes cluster with fake nodes/pods (default: 50 nodes, 200 pods), useful for testing dashboard queries without heavy resource usage. Grafana will be available at http://localhost:3001.

Optionally customize the cluster size:

```shell
make kwok NODE_COUNT=100 POD_COUNT=500
```

Enable [Beyla](https://grafana.com/docs/beyla/latest/) for auto-instrumentation tracing (traces the real Docker containers):

```shell
make kwok ENABLE_BEYLA=true
```

To delete the KWOK environment:

```shell
make kwok-down
```

## Configuration

Install with `jb install github.com/grafana/kubernetes-mixin-otel`, then override `_config` when importing `mixin.libsonnet`:

```jsonnet
local mixin = import 'github.com/grafana/kubernetes-mixin-otel/mixin.libsonnet';

(mixin {
  _config+:: {
    custom+: {
      attributes: [{ label: 'env', operator: '=', value: 'prod' }],
    },
  },
}).grafanaDashboards
```

Use `.prometheusAlerts` for the alert rules.

`custom.attributes` — `{label, operator, value}` matchers added to the label selectors of every panel query, variable dropdown query and alert rule. The label must not be one the query already matches — a dashboard variable such as `k8s_namespace_name`, or a query-specific attribute such as `direction`; that fails the build.

Only use an attribute present on metrics from **both** the daemonset and deployment collector pipelines. Some panels (e.g. usage-vs-requests ratios) join a metric from each; if the attribute is missing on one side, that side returns no data and the whole panel goes blank.

`custom.groupingAttributes` — label names added to the `by (...)` clause of every panel query, so each panel breaks out one series per value:

```jsonnet
custom+: {
  groupingAttributes: ['custom_env'],
},
```

The attribute has to exist as a Prometheus label on the metrics. If you ingest through Prometheus's OTLP endpoint, a resource attribute does not become a label — it lands in `target_info`. Either promote it with [`otlp.promote_resource_attributes`](https://prometheus.io/docs/guides/opentelemetry/#promoting-resource-attributes), or copy it onto datapoints in your collector. Grouping by a label that does not exist yields one unlabelled series per panel, and no error.

Single-value stat panels are unaffected: they aggregate without a `by` clause, and grouping is not applied to them.

`resourceQuotaAlmostFullPercent` (default `90`) — the fill level at which `K8sResourceQuotaAlmostFull` fires. Lower it for large namespaces where 90% still leaves meaningful headroom, or raise it for small ones where routine churn crosses 90% constantly:

```jsonnet
_config+:: {
  resourceQuotaAlmostFullPercent: 75,
},
```

`resourceQuotaTotalOvercommitFactor` (default `1.5`) — how many times the cluster's allocatable CPU or memory the namespaces' request quotas may add up to before `K8sCPUQuotaOvercommit` and `K8sMemoryQuotaOvercommit` fire. Raise it if you deliberately overcommit quotas:

```jsonnet
_config+:: {
  resourceQuotaTotalOvercommitFactor: 2,
},
```

`resourceQuotaPodFitResources` (default `['pods', 'requests.cpu', 'requests.memory', 'limits.cpu', 'limits.memory']`) — which quota resources `K8sResourceQuotaBlocksLargestPod` and `K8sResourceQuotaBlocksSmallestPod` compare against active (Pending or Running) pods in the namespace. Each non-`pods` entry adds one branch to both alerts, while `pods` adds a branch only to `K8sResourceQuotaBlocksSmallestPod`, so trim the list to the resources your quotas actually set:

```jsonnet
_config+:: {
  resourceQuotaPodFitResources: ['pods', 'requests.cpu'],
},
```

Set it to `[]` to drop both alerts entirely. `pods` is restricted to the smallest-pod alert because a count quota has no largest-versus-smallest distinction.

`containerMemoryNearLimitPercent` (default `90`) — the share of its memory limit a container must use for 15 minutes before `K8sContainerMemoryNearLimit` fires:

```jsonnet
_config+:: {
  containerMemoryNearLimitPercent: 85,
},
```

`containerOOMKilledWindow` (default `'15m'`) — how long `K8sContainerOOMKilled` keeps firing after a container is OOM-killed and restarted. Use a PromQL duration such as `'30m'` or `'1h'`:

```jsonnet
_config+:: {
  containerOOMKilledWindow: '30m',
},
```

`nodeEvictionRateThreshold` (default `0`) — evictions per second a node must exceed over 15 minutes before `K8sNodeEviction` fires. The default fires on any eviction; raise it to tolerate occasional ones, for example `0.01` fires above 9 evictions in 15 minutes:

```jsonnet
_config+:: {
  nodeEvictionRateThreshold: 0.01,
},
```

`nodeInfoMode` (default `'off'`, experimental) — selects how pod and container metrics are attributed to their node. Currently supports `'off'` (read `k8s_node_name` directly from pod/container datapoints) and `'targetInfo'` (resolve `k8s_node_name` from `target_info` via the `instance!=""`-guarded PromQL `info()` mode instead of copying or promoting `k8s.node.name` onto every pod and container datapoint, reducing collector configuration and series label duplication). A future mode for native metadata ("own mode") will be added as a separate enum value without breaking `'targetInfo'` configs. `'targetInfo'` is not yet a complete replacement for copied `k8s_node_name` on clusters with multi-container pods (see limitations below). Applies to `K8sNodeEviction`, `K8sNodeTooManyPods`, **Compute Resources / Node (Pods)**, and **Compute Resources / Nodes Overview** (node-scoped metrics such as `k8s_node_condition_*`, `k8s_node_allocatable_*`, `system_cpu_logical_count`, and `system_memory_limit_bytes` still keep `k8s_node_name` as their identity):

```jsonnet
_config+:: {
  nodeInfoMode: 'targetInfo',
},
```

Requirements and limitations:

- **Experimental PromQL flag required:** Prometheus or Mimir must enable `promql-experimental-functions` (for example `--enable-feature=promql-experimental-functions` in Prometheus, or `info` in Mimir's `enabled_promql_experimental_functions`). Loading the generated alert rules on a backend without this flag fails the entire rule group. `grafana/dashboard-linter` does not yet enable experimental PromQL functions, so linting dashboards rendered with `nodeInfoMode: 'targetInfo'` requires excluding `target-promql-rule` (or validating PromQL via `promtool check rules --enable-feature=promql-experimental-functions`).
- **Upstream `info()` prerequisites:** Single-container pods collected with `k8s_cluster` and `kubeletstats` emit multiple same-timestamp `target_info` series sharing `(job, instance)` that agree on `k8s_node_name`; backends need agreeing-duplicate `info()` support ([prometheus/prometheus#20814](https://github.com/prometheus/prometheus/pull/20814), [grafana/mimir#17707](https://github.com/grafana/mimir/pull/17707)). **Node (Pods)** also benefits from `info()` filter pushdown ([prometheus/prometheus#20702](https://github.com/prometheus/prometheus/pull/20702), [grafana/mimir#17645](https://github.com/grafana/mimir/pull/17645)) to avoid scanning every pod/container usage, request, and limit series in the cluster before filtering to `$node` (`activeOnly`'s `k8s_pod_phase` check intentionally stays scoped to `$cluster` to avoid redundant `info()` calls and preserve container requests/limits for multi-container pods).
- **Service identity & multi-container pods:** OTLP translation only emits `target_info` for resources with `service.name` or `service.instance.id` (enabled by the OTel Collector Helm chart's `kubernetesAttributes` preset; the KWOK collector config does not extract `service.*`). Under that preset, pod-level metrics (`k8s_pod_*`) on multi-container pods lack `service.instance.id` (`instance=""`), so `info()` is guarded by `instance!=""` to prevent cross-pod collisions. As a result, multi-container pods are **omitted** from `K8sNodeTooManyPods` (undercounting pods per node), **Nodes Overview** per-node utilization (underreporting relative to the cluster totals on the same dashboard), and **Node (Pods)** pod usage/ratio panels (leaving usage/ratio cells blank in Quota tables while container-level request/limit columns still populate via per-container `instance`). `K8sNodeEviction` instead passes `instance=""` and unmatched pods through unattributed via `or`; because they share an empty `k8s_node_name`, `count by (k8s_cluster_name, k8s_node_name)` groups all unattributed evictions in a cluster into one bucket, which can trip a per-node `nodeEvictionRateThreshold > 0` across scattered nodes. Native metadata ("own mode") removes this `(job, instance)` limitation once available.
- **Multi-cluster `(job, instance)` uniqueness:** `info()` matches `target_info` by `(job, instance)` alone, not `k8s_cluster_name`. If multiple clusters in the same backend share identical `(job, instance)` pairs (for example identically named StatefulSet pods), they can collide in `target_info`.
- **Long time ranges:** `info(rate(...[$__rate_interval]), ...)` looks up `target_info` at the evaluation step (default 5m lookback) rather than across `$__rate_interval`. On zoomed-out ranges where `$__rate_interval` exceeds the lookback window, short-lived pods that terminated before the lookback window are dropped from CPU rate panels.
- **Migration order:** `info()` preserves an existing `k8s_node_name` label only on base series that match `target_info`; it does not fall back to a datapoint's `k8s_node_name` when `target_info` is missing (those series are dropped by **Node (Pods)**, **Nodes Overview**, and `K8sNodeTooManyPods`). On clusters with single-container pods only: (1) deploy the backend `info()` prerequisites and confirm `target_info` is emitted with `k8s_node_name` and `instance!=""`, (2) set `nodeInfoMode: 'targetInfo'` and verify dashboards and alerts, and (3) remove `k8s.node.name` from the collector's datapoint-copying transform on pod and container metrics. On clusters with multi-container pods, keep `nodeInfoMode: 'off'` (along with `k8s.node.name` on pod and container datapoints) until native metadata ("own mode") removes the `(job, instance)` limitation or an unguarded mode is available — setting `nodeInfoMode: 'targetInfo'` drops multi-container `k8s_pod_*` metrics immediately via `instance!=""` even while `k8s.node.name` is still copied onto datapoints.

## Architecture

For detailed architecture diagrams and setup options (k3d vs KWOK), see [scripts/README.md](scripts/README.md).

## Releases

Push a `vX.Y.Z` tag from `main` to publish a GitHub release. The workflow runs `make test`, then attaches `kubernetes-mixin-otel.zip` containing the generated dashboards and alerts. Tags with a `-` suffix (for example `v1.0.0-rc1`) are published as prereleases.

```bash
git tag -s -a v0.1.0 -m "v0.1.0" && git push origin v0.1.0
```

PR titles must follow `type: description` or `type(scope): description`; the [PR title workflow](.github/workflows/pr-title.yaml) rejects other titles. [`scripts/release-notes.sh`](scripts/release-notes.sh) builds the release notes from the merged PR titles since the previous tag:

| Title | Section |
| --- | --- |
| scope `security` | Security |
| `feat:` | Features |
| `fix:` | Bug fixes |
| `docs:` | Documentation |
| scope `deps` | Dependencies |
| any other type | omitted from the notes |
