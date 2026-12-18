// queries path must match the path in the kubernetes-mixin template
//
// Metrics come from the kubeletstats receiver `pod` metric group, which only
// reports network at pod level, with a `direction` attribute instead of
// separate receive/transmit metrics.
//
// Packet, dropped-packet (see docs/otel-mapping.md) and TCP retransmit counts
// have no OTel equivalent, so those panels return '0'. Upstream's
// host_network="false" filter has no OTel equivalent either, so host-network
// pods show their node's traffic.
local grouping = import '../../../lib/grouping.libsonnet';
local commonQueries = import '../../resources/queries/common.libsonnet';
local tsqtsq = import 'github.com/grafana/tsqtsq/jsonnet/promql.libsonnet';

local promql = tsqtsq.promql;

local values = {
  k8s_cluster_name: '${cluster:pipe}',
};

local direction(value) = [
  { label: 'direction', operator: tsqtsq.MatchingOperator.equal, value: value },
];

// Upstream groups by namespace alone because its cluster variable is
// single-select; ours is multi-select, so same-named namespaces in different
// clusters would be summed into one series.
local namespaceBy = ['k8s_cluster_name', 'k8s_namespace_name'];

local podBandwidth(dir, by, config) =
  commonQueries.rateSumPodNetwork('k8s_pod_network_io_bytes_total', values, by=by, attributes=direction(dir), config=config);

// Upstream reports bandwidth in bits by default (config.units.networkMultiplier).
local scaled(expr, config) =
  promql.mul({ left: expr, right: std.toString(config.units.networkMultiplier) });

local bandwidth(dir, config) =
  scaled(podBandwidth(dir, namespaceBy, config), config);

// Upstream averages cAdvisor's per-pod, per-interface series. Interfaces are
// summed per pod first here, so this is the average pod's bandwidth.
local avgBandwidth(dir, config) =
  scaled(promql.avg({
    by: grouping.maybeWithGrouping(namespaceBy, config),
    expr: podBandwidth(dir, namespaceBy + ['k8s_pod_name'], config),
  }), config);

{
  receiveBandwidth(config)::
    bandwidth('receive', config),

  transmitBandwidth(config)::
    bandwidth('transmit', config),

  avgReceiveBandwidth(config)::
    avgBandwidth('receive', config),

  avgTransmitBandwidth(config)::
    avgBandwidth('transmit', config),

  receivePackets(config)::
    '0',

  transmitPackets(config)::
    '0',

  receivePacketsDropped(config)::
    '0',

  transmitPacketsDropped(config)::
    '0',

  tcpRetransmitRate(config)::
    '0',

  tcpSynRetransmitRate(config)::
    '0',
}
