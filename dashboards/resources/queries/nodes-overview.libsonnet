// queries path must match the path in the kubernetes-mixin template
//
// Allocatable metrics come from k8sclusterreceiver's opt-in
// `allocatable_types_to_report: [cpu, memory]`; per-node utilization reads
// `k8s_node_name` from pod usage series by default, or via PromQL `info()`
// when `nodeInfoMode` is `'targetInfo'`.
local activePods = import '../../../lib/active_pods.libsonnet';
local grouping = import '../../../lib/grouping.libsonnet';
local info = import '../../../lib/info.libsonnet';
local podStatus = import '../../../lib/pod_status.libsonnet';
local selectors = import '../../../lib/selectors.libsonnet';
local commonQueries = import './common.libsonnet';
local tsqtsq = import 'github.com/grafana/tsqtsq/jsonnet/promql.libsonnet';

local promql = tsqtsq.promql;

local values = {
  k8s_cluster_name: '${cluster:pipe}',
};

local nodeMaxBy = ['k8s_cluster_name', 'k8s_node_name'];
local podNodeMaxBy = activePods.podMaxBy + ['k8s_node_name'];
// `$cluster` is multi-select (default All); keep cluster alongside node so
// identically named nodes in different clusters stay separate.
local byNode = nodeMaxBy;

local utilizationPerNode(usageMetric, allocatableMetric, useRate=false, config) =
  local usageExpr = info.enrichWithNode(
    usageMetric,
    values,
    transform=if useRate then function(s) promql.rate({ expr: s }) else null,
    keepUnmatched=false,
    config=config,
  );
  promql.div({
    left: promql.sum({
      by: grouping.maybeWithGrouping(byNode, config),
      expr: promql.max({
        by: grouping.maybeWithGrouping(podNodeMaxBy, config),
        expr: usageExpr,
      }),
    }),
    right: commonQueries.metricSumNodeLevel(allocatableMetric, values, by=byNode, config=config),
  });

{
  // Node & Pod Count
  nodeCount(config)::
    promql.count({
      expr: promql.max({
        by: nodeMaxBy,
        expr: selectors.selector('k8s_node_condition_ready', values, config=config),
      }),
    }),

  // Deduplicate collector replicas per pod UID before checking `== 2`: pod
  // phases advance monotonically within an incarnation (Pending=1 < Running=2
  // < Succeeded=3 < Failed=4 < Unknown=5), so a stale Running series loses to
  // Succeeded/Failed without letting an old incarnation's Failed sample hide a
  // recreated pod of the same name when k8s_pod_uid is present. Collapse reused
  // pod names before counting so two simultaneously Running UIDs do not double-
  // count a pod. When k8s_pod_uid is absent, grouping on it is a no-op.
  podCount(config)::
    local perUidPhase = promql.max({
      by: activePods.podMaxBy + ['k8s_pod_uid'],
      expr: selectors.selector('k8s_pod_phase', values, config=config),
    });
    promql.count({
      expr: promql.group({
        by: activePods.podMaxBy,
        expr: promql.eq({
          left: perUidPhase,
          right: podStatus.phase.running,
        }),
      }),
    }),

  // CPU
  cpuAllocatable(config)::
    commonQueries.metricSumNodeLevel('k8s_node_allocatable_cpu', values, config=config),

  cpuRequests(config)::
    commonQueries.metricSumActiveOnly('k8s_container_cpu_request', values, values, config=config),

  cpuUsage(config)::
    commonQueries.rateSumPodLevel('k8s_pod_cpu_time_seconds_total', values, config=config),

  // Memory
  memoryAllocatable(config)::
    commonQueries.metricSumNodeLevel('k8s_node_allocatable_memory_bytes', values, config=config),

  memoryRequests(config)::
    commonQueries.metricSumActiveOnly('k8s_container_memory_request_bytes', values, values, config=config),

  memoryUsage(config)::
    commonQueries.metricSumPodLevel('k8s_pod_memory_working_set_bytes', values, config=config),

  // Per-node utilisation
  cpuUtilizationPerNode(config)::
    utilizationPerNode('k8s_pod_cpu_time_seconds_total', 'k8s_node_allocatable_cpu', useRate=true, config=config),

  memoryUtilizationPerNode(config)::
    utilizationPerNode('k8s_pod_memory_working_set_bytes', 'k8s_node_allocatable_memory_bytes', useRate=false, config=config),
}
