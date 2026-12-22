// queries path must match the path in the kubernetes-mixin template
//
// The multi-cluster dashboard has no cluster variable, so queries aggregate
// across every cluster. CPU utilisation reads hostmetricsreceiver
// `system.cpu.time`; memory utilisation reads kubeletstatsreceiver node
// memory; pod usage, requests, and limits read kubeletstatsreceiver,
// k8sclusterreceiver, and pod phase metrics.
local activePods = import '../../../lib/active_pods.libsonnet';
local grouping = import '../../../lib/grouping.libsonnet';
local selectors = import '../../../lib/selectors.libsonnet';
local commonQueries = import './common.libsonnet';
local tsqtsq = import 'github.com/grafana/tsqtsq/jsonnet/promql.libsonnet';

local promql = tsqtsq.promql;

// This dashboard's only variable is the datasource; do not add cluster filters.
local values = {};

// Scope generic hostmetrics system.* queries to Kubernetes nodes so
// non-Kubernetes hosts sharing the datasource do not pollute averages, and
// require `state` so producers using another label (such as semconv `cpu_mode`)
// are excluded rather than matching the negative busy-state regex.
local cpuBaseAttributes = [
  { label: 'k8s_cluster_name', operator: tsqtsq.MatchingOperator.notEqual, value: '' },
  { label: 'k8s_node_name', operator: tsqtsq.MatchingOperator.notEqual, value: '' },
  { label: 'state', operator: tsqtsq.MatchingOperator.notEqual, value: '' },
];

// Preserve the cluster label in every table arm so rows stay keyed by cluster
// (and custom.groupingAttributes when configured).
local byCluster = ['k8s_cluster_name'];
local byNode = ['k8s_cluster_name', 'k8s_node_name'];

// Scope global commitments to clusters reporting the corresponding allocatable
// metric so clusters without opt-in allocatable_types_to_report do not inflate
// the numerator. Key the intermediate `and` strictly by k8s_cluster_name so
// pod-only custom.groupingAttributes (absent on node metrics) still match on
// this scalar stat panel, while keeping idle instrumented clusters in the
// denominator.
local commitment(requestMetric, allocatableMetric, config) =
  local activePerCluster = promql.sum({
    by: byCluster,
    expr: promql.max({
      by: grouping.maybeWithGrouping(activePods.containerMaxBy, config),
      expr: activePods.activeOnly(
        selectors.selector(requestMetric, values, config=config),
        values,
        config,
      ),
    }),
  });
  local allocatablePerNode = promql.max({
    by: grouping.maybeWithGrouping(byNode, config),
    expr: selectors.selector(allocatableMetric, values, config=config),
  });
  promql.div({
    left: promql.sum({
      expr: promql.and({
        left: activePerCluster,
        right: promql.sum({
          by: byCluster,
          expr: allocatablePerNode,
        }),
      }),
    }),
    right: promql.sum({
      expr: allocatablePerNode,
    }),
  });

{
  // Highlight stat queries

  // Hostmetrics either pre-sums system.cpu.time across logical CPUs (newer
  // releases) or emits per-CPU series (older releases). Divide busy CPU time
  // by total CPU time across all states per source so both shapes produce a
  // 0-1 ratio without requiring opt-in system.cpu.logical.count. Guard the
  // denominator with `> 0` so a single stalled counter cannot propagate NaN
  // through avg(), then average per node -> per cluster -> globally.
  cpuUtilisation(config)::
    local sumCpuTime(attributes) = promql.sum({
      without: ['state', 'cpu', 'cpu_logical_number'],
      expr: promql.rate({
        expr: selectors.selector(
          'system_cpu_time_seconds_total',
          values,
          cpuBaseAttributes + attributes,
          config=config,
        ),
      }),
    });
    local perSourceUtilisation = promql.div({
      left: sumCpuTime([{ label: 'state', operator: tsqtsq.MatchingOperator.notRegexMatch, value: 'idle|wait|iowait|steal' }]),
      right: promql.gt({
        left: sumCpuTime([]),
        right: 0,
      }),
    });
    local perNodeUtilisation = promql.avg({
      by: byNode,
      expr: perSourceUtilisation,
    });
    promql.avg({
      expr: promql.avg({
        by: byCluster,
        expr: perNodeUtilisation,
      }),
    }),

  cpuRequestsCommitment(config)::
    commitment('k8s_container_cpu_request', 'k8s_node_allocatable_cpu', config),

  cpuLimitsCommitment(config)::
    commitment('k8s_container_cpu_limit', 'k8s_node_allocatable_cpu', config),

  // Kubelet defines AvailableBytes = memory limit - WorkingSetBytes, so
  // working_set + available reconstructs the node memory limit. Pair both
  // metrics per source before deduplicating per node so collector replacement
  // cannot mix maxima from different observations or count unpaired
  // working_set samples without matching availability data.
  memoryUtilisation(config)::
    local nodeBy = grouping.maybeWithGrouping(byNode, config);
    local workingSet = selectors.selector('k8s_node_memory_working_set_bytes', values, config=config);
    local available = selectors.selector('k8s_node_memory_available_bytes', values, config=config);
    promql.div({
      left: promql.sum({
        expr: promql.max({
          by: nodeBy,
          expr: promql.and({ left: workingSet, right: available }),
        }),
      }),
      right: promql.sum({
        expr: promql.max({
          by: nodeBy,
          expr: promql.add({ left: workingSet, right: available }),
        }),
      }),
    }),

  memoryRequestsCommitment(config)::
    commitment('k8s_container_memory_request_bytes', 'k8s_node_allocatable_memory_bytes', config),

  memoryLimitsCommitment(config)::
    commitment('k8s_container_memory_limit_bytes', 'k8s_node_allocatable_memory_bytes', config),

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
