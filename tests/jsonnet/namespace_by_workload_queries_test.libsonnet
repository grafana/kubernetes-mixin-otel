local namespaceByWorkload = import '../../dashboards/network-usage/queries/namespace-by-workload.libsonnet';

local config = (import '../../config.libsonnet')._config;

local configWithCustomAttributes = config {
  custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] },
};

local configInBytes = config {
  units+: { network: 'binBps', networkMultiplier: 1 },
};

local sumQueries = ['receiveBandwidth', 'transmitBandwidth'];
local avgQueries = ['avgContainerReceiveBandwidth', 'avgContainerTransmitBandwidth'];
local bandwidthQueries = sumQueries + avgQueries;

{
  testBandwidthHonoursNetworkMultiplier:
    local queries = [namespaceByWorkload[name](configInBytes) for name in bandwidthQueries];
    assert std.all([std.endsWith(q, ' * 1)') for q in queries]) :
           'bandwidth queries must scale by units.networkMultiplier, or the panel unit (bits vs bytes) is off by 8x.\nGot:\n%s' % std.toString(queries);
    'PASS: bandwidth queries honour units.networkMultiplier',

  testQueriesGroupByWorkloadIdentity:
    local by = 'by (k8s_cluster_name, k8s_namespace_name, workload, workload_type) (';
    local sums = [namespaceByWorkload[name](config) for name in sumQueries];
    local avgs = [namespaceByWorkload[name](config) for name in avgQueries];
    assert std.all([std.startsWith(q, '(sum ' + by) for q in sums])
           && std.all([std.startsWith(q, '(avg ' + by) for q in avgs]) :
           'cluster and namespace are multi-select and kinds can share a name; grouping by less merges different workloads.\nGot:\n%s' % std.toString(sums + avgs);
    'PASS: queries group by cluster, namespace, workload and type',

  testDirectionMatchesPanel:
    local failures = [
      name
      for name in bandwidthQueries
      if !std.member(namespaceByWorkload[name](config), 'direction="%s"' % (if std.member(std.asciiLower(name), 'receive') then 'receive' else 'transmit'))
    ];
    assert failures == [] :
           'receive/transmit panels share one OTel metric split by direction; a swapped direction is a silent correctness bug.\nWrong direction: %s' % std.join(', ', failures);
    'PASS: each query filters on the direction of its panel',

  testTableColumnsMatchUpstreamOrder:
    local columns = namespaceByWorkload.currentStatusColumns(config);
    assert columns == [namespaceByWorkload[name](config) for name in bandwidthQueries] + ['0', '0', '0', '0'] :
           'upstream renames columns by position: Rx, Tx, Rx avg, Tx avg, then four packet columns.\nGot:\n%s' % std.toString(columns);
    'PASS: table columns follow the upstream order',

  testUnmappedPanelsReturnZero:
    local failures = [
      name
      for name in std.objectFieldsAll(namespaceByWorkload)
      if !std.member(bandwidthQueries + ['currentStatusColumns'], name) && namespaceByWorkload[name](config) != '0'
    ];
    assert failures == [] :
           'kubeletstats has no packet or dropped-packet metric; k8s.pod.network.errors is not a substitute for drops.\nNot 0: %s' % std.join(', ', failures);
    'PASS: unmapped packet panels return 0',

  testCustomAttributesApplied:
    local queries = [namespaceByWorkload[name](configWithCustomAttributes) for name in bandwidthQueries];
    assert std.all([std.member(q, 'env="prod"') && std.member(q, 'direction="') for q in queries]) :
           'customAttributes must merge with the direction attribute.\nGot:\n%s' % std.toString(queries);
    'PASS: customAttributes applied alongside direction',

  testDashboardUsesOtelLabels:
    local dashboard = (import '../../dashboards/network-usage/namespace-by-workload.libsonnet').grafanaDashboards['namespace-by-workload.json'];
    local panels = dashboard.panels;
    local table = [p for p in panels if p.type == 'table'][0];
    local organize = [t for t in table.transformations if t.id == 'organize'][0].options;
    assert [t.id for t in table.transformations] == ['merge', 'organize'] :
           'joinByField keys rows on one field, so it cannot keep same-named workloads apart.\nGot:\n%s' % std.toString(table.transformations);
    assert std.length(table.targets) == 4 && std.all([t.expr != '0' for t in table.targets]) :
           'an unlabeled "0" frame makes `merge` match rows on Time alone.\nGot:\n%s' % std.toString(table.targets);
    assert organize.renameByName == {
      k8s_cluster_name: 'Cluster',
      k8s_namespace_name: 'Namespace',
      workload: 'Workload',
      workload_type: 'Type',
      'Value #A': 'Rx Bits',
      'Value #B': 'Tx Bits',
      'Value #C': 'Rx Bits (Avg)',
      'Value #D': 'Tx Bits (Avg)',
    } :
           'the drill-down link reads the Cluster, Namespace, Workload and Type columns, so all four must be renamed.\nGot:\n%s' % std.toString(organize.renameByName);
    local legends = {
      timeseries: '{{k8s_cluster_name}}/{{k8s_namespace_name}}/{{workload}} - {{workload_type}}',
      bargauge: '{{workload}} - {{workload_type}} ({{k8s_cluster_name}}/{{k8s_namespace_name}})',
    };
    local badLegends = [
      '%s: %s' % [p.title, t.legendFormat]
      for p in panels
      if p.type != 'table'
      for t in p.targets
      if t.legendFormat != (if t.expr == '0' then '__auto' else legends[p.type])
    ];
    assert badLegends == [] :
           'bandwidth panels need a workload legend, with the workload first on bar gauges because they truncate; the bare-0 packet panels keep __auto.\nGot:\n%s' % std.join('\n', badLegends);
    local url = [o for o in table.fieldConfig.overrides if o.matcher.options == 'Workload'][0].properties[0].value[0].url;
    assert std.endsWith(url, '&var-cluster=${__data.fields.Cluster:percentencode}&var-namespace=${__data.fields.Namespace}&var-type=${__data.fields.Type}&var-workload=${__data.fields.Workload:percentencode}') :
           "the link must pass the row's own values; the dashboard variables pass every selected value.\nGot: %s" % url;
    local typeVariable = [v for v in dashboard.templating.list if v.name == 'type'][0];
    assert typeVariable.type == 'custom' && typeVariable.current.value == '$__all' :
           'there is no workload_type label to query, so $type must be the static list, opening on All.\nGot: %s' % std.toString(typeVariable);
    'PASS: table, legends, drill-down link and $type use OTel labels and multi-select variables',
}
