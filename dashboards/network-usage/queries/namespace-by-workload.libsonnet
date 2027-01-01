// queries path must match the path in the kubernetes-mixin template
//
// The bandwidth queries are the ones on Compute Resources / Namespace
// (Workloads), so both dashboards report the same numbers for a workload.
//
// Packet and dropped-packet counts have no OTel equivalent (see
// docs/otel-mapping.md), so those panels return '0'. Upstream's
// host_network="false" filter has no OTel equivalent either, so host-network
// pods show their node's traffic.
local workloadNamespaceQueries = import '../../resources/queries/workload-namespace.libsonnet';

{
  // Current Status table columns (dashboards/network-usage/namespace-by-workload.libsonnet
  // trims the trailing '0' targets)
  currentStatusColumns(config):: [
    self.receiveBandwidth(config),
    self.transmitBandwidth(config),
    self.avgContainerReceiveBandwidth(config),
    self.avgContainerTransmitBandwidth(config),
    '0',
    '0',
    '0',
    '0',
  ],

  receiveBandwidth(config)::
    workloadNamespaceQueries.receiveBandwidth(config),

  transmitBandwidth(config)::
    workloadNamespaceQueries.transmitBandwidth(config),

  // kubeletstats reports network per pod, so these average over pods, not containers.
  avgContainerReceiveBandwidth(config)::
    workloadNamespaceQueries.avgContainerReceiveBandwidth(config),

  avgContainerTransmitBandwidth(config)::
    workloadNamespaceQueries.avgContainerTransmitBandwidth(config),

  rateReceivedPackets(config)::
    '0',

  rateTransmittedPackets(config)::
    '0',

  rateReceivedPacketsDropped(config)::
    '0',

  rateTransmittedPacketsDropped(config)::
    '0',
}
