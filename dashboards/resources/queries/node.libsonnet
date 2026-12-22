// queries path must match the path in the kubernetes-mixin template
//
// Node capacity uses hostmetricsreceiver (`system.cpu.logical.count`,
// `system.memory.limit`); allocatable uses k8sclusterreceiver's opt-in
// `allocatable_types_to_report: [cpu, memory]`; pod usage/requests/limits use
// kubeletstatsreceiver and k8sclusterreceiver, filtering by `k8s_node_name` on
// each series by default or via PromQL `info()` when `nodeInfoMode` is `'targetInfo'`.
// Swap has no OTel receiver equivalent and returns '0'.
local commonQueries = import './common.libsonnet';

// Dashboard variable filters, applied as regex matchers to every query.
local values = {
  k8s_cluster_name: '${cluster:pipe}',
  k8s_node_name: '${node:pipe}',
};

// `$cluster` is multi-select (default All) and pod names are unique only within
// a cluster + namespace; preserve all three so identically named pods across
// clusters or namespaces stay separate and utilization ratios are never summed.
local byPod = ['k8s_cluster_name', 'k8s_namespace_name', 'k8s_pod_name'];

{
  // CPU Queries
  cpuCapacity(config)::
    commonQueries.metricSumNodeLevel('system_cpu_logical_count', values, config=config),

  cpuAllocatable(config)::
    commonQueries.metricSumNodeLevel('k8s_node_allocatable_cpu', values, config=config),

  cpuUsageByPod(config)::
    commonQueries.rateSumPodLevel('k8s_pod_cpu_time_seconds_total', values, by=byPod, config=config),

  // CPU Quota Table Queries
  cpuRequestsByPod(config)::
    commonQueries.metricSumActiveOnly('k8s_container_cpu_request', values, values, by=byPod, config=config),

  cpuUsageVsRequests(config)::
    commonQueries.ratioSumActiveOnlyPodLevel('k8s_pod_cpu_time_seconds_total', 'k8s_container_cpu_request', values, values, by=byPod, useRate=true, config=config),

  cpuLimitsByPod(config)::
    commonQueries.metricSumActiveOnly('k8s_container_cpu_limit', values, values, by=byPod, config=config),

  cpuUsageVsLimits(config)::
    commonQueries.ratioSumActiveOnlyPodLevel('k8s_pod_cpu_time_seconds_total', 'k8s_container_cpu_limit', values, values, by=byPod, useRate=true, config=config),

  // Memory Queries
  memoryCapacity(config)::
    commonQueries.metricSumNodeLevel('system_memory_limit_bytes', values, config=config),

  memoryAllocatable(config)::
    commonQueries.metricSumNodeLevel('k8s_node_allocatable_memory_bytes', values, config=config),

  memoryUsageWSByPod(config)::
    commonQueries.metricSumPodLevel('k8s_pod_memory_working_set_bytes', values, by=byPod, config=config),

  memoryUsageRSSByPod(config)::
    commonQueries.metricSumPodLevel('k8s_pod_memory_rss_bytes', values, by=byPod, config=config),

  // Memory Quota Table Queries
  memoryUsageWSByPodTable(config)::
    self.memoryUsageWSByPod(config),

  memoryRequestsByPod(config)::
    commonQueries.metricSumActiveOnly('k8s_container_memory_request_bytes', values, values, by=byPod, config=config),

  memoryUsageVsRequests(config)::
    commonQueries.ratioSumActiveOnlyPodLevel('k8s_pod_memory_working_set_bytes', 'k8s_container_memory_request_bytes', values, values, by=byPod, config=config),

  memoryLimitsByPod(config)::
    commonQueries.metricSumActiveOnly('k8s_container_memory_limit_bytes', values, values, by=byPod, config=config),

  memoryUsageVsLimits(config)::
    commonQueries.ratioSumActiveOnlyPodLevel('k8s_pod_memory_working_set_bytes', 'k8s_container_memory_limit_bytes', values, values, by=byPod, config=config),

  memoryUsageRSSByPodTable(config)::
    self.memoryUsageRSSByPod(config),

  memoryUsageCacheByPod(config)::
    commonQueries.differenceSumPodLevel('k8s_pod_memory_usage_bytes', 'k8s_pod_memory_rss_bytes', values, by=byPod, config=config),

  // Swap has no OTel receiver equivalent; dashboards/resources/node.libsonnet
  // strips trailing '0' placeholders from merge-transformed tables so this
  // unlabeled scalar does not collapse Grafana's merge key to Time alone.
  memoryUsageSwapByPod(config)::
    '0',
}
