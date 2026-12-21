// queries path must match the path in the kubernetes-mixin template
//
// Workload queries filter by $workload, so each query uses workloads.filterByWorkload
// to push `k8s_<kind>_name=~"${workload}"` directly into each of the six
// owner-kind TSDB vector selectors and gates each branch on $type.
//
// Average per-container network bandwidth and packet/drop counts have no OTel
// equivalent at pod scope and return '0'.
local activePods = import '../../../lib/active_pods.libsonnet';
local grouping = import '../../../lib/grouping.libsonnet';
local selectors = import '../../../lib/selectors.libsonnet';
local workloads = import '../../../lib/workloads.libsonnet';
local tsqtsq = import 'github.com/grafana/tsqtsq/jsonnet/promql.libsonnet';

local promql = tsqtsq.promql;

local values = {
  k8s_cluster_name: '${cluster:pipe}',
  k8s_namespace_name: '${namespace:pipe}',
};

local byPod = ['k8s_cluster_name', 'k8s_namespace_name', 'k8s_pod_name'];

local podUsage(metric, useRate, config) =
  workloads.filterByWorkload(
    function(ownerAttributes)
      local raw = selectors.selector(metric, values, attributes=ownerAttributes, config=config);
      local expr = if useRate then promql.rate({ expr: raw }) else raw;
      promql.sum({
        by: grouping.maybeWithGrouping(byPod, config),
        expr: promql.max({
          by: grouping.maybeWithGrouping(activePods.podMaxBy, config),
          expr: expr,
        }),
      }),
    config,
  );

// Fold the six pod-keyed branches first, then apply activeOnly once outside
// the union so k8s_pod_phase is scanned twice instead of twelve times per query.
local containerActiveSum(metric, config) =
  activePods.activeOnly(
    workloads.filterByWorkload(
      function(ownerAttributes)
        promql.sum({
          by: grouping.maybeWithGrouping(byPod, config),
          expr: promql.max({
            by: grouping.maybeWithGrouping(activePods.containerMaxBy, config),
            expr: selectors.selector(metric, values, attributes=ownerAttributes, config=config),
          }),
        }),
      config,
    ),
    values,
    config,
  );

local podNetworkBandwidth(dir, config) =
  local directionAttr = [{ label: 'direction', operator: tsqtsq.MatchingOperator.equal, value: dir }];
  promql.mul({
    left: workloads.filterByWorkload(
      function(ownerAttributes)
        promql.sum({
          by: grouping.maybeWithGrouping(byPod, config),
          expr: promql.max({
            by: grouping.maybeWithGrouping(activePods.podMaxBy + ['interface'], config),
            expr: promql.rate({
              expr: selectors.selector(
                'k8s_pod_network_io_bytes_total',
                values,
                attributes=directionAttr + ownerAttributes,
                config=config,
              ),
            }),
          }),
        }),
      config,
    ),
    right: std.toString(config.units.networkMultiplier),
  });

{
  // CPU / Memory Queries
  cpuUsage(config)::
    podUsage('k8s_pod_cpu_time_seconds_total', useRate=true, config=config),

  cpuRequests(config)::
    containerActiveSum('k8s_container_cpu_request', config),

  cpuLimits(config)::
    containerActiveSum('k8s_container_cpu_limit', config),

  memUsage(config)::
    podUsage('k8s_pod_memory_working_set_bytes', useRate=false, config=config),

  memRequests(config)::
    containerActiveSum('k8s_container_memory_request_bytes', config),

  memLimits(config)::
    containerActiveSum('k8s_container_memory_limit_bytes', config),

  // Current Network Usage table columns (packets/drops have no OTel equivalent;
  // dashboards/resources/workload.libsonnet trims trailing '0' targets)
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
    podNetworkBandwidth('receive', config),

  transmitBandwidth(config)::
    podNetworkBandwidth('transmit', config),

  // kubeletstatsreceiver exposes network at pod level only, so averaging across
  // containers inside a pod is not possible.
  avgContainerReceiveBandwidth(config)::
    '0',

  avgContainerTransmitBandwidth(config)::
    '0',

  rateReceivedPackets(config)::
    '0',

  rateTransmittedPackets(config)::
    '0',

  rateReceivedPacketsDropped(config)::
    '0',

  rateTransmittedPacketsDropped(config)::
    '0',
}
