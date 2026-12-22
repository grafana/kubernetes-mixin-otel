local clusterTotal = import '../../dashboards/network-usage/queries/cluster-total.libsonnet';

local config = (import '../../config.libsonnet')._config;

local configWithCustomAttributes = config {
  custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] },
};

local configInBytes = config {
  units+: { network: 'binBps', networkMultiplier: 1 },
};

local sumQueries = ['receiveBandwidth', 'transmitBandwidth'];
local avgQueries = ['avgReceiveBandwidth', 'avgTransmitBandwidth'];
local bandwidthQueries = sumQueries + avgQueries;

{
  testBandwidthHonoursNetworkMultiplier:
    local queries = [clusterTotal[name](configInBytes) for name in bandwidthQueries];
    assert std.all([std.endsWith(q, ' * 1)') for q in queries]) :
           'bandwidth queries must scale by units.networkMultiplier, or the panel unit (bits vs bytes) is off by 8x.\nGot:\n%s' % std.toString(queries);
    'PASS: bandwidth queries honour units.networkMultiplier',

  testQueriesGroupByClusterAndNamespace:
    local sums = [clusterTotal[name](config) for name in sumQueries];
    local avgs = [clusterTotal[name](config) for name in avgQueries];
    assert std.all([std.startsWith(q, '(sum by (k8s_cluster_name, k8s_namespace_name) (') for q in sums])
           && std.all([std.startsWith(q, '(avg by (k8s_cluster_name, k8s_namespace_name) (') for q in avgs]) :
           'the cluster variable is multi-select; grouping by namespace alone sums same-named namespaces from different clusters.\nGot:\n%s' % std.toString(sums + avgs);
    'PASS: queries group by cluster and namespace',

  testAverageIsPerPod:
    local queries = [clusterTotal[name](config) for name in avgQueries];
    assert std.all([std.member(q, '(sum by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name) (') for q in queries]) :
           "interfaces must be summed per pod before averaging, or a pod's idle interfaces drag the average down.\nGot:\n%s" % std.toString(queries);
    'PASS: average bandwidth is averaged over pods',

  testDashboardUsesOtelLabels:
    local panels = (import '../../mixin.libsonnet').grafanaDashboards['cluster-total.json'].panels;
    local table = [p for p in panels if p.type == 'table'][0];
    local organize = [t for t in table.transformations if t.id == 'organize'][0];
    assert [t.id for t in table.transformations] == ['merge', 'organize'] :
           'joinByField keys rows on one field, so it cannot keep same-named namespaces from different clusters apart.\nGot:\n%s' % std.toString(table.transformations);
    assert organize.options.renameByName.k8s_namespace_name == 'Namespace' && organize.options.renameByName.k8s_cluster_name == 'Cluster' && !std.objectHas(organize.options.renameByName, 'namespace') :
           'the drill-down link reads ${__data.fields.Cluster} and ${__data.fields.Namespace}, so both columns must be renamed.\nGot:\n%s' % std.toString(organize.options.renameByName);
    local legends = [t.legendFormat for p in panels if p.type == 'timeseries' for t in p.targets];
    assert std.count(legends, '{{k8s_cluster_name}}/{{k8s_namespace_name}}') == 6 && std.count(legends, '__auto') == 6 :
           'bandwidth series need a cluster/namespace legend; the bare-0 panels keep __auto.\nGot: %s' % std.toString(legends);
    local url = [o for o in table.fieldConfig.overrides if o.matcher.options == 'Namespace'][0].properties[0].value[0].url;
    assert std.member(url, 'var-cluster=${__data.fields.Cluster}&var-namespace=${__data.fields.Namespace}') && !std.member(url, '${cluster') :
           "the link must pass the row's own cluster; the dashboard variable passes every selected value.\nGot: %s" % url;
    'PASS: table, legends and drill-down link use OTel labels and the multi-select cluster variable',

  testDirectionMatchesPanel:
    local failures = [
      name
      for name in bandwidthQueries
      if !std.member(clusterTotal[name](config), 'direction="%s"' % (if std.member(std.asciiLower(name), 'receive') then 'receive' else 'transmit'))
    ];
    assert failures == [] :
           'receive/transmit panels share one OTel metric split by direction; a swapped direction is a silent correctness bug.\nWrong direction: %s' % std.join(', ', failures);
    'PASS: each query filters on the direction of its panel',

  testInterfacesSummedNotDeduplicated:
    local queries = [clusterTotal[name](config) for name in bandwidthQueries];
    assert std.all([std.member(q, 'k8s_pod_name, interface)') for q in queries]) :
           'dedup must keep `interface`, or a multi-interface pod shows only its busiest interface instead of the total.\nGot:\n%s' % std.toString(queries);
    'PASS: network queries sum across interfaces',

  testUnmappedPanelsReturnZero:
    local failures = [
      name
      for name in std.objectFieldsAll(clusterTotal)
      if !std.member(bandwidthQueries, name) && clusterTotal[name](config) != '0'
    ];
    assert failures == [] :
           'no OTel receiver reports packet, dropped-packet or TCP retransmit counts; k8s.pod.network.errors is not a substitute for drops.\nNot 0: %s' % std.join(', ', failures);
    'PASS: unmapped packet and TCP retransmit panels return 0',

  testCustomAttributesApplied:
    local queries = [clusterTotal.receiveBandwidth(configWithCustomAttributes), clusterTotal.avgReceiveBandwidth(configWithCustomAttributes)];
    assert std.all([std.member(q, 'env="prod"') && std.member(q, 'direction="receive"') for q in queries]) :
           'customAttributes must merge with the direction attribute.\nGot:\n%s' % std.toString(queries);
    'PASS: customAttributes applied alongside direction',
}
