// queries path must match the path in the kubernetes-mixin template
local activePods = import '../../../lib/active_pods.libsonnet';
local grouping = import '../../../lib/grouping.libsonnet';
local podStatus = import '../../../lib/pod_status.libsonnet';
local selectors = import '../../../lib/selectors.libsonnet';
local workloads = import '../../../lib/workloads.libsonnet';
local commonQueries = import './common.libsonnet';
local tsqtsq = import 'github.com/grafana/tsqtsq/jsonnet/promql.libsonnet';

local promql = tsqtsq.promql;

local values = {
  k8s_cluster_name: '${cluster:pipe}',
};

local byNamespace = ['k8s_cluster_name', 'k8s_namespace_name'];

{
  // CPU stat queries
  cpuUtilisation(config):: '0',
  cpuRequestsCommitment(config):: '0',
  cpuLimitsCommitment(config):: '0',

  // CPU usage and namespace queries
  cpuUsageByNamespace(config)::
    commonQueries.rateSumPodLevel('k8s_pod_cpu_time_seconds_total', values, by=byNamespace, config=config),

  podsByNamespace(config):: '0',
  // Distinct active (Pending or Running) workloads per namespace. Deduplicate
  // collector replicas per pod UID before filtering monotonic pod phase so a
  // stale Running series from a replaced collector cannot overcount a finished
  // Job while an old incarnation's Failed sample cannot hide a recreated pod of
  // the same name when k8s_pod_uid is present; then collapse pods to one series
  // per distinct workload and count per namespace.
  workloadsByNamespace(config)::
    local dedupedPhase = promql.max({
      by: grouping.maybeWithGrouping(activePods.podMaxBy + workloads.ownerLabels + ['k8s_pod_uid'], config),
      expr: selectors.selector('k8s_pod_phase', values, config=config),
    });
    local activePhase = promql.lte({
      left: promql.gte({ left: dedupedPhase, right: podStatus.phase.pending }),
      right: podStatus.phase.running,
    });
    local perWorkload = promql.group({
      by: grouping.maybeWithGrouping(byNamespace + ['workload', 'workload_type'], config),
      expr: workloads.labelWorkload(activePhase, config, filterType=false),
    });
    promql.count({
      by: grouping.maybeWithGrouping(byNamespace, config),
      expr: perWorkload,
    }),
  cpuRequestsByNamespace(config):: '0',
  cpuUsageVsRequests(config):: '0',
  cpuLimitsByNamespace(config):: '0',
  cpuUsageVsLimits(config):: '0',

  // Memory stat queries
  memoryUtilisation(config):: '0',
  memoryRequestsCommitment(config):: '0',
  memoryLimitsCommitment(config):: '0',

  // Memory usage and namespace queries
  memoryUsageByNamespace(config)::
    commonQueries.metricSumPodLevel('k8s_pod_memory_working_set_bytes', values, by=byNamespace, config=config),

  memoryRequestsByNamespace(config):: '0',
  memoryUsageVsRequests(config):: '0',
  memoryLimitsByNamespace(config):: '0',
  memoryUsageVsLimits(config):: '0',

  // Network queries
  networkReceiveBandwidth(config):: '0',
  networkTransmitBandwidth(config):: '0',
  networkReceivePackets(config):: '0',
  networkTransmitPackets(config):: '0',
  networkReceivePacketsDropped(config):: '0',
  networkTransmitPacketsDropped(config):: '0',
  avgContainerReceiveBandwidth(config):: '0',
  avgContainerTransmitBandwidth(config):: '0',
  rateOfReceivedPackets(config):: '0',
  rateOfTransmittedPackets(config):: '0',
  rateOfReceivedPacketsDropped(config):: '0',
  rateOfTransmittedPacketsDropped(config):: '0',

  // Storage I/O queries
  iopsReadsWrites(config):: '0',
  throughputReadWrite(config):: '0',
  iopsReads(config):: '0',
  iopsWrites(config):: '0',
  iopsReadsWritesCombined(config):: '0',
  throughputRead(config):: '0',
  throughputWrite(config):: '0',
  throughputReadWriteCombined(config):: '0',
}
