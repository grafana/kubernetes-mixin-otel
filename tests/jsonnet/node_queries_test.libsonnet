local node = import '../../dashboards/resources/queries/node.libsonnet';
local nodeVariables = import '../../dashboards/resources/variables/node.libsonnet';

local config = (import '../../config.libsonnet')._config;

local configWithCustomAttributes = config {
  custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] },
};

local configWithGrouping = config {
  custom+: { groupingAttributes: ['env'] },
};

{
  testCapacityAndAllocatableDeduplicatePerNode:
    local expected = {
      cpuCapacity: 'system_cpu_logical_count',
      cpuAllocatable: 'k8s_node_allocatable_cpu',
      memoryCapacity: 'system_memory_limit_bytes',
      memoryAllocatable: 'k8s_node_allocatable_memory_bytes',
    };
    local failures = [
      '%s got:\n%s' % [name, node[name](config)]
      for name in std.objectFields(expected)
      if !std.member(node[name](config), expected[name])
         || !std.member(node[name](config), 'max by (k8s_cluster_name, k8s_node_name) (')
    ];
    assert failures == [] :
           'capacity and allocatable queries must read their intended OTel metric and dedup per node before summing.\n%s' % std.join('\n\n', failures);
    'PASS: capacity and allocatable queries read OTel metrics and dedup per node',

  testPodQueriesGroupByClusterNamespaceAndPod:
    local names = [
      'cpuUsageByPod',
      'cpuRequestsByPod',
      'cpuUsageVsRequests',
      'cpuLimitsByPod',
      'cpuUsageVsLimits',
      'memoryUsageWSByPod',
      'memoryUsageRSSByPod',
      'memoryUsageWSByPodTable',
      'memoryRequestsByPod',
      'memoryUsageVsRequests',
      'memoryLimitsByPod',
      'memoryUsageVsLimits',
      'memoryUsageRSSByPodTable',
      'memoryUsageCacheByPod',
    ];
    local failures = [
      '%s got:\n%s' % [name, node[name](config)]
      for name in names
      if !std.startsWith(node[name](config), 'sum by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name) (')
         || !std.member(node[name](config), 'k8s_node_name=~"${node:pipe}"')
    ];
    assert failures == [] :
           'pod queries on the node dashboard must filter by node and group by cluster + namespace + pod so same-named pods across clusters or namespaces stay separate.\n%s' % std.join('\n\n', failures);
    'PASS: pod queries filter by node and group by cluster, namespace, and pod',

  testMemoryQueriesUseTheirIntendedMetric:
    local expected = {
      memoryUsageWSByPod: 'k8s_pod_memory_working_set_bytes',
      memoryUsageWSByPodTable: 'k8s_pod_memory_working_set_bytes',
      memoryUsageVsRequests: 'k8s_pod_memory_working_set_bytes',
      memoryUsageVsLimits: 'k8s_pod_memory_working_set_bytes',
      memoryUsageRSSByPod: 'k8s_pod_memory_rss_bytes',
      memoryUsageRSSByPodTable: 'k8s_pod_memory_rss_bytes',
    };
    local failures = [
      '%s does not read %s' % [name, expected[name]]
      for name in std.objectFields(expected)
      if !std.member(node[name](config), expected[name])
    ];
    local cache = node.memoryUsageCacheByPod(config);
    assert failures == [] :
           'working set vs rss mismatch is a silent correctness bug.\n%s' % std.join('\n', failures);
    assert std.member(cache, 'k8s_pod_memory_usage_bytes') && std.member(cache, 'k8s_pod_memory_rss_bytes') && std.member(cache, ' - ') :
           'cache must subtract rss from usage.\nGot:\n%s' % cache;
    assert node.memoryUsageSwapByPod(config) == '0' :
           'swap has no OTel receiver equivalent and must return 0.\nGot: %s' % node.memoryUsageSwapByPod(config);
    'PASS: memory queries read working_set, rss, usage-rss cache, and 0 for swap',

  testCustomAttributesAppliedAcrossNodeAndActivePhaseQueries:
    local expectedCounts = {
      cpuCapacity: 1,
      cpuAllocatable: 1,
      cpuUsageByPod: 1,
      cpuRequestsByPod: 2,
      cpuUsageVsRequests: 3,
    };
    local failures = [
      '%s expected %d env="prod" matchers, got %d:\n%s' % [
        name,
        expectedCounts[name],
        std.length(std.findSubstr('env="prod"', node[name](configWithCustomAttributes))),
        node[name](configWithCustomAttributes),
      ]
      for name in std.objectFields(expectedCounts)
      if std.length(std.findSubstr('env="prod"', node[name](configWithCustomAttributes))) != expectedCounts[name]
    ];
    assert failures == [] :
           'custom.attributes must reach every selector including active-phase join arms.\n%s' % std.join('\n\n', failures);
    'PASS: customAttributes applied to node, pod, active-phase and ratio queries',

  testGroupingAttributesAppliedToPodQueriesOnlyAtOuterSum:
    assert std.startsWith(node.cpuUsageByPod(configWithGrouping), 'sum by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, env) (') :
           'pod query must include custom.groupingAttributes in its outer sum.\nGot:\n%s' % node.cpuUsageByPod(configWithGrouping);
    assert std.startsWith(node.cpuCapacity(configWithGrouping), 'sum(max by (k8s_cluster_name, k8s_node_name, env) (') :
           'capacity reference line must keep its outer sum ungrouped.\nGot:\n%s' % node.cpuCapacity(configWithGrouping);
    'PASS: groupingAttributes propagate to pod series without breaking capacity reference lines',

  testDashboardUsesOtelLabelsAndFixesDrillDownLink:
    local dashboard = (import '../../dashboards/resources.libsonnet').grafanaDashboards['k8s-resources-node.json'];
    local panels = dashboard.panels;
    local tsPanels = [p for p in panels if p.type == 'timeseries'];
    local tables = [p for p in panels if p.type == 'table'];
    assert std.all([p.datasource.uid == '${datasource}' for p in panels]) :
           'every panel must use the ${datasource} variable.';
    local legends = [t.legendFormat for p in tsPanels for t in p.targets];
    assert std.count(legends, '{{k8s_cluster_name}}/{{k8s_namespace_name}}/{{k8s_pod_name}}') == 3
           && std.count(legends, 'max capacity') == 3
           && std.count(legends, 'max allocatable') == 3
           && std.count(legends, '{{pod}}') == 0 :
           'pod legends must use OTel cluster/namespace/pod while keeping max capacity/allocatable overrides intact.\nGot: %s' % std.toString(legends);
    assert std.length(tables) == 2 :
           'expected CPU Quota and Memory Quota tables, got %d' % std.length(tables);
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
           'tables must merge on cluster + namespace + pod without unlabeled "0" targets, hide Time, pin identity columns first, and rename all three columns.\nBad tables: %s' % std.join(', ', badTables);
    local memoryTable = [p for p in tables if p.title == 'Memory Quota'][0];
    local memoryOrganize = [t for t in memoryTable.transformations if t.id == 'organize'][0].options;
    assert std.length(memoryTable.targets) == 7
           && !std.objectHas(memoryOrganize.renameByName, 'Value #H')
           && !std.objectHas(memoryOrganize.indexByName, 'Value #H')
           && memoryOrganize.indexByName['Value #G'] == 9 :
           'Memory Quota table must drop the trailing "0" swap target and its Value #H organize entries.';
    local urls = [
      l.url
      for p in tables
      for o in p.fieldConfig.overrides
      if o.matcher.options == 'Pod'
      for prop in o.properties
      if prop.id == 'links'
      for l in prop.value
    ];
    assert std.length(urls) == 2 && std.all([
      std.member(u, 'var-cluster=${__data.fields.Cluster:percentencode}')
      && std.member(u, 'var-namespace=${__data.fields.Namespace}')
      && !std.member(u, 'var-cluster=$cluster')
      && !std.member(u, 'var-namespace=$namespace')
      for u in urls
    ]) :
           "node dashboard has multi-select $cluster and no $namespace; pod links must pass the row's Cluster and Namespace.\nGot: %s" % std.toString(urls);
    local nodeVar = [v for v in dashboard.templating.list if v.name == 'node'][0];
    assert nodeVar.query == 'label_values(k8s_node_condition_ready{k8s_cluster_name=~"${cluster:pipe}"}, k8s_node_name)'
           && nodeVar.multi == true
           && std.get(nodeVar, 'includeAll', false) == false
           && !std.objectHas(nodeVar, 'current') :
           'node variable must scope to $cluster and avoid an All default so opening Node (Pods) selects one node.\nGot: %s' % std.toString(nodeVar);
    'PASS: node dashboard uses OTel labels, merge tables without scalar placeholders, row-scoped pod drill-down links, and cluster-scoped node variable',

  testNodeVariableAppliesCustomAttributes:
    local query = nodeVariables.node(configWithCustomAttributes).node.query;
    local expected = 'label_values(k8s_node_condition_ready{env="prod", k8s_cluster_name=~"${cluster:pipe}"}, k8s_node_name)';
    assert query == expected :
           'custom.attributes must propagate into the scoped node variable query.\nExpected:\n%s\n\nGot:\n%s' % [expected, query];
    'PASS: customAttributes applied to node variable',
}
