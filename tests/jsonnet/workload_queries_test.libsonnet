local queries = import '../../dashboards/resources/queries/workload.libsonnet';
local variables = import '../../dashboards/resources/variables/workload.libsonnet';

local config = (import '../../config.libsonnet')._config;

local configWithCustomAttributes = config {
  custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] },
};

local configWithGrouping = config {
  custom+: { groupingAttributes: ['env'] },
};

{
  testWorkload_SixBranchSelectorPushdownAndSingleActiveOnly:
    local usageCases = {
      cpuUsage: 'k8s_pod_cpu_time_seconds_total',
      memUsage: 'k8s_pod_memory_working_set_bytes',
    };
    local usageFailures = [
      '%s: %s' % [name, queries[name](config)]
      for name in std.objectFields(usageCases)
      if std.length(std.findSubstr(usageCases[name] + '{', queries[name](config))) != 6
         || std.length(std.findSubstr(' and on () ', queries[name](config))) != 6
    ];
    assert usageFailures == [] :
           'workload usage queries must push $workload into 6 owner-kind branches with explicit `and on ()`.\n%s' % std.join('\n', usageFailures);

    // activeOnly must wrap the 6-branch union once (1 k8s_pod_phase ref, not 6).
    local activeCases = {
      cpuRequests: 'k8s_container_cpu_request',
      cpuLimits: 'k8s_container_cpu_limit',
      memRequests: 'k8s_container_memory_request_bytes',
      memLimits: 'k8s_container_memory_limit_bytes',
    };
    local activeFailures = [
      '%s: %s' % [name, queries[name](config)]
      for name in std.objectFields(activeCases)
      if std.length(std.findSubstr(activeCases[name] + '{', queries[name](config))) != 6
         || std.length(std.findSubstr('k8s_pod_phase{', queries[name](config))) != 1
    ];
    assert activeFailures == [] :
           'requests/limits must apply activeOnly once outside the 6-branch union.\n%s' % std.join('\n', activeFailures);
    'PASS: 6-branch selector pushdown and single outer activeOnly',

  testWorkload_NetworkMultiplierOutsideUnionAndPlaceholdersZero:
    local rx = queries.receiveBandwidth(config);
    local tx = queries.transmitBandwidth(config);
    assert std.endsWith(rx, ' * 8)')
           && std.length(std.findSubstr('* 8', rx)) == 1
           && std.length(std.findSubstr('direction="receive"', rx)) == 6
           && std.length(std.findSubstr('direction="transmit"', tx)) == 6 :
           'networkMultiplier must wrap outside the 6-branch union once.\nGot:\n%s' % rx;
    local cols = queries.networkColumns(config);
    assert std.length(cols) == 6
           && cols[0] == rx
           && cols[1] == tx
           && cols[2:] == ['0', '0', '0', '0']
           && queries.avgContainerReceiveBandwidth(config) == '0'
           && queries.avgContainerTransmitBandwidth(config) == '0'
           && queries.rateReceivedPackets(config) == '0'
           && queries.rateTransmittedPackets(config) == '0'
           && queries.rateReceivedPacketsDropped(config) == '0'
           && queries.rateTransmittedPacketsDropped(config) == '0' :
           'avgContainer*Bandwidth and packet/drop queries must return 0 on workload dashboard.';
    'PASS: network multiplier outside union and placeholder zeros',

  testWorkload_CustomAttributesAndGrouping:
    // 6 branches + 1 activeOnly phase selector = 7 matchers on requests.
    assert std.length(std.findSubstr('env="prod"', queries.cpuUsage(configWithCustomAttributes))) == 6
           && std.length(std.findSubstr('env="prod"', queries.cpuRequests(configWithCustomAttributes))) == 7
           && std.length(std.findSubstr('env="prod"', queries.receiveBandwidth(configWithCustomAttributes))) == 6 :
           'custom.attributes must reach every branch and the activeOnly selector.';
    local cpuReq = queries.cpuRequests(configWithGrouping);
    assert std.length(std.findSubstr('sum by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, env) (', cpuReq)) == 6
           && std.length(std.findSubstr('max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_container_name, env) (', cpuReq)) == 6 :
           'custom.groupingAttributes must propagate into every branch aggregation.\nGot:\n%s' % cpuReq;
    'PASS: custom.attributes and custom.groupingAttributes on workload queries',

  testWorkload_DashboardTablesLegendsLinksAndWorkloadVariable:
    local dashboard = (import '../../dashboards/resources.libsonnet').grafanaDashboards['k8s-resources-workload.json'];
    local panels = dashboard.panels;
    local tsPanels = [p for p in panels if p.type == 'timeseries'];
    local tables = [p for p in panels if p.type == 'table'];

    assert std.all([p.datasource.uid == '${datasource}' for p in panels]) :
           'every panel must use ${datasource}.';

    local badLegends = [
      '%s: %s (expr=%s)' % [p.title, t.legendFormat, t.expr]
      for p in tsPanels
      for t in p.targets
      if (t.expr == '0' && t.legendFormat != '__auto')
         || (t.expr != '0' && t.legendFormat != '{{k8s_cluster_name}}/{{k8s_namespace_name}}/{{k8s_pod_name}}')
    ];
    assert badLegends == [] :
           'timeseries legends must guard "0" targets and use cluster/namespace/pod on real targets.\nBad:\n%s' % std.join('\n', badLegends);

    assert std.length(tables) == 3 :
           'expected CPU Quota, Memory Quota, Current Network Usage tables, got %d' % std.length(tables);
    local badTables = [
      p.title
      for p in tables
      if [t.id for t in p.transformations] != ['merge', 'organize']
         || std.any([std.get(t, 'expr', '') == '0' for t in p.targets])
         || local org = [t for t in p.transformations if t.id == 'organize'][0].options;
         org.renameByName.k8s_cluster_name != 'Cluster'
         || org.renameByName.k8s_namespace_name != 'Namespace'
         || org.renameByName.k8s_pod_name != 'Pod'
         || std.objectHas(org.renameByName, 'pod')
         || org.excludeByName != { Time: true }
         || org.indexByName.k8s_cluster_name != 0
         || org.indexByName.k8s_namespace_name != 1
         || org.indexByName.k8s_pod_name != 2
         || org.indexByName['Value #A'] != 3
    ];
    assert badTables == [] :
           'all 3 tables must merge on cluster + namespace + pod without "0" targets.\nBad: %s' % std.join(', ', badTables);

    local netTable = [p for p in tables if p.title == 'Current Network Usage'][0];
    local netOrg = [t for t in netTable.transformations if t.id == 'organize'][0].options;
    assert std.length(netTable.targets) == 2
           && !std.objectHas(netOrg.renameByName, 'Value #C')
           && !std.objectHas(netOrg.indexByName, 'Value #C')
           && netOrg.indexByName['Value #B'] == 4 :
           'Current Network Usage must drop trailing "0" targets C..F.';

    local urls = [
      l.url
      for p in tables
      for o in p.fieldConfig.overrides
      if o.matcher.options == 'Pod'
      for prop in o.properties
      if prop.id == 'links'
      for l in prop.value
    ];
    assert std.length(urls) == 3 && std.all([
      std.member(u, 'var-cluster=${__data.fields.Cluster:percentencode}&var-namespace=${__data.fields.Namespace}&var-pod=${__data.fields.Pod}')
      for u in urls
    ]) :
           'all 3 table Pod links must pass row Cluster/Namespace/Pod.\nGot: %s' % std.toString(urls);

    // $workload uses query_result(...) without includeAll or current so opening
    // selects one workload rather than expanding every workload name into 6 branches.
    local workloadVar = [v for v in dashboard.templating.list if v.name == 'workload'][0];
    assert std.startsWith(workloadVar.query, 'query_result(group by (workload) (')
           && workloadVar.regex == '/workload="([^"]+)"/'
           && workloadVar.multi == true
           && std.get(workloadVar, 'includeAll', false) == false
           && !std.objectHas(workloadVar, 'current') :
           '$workload must use query_result without includeAll/current.\nGot: %s' % std.toString(workloadVar);

    local customWorkloadVar = variables.workload(configWithCustomAttributes).workload;
    assert std.member(customWorkloadVar.query, 'env="prod"') :
           'custom.attributes must propagate into $workload variable query.\nGot:\n%s' % customWorkloadVar.query;
    'PASS: workload dashboard tables, legends, links, and $workload variable',
}
