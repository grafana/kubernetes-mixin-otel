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

Single-value stat panels are unaffected: they aggregate without a `by` clause, and grouping is not applied to them. The synthetic `workload` and `workload_type` labels are reserved by the workload dashboards and cannot be added to `custom.groupingAttributes`.

`usePascalCaseForWorkloadTypeLabelValues` (default `false`) — inherited from upstream `kubernetes-mixin`; set to `true` to emit PascalCase `workload_type` values (`Deployment`, `ReplicaSet`, `StatefulSet`, `DaemonSet`, `CronJob`, `Job`) instead of lowercase on the workload dashboards. Workload attribution relies on the six `k8s.<kind>.name` resource attributes promoted or copied onto metrics from both collectors (and opt-in `k8s.resource_quota.hard_limit` plus `k8s.resourcequota.name` for namespace quota reference lines); see [docs/otel-mapping.md](docs/otel-mapping.md).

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

`workloadInfoMode` (default `'off'`, experimental) — selects how pod and container workload queries resolve OTel's six `k8s_<kind>_name` owner labels (`deployment`, `replicaset`, `statefulset`, `daemonset`, `job`, `cronjob`). Currently supports `'off'` (read `k8s_<kind>_name` directly from pod/container datapoints) and `'targetInfo'` (resolve `k8s_<kind>_name` from `target_info` via the `instance!=""`-guarded PromQL `info()` mode instead of promoting or copying all six owner attributes onto every datapoint). A future mode for native metadata ("own mode") will be added as a separate enum value without breaking `'targetInfo'` configs. `'targetInfo'` is not yet a complete replacement for promoted owner labels on clusters with multi-container pods (see limitations below). Applies to **Compute Resources / Namespace (Workloads)**, **Compute Resources / Workload** (including its `$workload` variable), and **Compute Resources / Cluster** (`Workloads` column); namespace-scoped `ResourceQuota` reference lines are unaffected:

```jsonnet
_config+:: {
  workloadInfoMode: 'targetInfo',
},
```

Requirements and limitations:

- **Experimental PromQL flag required:** Prometheus or Mimir must enable `promql-experimental-functions` (for example `--enable-feature=promql-experimental-functions` in Prometheus, or `info` in Mimir's `enabled_promql_experimental_functions`). `grafana/dashboard-linter` does not yet enable experimental PromQL functions, so linting dashboards rendered with `workloadInfoMode: 'targetInfo'` requires excluding `target-promql-rule` (or validating PromQL via `promtool check rules --enable-feature=promql-experimental-functions`).
- **Upstream `info()` prerequisites & collector parity:** Single-container pods collected with `k8s_cluster` and `kubeletstats` emit multiple same-timestamp `target_info` series sharing `(job, instance)`; backends need agreeing-duplicate `info()` support ([prometheus/prometheus#20814](https://github.com/prometheus/prometheus/pull/20814), [grafana/mimir#17707](https://github.com/grafana/mimir/pull/17707)), and both DaemonSet and Deployment collectors must extract identical `k8s.<kind>.name` metadata so same-pod `target_info` series agree on owner labels (without agreeing-duplicates, an unselected kind branch in **Workload** can also fail a query if a same-named workload of another kind has duplicate `target_info`, because `and on ()` does not short-circuit `info()`). **Workload** also benefits from `info()` filter pushdown ([prometheus/prometheus#20702](https://github.com/prometheus/prometheus/pull/20702), [grafana/mimir#17645](https://github.com/grafana/mimir/pull/17645)) to avoid scanning every pod/container series in the namespace across all six branches (`activeOnly`'s `k8s_pod_phase` check intentionally stays unguarded so container-level requests/limits on multi-container pods survive without redundant `info()` calls).
- **Service identity & multi-container pods:** OTLP translation only emits `target_info` for resources with `service.name` or `service.instance.id` (enabled by the OTel Collector Helm chart's `kubernetesAttributes` preset; the KWOK collector config does not extract `service.*`). Under that preset, pod-level metrics (`k8s_pod_*`) on multi-container pods lack `service.instance.id` (`instance=""`), so `info()` is guarded by `instance!=""` to prevent cross-pod collisions. As a result, multi-container pods are **omitted** from `k8s_pod_*` queries (`Running Pods`, pod CPU/memory usage, ratios, network panels, `$workload` dropdown, and **Cluster** `Workloads`), while container-level requests and limits (`k8s_container_*`) still populate via per-container `instance`. On **Namespace (Workloads)**, multi-container-only workloads still render a Quota table row (from Requests/Limits) with blank `Running Pods`, usage, and ratio cells, and their `Workload` drill-down link targets a `$workload` dropdown (`allowCustom: false`) that omits them; on **Cluster**, `Workloads` undercounts mixed namespaces (and is blank for multi-container-only namespaces) while `CPU Usage` and `Memory Usage` still include those pods. Native metadata ("own mode") removes this `(job, instance)` limitation once available.
- **Multi-cluster `(job, instance)` uniqueness:** `info()` matches `target_info` by `(job, instance)` alone, not `k8s_cluster_name`. Workloads with deterministic pod names across clusters — especially StatefulSets (`<sts>-0`, whose default `service.instance.id` omits `k8s.cluster.name`) — can collide in `target_info` even when `k8s_cluster_name` is filtered: without agreeing-duplicates any differing `target_info` label (including `k8s_cluster_name`) fails the query, and with agreeing-duplicates collisions still fail whenever clusters disagree on any requested owner label.
- **Long time ranges & collector rollouts:** `info(rate(...[$__rate_interval]), ...)` looks up `target_info` at the evaluation step (default 5m lookback) rather than across `$__rate_interval`, so on zoomed-out ranges short-lived pods that terminated before the lookback window are dropped from CPU and network rate panels. Monotonic phase deduplication on `Running Pods` and **Cluster** `Workloads` also requires the replacement collector to emit matching `target_info` alongside `k8s_pod_phase`.
- **Migration order:** Prometheus `info()` never overwrites labels already present on a datapoint, while its data-label selectors evaluate against `target_info` only. While owner labels remain promoted on datapoints, missing or owner-less `target_info` passes through on **Namespace (Workloads)** / **Cluster** (via datapoint labels) while dropping on **Workload** (`k8s_<kind>_name!=""` requires `target_info`), and partial `target_info` (e.g. `k8s_replicaset_name` without `k8s_deployment_name`) can attribute a pod to Deployment on **Namespace (Workloads)** while matching it under ReplicaSet on **Workload**. On clusters with single-container pods only: (1) deploy the backend `info()` prerequisites and confirm `target_info` carries all six `k8s_<kind>_name` labels with `instance!=""`, (2) set `workloadInfoMode: 'targetInfo'` and verify **Namespace (Workloads)**, **Workload**, and **Cluster**, and (3) remove `k8s.<kind>.name` from backend OTLP promotion or collector datapoint transforms. On clusters with multi-container pods, keep `workloadInfoMode: 'off'` (with promoted owner labels) until native metadata ("own mode") removes the `(job, instance)` limitation — enabling `'targetInfo'` drops multi-container `k8s_pod_*` series immediately via `instance!=""` even while owner labels remain promoted on datapoints.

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
