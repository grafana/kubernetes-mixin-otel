// queries path must match the path in the kubernetes-mixin template
//
// Workload attribution uses a single metric scan per query with chained
// label_replace over OTel's six k8s_<kind>_name owner attributes, then filters
// by $type via `and on (workload_type) allowedTypes`. Unowned pods (bare,
// static, or CRD-owned) have empty workload_type and are omitted.
//
// Packet and dropped-packet counts have no OTel equivalent and return '0'.
local activePods = import '../../../lib/active_pods.libsonnet';
local grouping = import '../../../lib/grouping.libsonnet';
local podStatus = import '../../../lib/pod_status.libsonnet';
local selectors = import '../../../lib/selectors.libsonnet';
local workloads = import '../../../lib/workloads.libsonnet';
local tsqtsq = import 'github.com/grafana/tsqtsq/jsonnet/promql.libsonnet';

local promql = tsqtsq.promql;

local values = {
  k8s_cluster_name: '${cluster:pipe}',
  k8s_namespace_name: '${namespace:pipe}',
};

local byWorkload = ['k8s_cluster_name', 'k8s_namespace_name', 'workload', 'workload_type'];
local podMaxByWithOwners = activePods.podMaxBy + workloads.ownerLabels;
local containerMaxByWithOwners = activePods.containerMaxBy + workloads.ownerLabels;
local quotaMaxBy = ['k8s_cluster_name', 'k8s_namespace_name', 'k8s_resourcequota_name', 'resource'];
local byNamespace = ['k8s_cluster_name', 'k8s_namespace_name'];

local podUsage(metric, useRate, config) =
  local deduped = promql.max({
    by: grouping.maybeWithGrouping(podMaxByWithOwners, config),
    expr: workloads.enrichWithOwners(metric, values, useRate=useRate, config=config),
  });
  promql.sum({
    by: grouping.maybeWithGrouping(byWorkload, config),
    expr: workloads.labelWorkload(deduped, config, filterType=true),
  });

// Deduplicate per container, sum containers per pod, apply activeOnly once on
// the pod-keyed series, then label and sum by workload. activeOnly stays
// unguarded on k8s_pod_phase so container-level requests/limits on
// multi-container pods keep working under workloadInfoMode: 'targetInfo'.
local containerActiveSum(metric, config) =
  local deduped = promql.max({
    by: grouping.maybeWithGrouping(containerMaxByWithOwners, config),
    expr: workloads.enrichWithOwners(metric, values, config=config),
  });
  local perPod = promql.sum({
    by: grouping.maybeWithGrouping(podMaxByWithOwners, config),
    expr: deduped,
  });
  local active = activePods.activeOnly(perPod, values, config);
  promql.sum({
    by: grouping.maybeWithGrouping(byWorkload, config),
    expr: workloads.labelWorkload(active, config, filterType=true),
  });

// ResourceQuota reference lines on the CPU/Memory Usage timeseries panels.
// Deduplicate collector replicas per quota object (scaling millicore metrics to
// cores before taking the namespace minimum), take the tightest quota per
// namespace (Kubernetes enforces the minimum hard limit when multiple quotas
// match), then sum ungrouped across selected namespaces to match the fixed
// `quota - requests` / `quota - limits` legends. Omit scalar() so namespaces
// without a ResourceQuota return an empty vector rather than 0 or NaN.
local quotaDeduped(operator, resourceValue, divisor, config) =
  local resourceAttr = [{ label: 'resource', operator: operator, value: resourceValue }];
  local deduped = promql.max({
    by: quotaMaxBy,
    expr: selectors.selector('k8s_resource_quota_hard_limit', values, attributes=resourceAttr, config=config),
  });
  if divisor != null
  then promql.div({ left: deduped, right: std.toString(divisor) })
  else deduped;

local quotaHardLimit(expr) =
  promql.sum({
    expr: promql.min({
      by: byNamespace,
      expr: expr,
    }),
  });

local podNetworkDeduped(dir, config) =
  local directionAttr = [{ label: 'direction', operator: tsqtsq.MatchingOperator.equal, value: dir }];
  promql.max({
    by: grouping.maybeWithGrouping(activePods.podMaxBy + ['interface'] + workloads.ownerLabels, config),
    expr: workloads.enrichWithOwners(
      'k8s_pod_network_io_bytes_total',
      values,
      attributes=directionAttr,
      useRate=true,
      config=config,
    ),
  });

local networkBandwidthSum(dir, config) =
  promql.mul({
    left: promql.sum({
      by: grouping.maybeWithGrouping(byWorkload, config),
      expr: workloads.labelWorkload(podNetworkDeduped(dir, config), config, filterType=true),
    }),
    right: std.toString(config.units.networkMultiplier),
  });

// kubeletstatsreceiver reports network at pod scope only; preserve k8s_pod_name
// while summing interfaces per pod, then average across pods in each workload.
local networkBandwidthAvgPerPod(dir, config) =
  local perPod = promql.sum({
    by: grouping.maybeWithGrouping(podMaxByWithOwners, config),
    expr: podNetworkDeduped(dir, config),
  });
  promql.mul({
    left: promql.avg({
      by: grouping.maybeWithGrouping(byWorkload, config),
      expr: workloads.labelWorkload(perPod, config, filterType=true),
    }),
    right: std.toString(config.units.networkMultiplier),
  });

{
  // CPU / Memory Queries
  cpuUsage(config)::
    podUsage('k8s_pod_cpu_time_seconds_total', useRate=true, config=config),

  cpuRequests(config)::
    containerActiveSum('k8s_container_cpu_request', config),

  // Deduplicate collector replicas per pod UID before checking `== 2`: pod
  // phases advance monotonically within an incarnation (Pending=1 < Running=2
  // < Succeeded=3 < Failed=4 < Unknown=5), so a stale Running series loses to
  // Succeeded/Failed without letting an old incarnation's Failed sample hide a
  // recreated pod of the same name when k8s_pod_uid is present. Collapse reused
  // pod names before counting so two simultaneously Running UIDs do not double-
  // count a pod. When k8s_pod_uid is absent, grouping on it is a no-op.
  podCount(config)::
    local perUidPhase = promql.max({
      by: grouping.maybeWithGrouping(podMaxByWithOwners + ['k8s_pod_uid'], config),
      expr: workloads.enrichWithOwners('k8s_pod_phase', values, config=config),
    });
    local runningPods = promql.group({
      by: grouping.maybeWithGrouping(podMaxByWithOwners, config),
      expr: promql.eq({
        left: perUidPhase,
        right: podStatus.phase.running,
      }),
    });
    promql.count({
      by: grouping.maybeWithGrouping(byWorkload, config),
      expr: workloads.labelWorkload(runningPods, config, filterType=true),
    }),

  cpuLimits(config)::
    containerActiveSum('k8s_container_cpu_limit', config),

  memUsage(config)::
    podUsage('k8s_pod_memory_working_set_bytes', useRate=false, config=config),

  memRequests(config)::
    containerActiveSum('k8s_container_memory_request_bytes', config),

  memLimits(config)::
    containerActiveSum('k8s_container_memory_limit_bytes', config),

  // Resource Quota Queries: k8sclusterreceiver emits `*.cpu` quotas in
  // millicores (`v.MilliValue()`) and bare `resource="cpu"` in whole cores
  // (`v.Value()`), so normalize requests.cpu before taking the namespace min.
  cpuQuotaRequests(config)::
    quotaHardLimit(
      promql.or({
        left: quotaDeduped(tsqtsq.MatchingOperator.equal, 'requests.cpu', 1000, config),
        right: quotaDeduped(tsqtsq.MatchingOperator.equal, 'cpu', null, config),
      }),
    ),

  cpuQuotaLimits(config)::
    quotaHardLimit(quotaDeduped(tsqtsq.MatchingOperator.equal, 'limits.cpu', 1000, config)),

  memoryQuotaRequests(config)::
    quotaHardLimit(quotaDeduped(tsqtsq.MatchingOperator.regexMatch, '(requests[.])?memory', null, config)),

  memoryQuotaLimits(config)::
    quotaHardLimit(quotaDeduped(tsqtsq.MatchingOperator.equal, 'limits.memory', null, config)),

  // Current Network Usage table columns (packets/drops have no OTel equivalent;
  // dashboards/resources/workload-namespace.libsonnet trims trailing '0' targets)
  networkColumns(config):: [
    self.receiveBandwidth(config),
    self.transmitBandwidth(config),
    '0',
    '0',
    '0',
    '0',
  ],

  // Network TimeSeries Queries
  receiveBandwidth(config)::
    networkBandwidthSum('receive', config),

  transmitBandwidth(config)::
    networkBandwidthSum('transmit', config),

  avgContainerReceiveBandwidth(config)::
    networkBandwidthAvgPerPod('receive', config),

  avgContainerTransmitBandwidth(config)::
    networkBandwidthAvgPerPod('transmit', config),

  rateReceivedPackets(config)::
    '0',

  rateTransmittedPackets(config)::
    '0',

  rateReceivedPacketsDropped(config)::
    '0',

  rateTransmittedPacketsDropped(config)::
    '0',
}
