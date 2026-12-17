// queries path must match the path in the kubernetes-mixin template
//
// The multi-cluster dashboard has no cluster variable, so queries aggregate
// across every cluster. CPU utilisation reads hostmetricsreceiver
// `system.cpu.time` and `system.cpu.logical.count`; memory utilisation reads
// kubeletstatsreceiver node memory; pod usage, requests, and limits read
// kubeletstatsreceiver, k8sclusterreceiver, and pod phase metrics.
local commonQueries = import './common.libsonnet';
local grouping = import '../../../lib/grouping.libsonnet';
local selectors = import '../../../lib/selectors.libsonnet';
local tsqtsq = import 'github.com/grafana/tsqtsq/jsonnet/promql.libsonnet';

local promql = tsqtsq.promql;

// This dashboard's only variable is the datasource; do not add cluster filters.
local values = {};

// Preserve the cluster label in every table arm so rows stay keyed by cluster
// (and custom.groupingAttributes when configured).
local byCluster = ['k8s_cluster_name'];
local byNode = ['k8s_cluster_name', 'k8s_node_name'];

{
  // Highlight stat queries

  // Hostmetrics either pre-sums system.cpu.time across logical CPUs or emits
  // per-CPU series. Sum the busy states per source and average duplicate
  // sources per node, then normalize by the node's logical CPU count so the
  // result is a 0-1 ratio matching upstream's per-node -> per-cluster ->
  // cross-cluster averages.
  cpuUtilisation(config)::
    local busyCpuPerSource = promql.sum({
      without: ['state', 'cpu', 'cpu_logical_number'],
      expr: promql.rate({
        expr: selectors.selector(
          'system_cpu_time_seconds_total',
          values,
          [{ label: 'state', operator: tsqtsq.MatchingOperator.notRegexMatch, value: 'idle|wait|iowait|steal' }],
          config=config,
        ),
      }),
    });
    local perNodeUtilisation = promql.div({
      left: promql.avg({
        by: grouping.maybeWithGrouping(byNode, config),
        expr: busyCpuPerSource,
      }),
      right: commonQueries.metricSumNodeLevel('system_cpu_logical_count', values, by=byNode, config=config),
    });
    promql.avg({
      expr: promql.avg({
        by: byCluster,
        expr: perNodeUtilisation,
      }),
    }),

  cpuRequestsCommitment(config)::
    promql.div({
      left: commonQueries.metricSumActiveOnly('k8s_container_cpu_request', values, values, config=config),
      right: commonQueries.metricSumNodeLevel('k8s_node_allocatable_cpu', values, config=config),
    }),

  cpuLimitsCommitment(config)::
    promql.div({
      left: commonQueries.metricSumActiveOnly('k8s_container_cpu_limit', values, values, config=config),
      right: commonQueries.metricSumNodeLevel('k8s_node_allocatable_cpu', values, config=config),
    }),

  // Kubelet defines AvailableBytes = memory limit - WorkingSetBytes, so
  // working_set / (working_set + available) equals working_set / limit.
  memoryUtilisation(config)::
    local workingSet = commonQueries.metricSumNodeLevel('k8s_node_memory_working_set_bytes', values, config=config);
    local available = commonQueries.metricSumNodeLevel('k8s_node_memory_available_bytes', values, config=config);
    promql.div({
      left: workingSet,
      right: promql.add({
        left: workingSet,
        right: available,
      }),
    }),

  memoryRequestsCommitment(config)::
    promql.div({
      left: commonQueries.metricSumActiveOnly('k8s_container_memory_request_bytes', values, values, config=config),
      right: commonQueries.metricSumNodeLevel('k8s_node_allocatable_memory_bytes', values, config=config),
    }),

  memoryLimitsCommitment(config)::
    promql.div({
      left: commonQueries.metricSumActiveOnly('k8s_container_memory_limit_bytes', values, values, config=config),
      right: commonQueries.metricSumNodeLevel('k8s_node_allocatable_memory_bytes', values, config=config),
    }),

  // CPU Usage / Quota
  cpuUsageByCluster(config)::
    commonQueries.rateSumPodLevel('k8s_pod_cpu_time_seconds_total', values, by=byCluster, config=config),

  cpuRequestsByCluster(config)::
    commonQueries.metricSumActiveOnly('k8s_container_cpu_request', values, values, by=byCluster, config=config),

  // Ratios divide the same per-cluster aggregate sums the table displays.
  cpuUsageVsRequests(config)::
    local cpuUsage = self.cpuUsageByCluster(config);
    local cpuRequests = self.cpuRequestsByCluster(config);
    promql.div({
      left: cpuUsage,
      right: cpuRequests,
    }),

  cpuLimitsByCluster(config)::
    commonQueries.metricSumActiveOnly('k8s_container_cpu_limit', values, values, by=byCluster, config=config),

  cpuUsageVsLimits(config)::
    local cpuUsage = self.cpuUsageByCluster(config);
    local cpuLimits = self.cpuLimitsByCluster(config);
    promql.div({
      left: cpuUsage,
      right: cpuLimits,
    }),

  // Memory Usage / Quota
  // Upstream's "w/o cache" panel reads container_memory_rss; match it with
  // k8s_pod_memory_rss_bytes rather than working set.
  memoryUsageByCluster(config)::
    commonQueries.metricSumPodLevel('k8s_pod_memory_rss_bytes', values, by=byCluster, config=config),

  memoryRequestsByCluster(config)::
    commonQueries.metricSumActiveOnly('k8s_container_memory_request_bytes', values, values, by=byCluster, config=config),

  memoryUsageVsRequests(config)::
    local memoryUsage = self.memoryUsageByCluster(config);
    local memoryRequests = self.memoryRequestsByCluster(config);
    promql.div({
      left: memoryUsage,
      right: memoryRequests,
    }),

  memoryLimitsByCluster(config)::
    commonQueries.metricSumActiveOnly('k8s_container_memory_limit_bytes', values, values, by=byCluster, config=config),

  memoryUsageVsLimits(config)::
    local memoryUsage = self.memoryUsageByCluster(config);
    local memoryLimits = self.memoryLimitsByCluster(config);
    promql.div({
      left: memoryUsage,
      right: memoryLimits,
    }),
}
