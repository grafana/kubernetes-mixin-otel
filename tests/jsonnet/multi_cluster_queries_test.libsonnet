local multiCluster = import '../../dashboards/resources/queries/multi-cluster.libsonnet';
local multiClusterVariables = import '../../dashboards/resources/variables/multi-cluster.libsonnet';
local mixin = import '../../mixin.libsonnet';

local config = (import '../../config.libsonnet')._config;

local configWithCustomAttributes = config {
  custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] },
};

local configWithGrouping = config {
  custom+: { groupingAttributes: ['env'] },
};

// Multi-cluster queries have no cluster variable. Join a single unfiltered
// phase selector, deduplicated by UID, on the pod's cluster, namespace and name.
local hasActivePodJoin(query) =
  std.member(query, ' * on (k8s_cluster_name, k8s_namespace_name, k8s_pod_name) group_left() ')
  && std.member(query, 'max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_pod_uid) (k8s_pod_phase)')
  && std.length(std.findSubstr('k8s_pod_phase', query)) == 1;

{
  testCpuUtilisationNormalisesBusyByTotalAndScopesToK8sNodes:
    local expected = 'avg(avg by (k8s_cluster_name) (avg by (k8s_cluster_name, k8s_node_name) ((sum without (state, cpu, cpu_logical_number) (rate(system_cpu_time_seconds_total{k8s_cluster_name!="", k8s_node_name!="", state!="", state!~"idle|wait|iowait|steal"}[$__rate_interval])) / (sum without (state, cpu, cpu_logical_number) (rate(system_cpu_time_seconds_total{k8s_cluster_name!="", k8s_node_name!="", state!=""}[$__rate_interval])) > 0)))))';
    local result = multiCluster.cpuUtilisation(config);
    assert result == expected :
           'cpuUtilisation must scope system.cpu.time to Kubernetes nodes and state!="", normalize busy time against > 0 total time per source, and preserve upstream per-node -> per-cluster -> global averaging.\nExpected:\n%s\n\nGot:\n%s' % [expected, result];
    assert !std.member(result, 'system_cpu_logical_count') :
           'cpuUtilisation must not require opt-in system_cpu_logical_count.\nGot:\n%s' % result;
    'PASS: cpuUtilisation normalizes busy by total CPU time and scopes to Kubernetes nodes',

  testMemoryUtilisationUsesWorkingSetLimitIdentity:
    local expected = '(sum(max by (k8s_cluster_name, k8s_node_name) ((k8s_node_memory_working_set_bytes{} and k8s_node_memory_available_bytes{}))) / sum(max by (k8s_cluster_name, k8s_node_name) ((k8s_node_memory_working_set_bytes{} + k8s_node_memory_available_bytes{}))))';
    local result = multiCluster.memoryUtilisation(config);
    assert result == expected :
           'memoryUtilisation must pair working_set and available per source before node dedup so collector replacement cannot mix maxima from different observations.\nExpected:\n%s\n\nGot:\n%s' % [expected, result];
    assert !std.member(result, 'k8s_node_memory_usage_bytes') :
           'memoryUtilisation must not read usage bytes, which include reclaimable cache.\nGot:\n%s' % result;
    'PASS: memoryUtilisation pairs working_set and available per source before node dedup',

  testPerClusterUsageQueriesReadPodCpuRateAndRss:
    local expected = {
      cpuUsageByCluster: 'sum by (k8s_cluster_name) (max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name) (rate(k8s_pod_cpu_time_seconds_total{}[$__rate_interval])))',
      memoryUsageByCluster: 'sum by (k8s_cluster_name) (max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name) (k8s_pod_memory_rss_bytes{}))',
    };
    local failures = [
      '%s failed.\nExpected:\n%s\n\nGot:\n%s' % [name, expected[name], multiCluster[name](config)]
      for name in std.objectFields(expected)
      if multiCluster[name](config) != expected[name]
    ];
    assert failures == [] :
           'per-cluster usage queries must read pod CPU rate and pod RSS (upstream w/o cache panel).\n%s' % std.join('\n\n', failures);
    'PASS: per-cluster CPU and memory usage read pod CPU rate and RSS',

  testCommitmentsDivideActiveRequestsByNodeAllocatable:
    local expected = {
      cpuRequestsCommitment: ['k8s_container_cpu_request', 'k8s_node_allocatable_cpu'],
      cpuLimitsCommitment: ['k8s_container_cpu_limit', 'k8s_node_allocatable_cpu'],
      memoryRequestsCommitment: ['k8s_container_memory_request_bytes', 'k8s_node_allocatable_memory_bytes'],
      memoryLimitsCommitment: ['k8s_container_memory_limit_bytes', 'k8s_node_allocatable_memory_bytes'],
    };
    local failures = [
      '%s must divide active %s by node deduplicated %s.\nGot:\n%s' % [
        name,
        expected[name][0],
        expected[name][1],
        multiCluster[name](config),
      ]
      for name in std.objectFields(expected)
      if !std.member(multiCluster[name](config), expected[name][0] + '{}')
         || !hasActivePodJoin(multiCluster[name](config))
         || !std.member(multiCluster[name](config), ' and sum by (k8s_cluster_name) (max by (k8s_cluster_name, k8s_node_name) (' + expected[name][1] + '{}))')
         || !std.member(multiCluster[name](config), ' / sum(max by (k8s_cluster_name, k8s_node_name) (' + expected[name][1] + '{}))')
         || std.length(std.findSubstr(' / ', multiCluster[name](config))) != 1
    ];
    assert failures == [] :
           'commitments must restrict active-pod requests/limits to clusters reporting allocatable and divide by total node allocatable.\n%s' % std.join('\n\n', failures);
    'PASS: commitments scope active-pod requests/limits to clusters reporting allocatable',

  testPerClusterTableArmsKeepClusterLabelsAndActiveFiltering:
    local clusterAgg = 'sum by (k8s_cluster_name) (';
    local nonRatioArms = [
      'cpuUsageByCluster',
      'cpuRequestsByCluster',
      'cpuLimitsByCluster',
      'memoryUsageByCluster',
      'memoryRequestsByCluster',
      'memoryLimitsByCluster',
    ];
    local ratioArms = [
      'cpuUsageVsRequests',
      'cpuUsageVsLimits',
      'memoryUsageVsRequests',
      'memoryUsageVsLimits',
    ];
    local activeArms = [
      'cpuRequestsByCluster',
      'cpuLimitsByCluster',
      'memoryRequestsByCluster',
      'memoryLimitsByCluster',
    ] + ratioArms;
    local ratioMetrics = {
      cpuUsageVsRequests: ['k8s_pod_cpu_time_seconds_total', 'k8s_container_cpu_request'],
      cpuUsageVsLimits: ['k8s_pod_cpu_time_seconds_total', 'k8s_container_cpu_limit'],
      memoryUsageVsRequests: ['k8s_pod_memory_rss_bytes', 'k8s_container_memory_request_bytes'],
      memoryUsageVsLimits: ['k8s_pod_memory_rss_bytes', 'k8s_container_memory_limit_bytes'],
    };
    local failures =
      [
        '%s must aggregate by cluster.\nGot:\n%s' % [name, multiCluster[name](config)]
        for name in nonRatioArms
        if !std.startsWith(multiCluster[name](config), clusterAgg)
      ]
      + [
        '%s must divide two cluster-aggregated sums.\nGot:\n%s' % [name, multiCluster[name](config)]
        for name in ratioArms
        if std.length(std.findSubstr(clusterAgg, multiCluster[name](config))) != 2
      ]
      + [
        '%s must filter request/limit arms to active pods.\nGot:\n%s' % [name, multiCluster[name](config)]
        for name in activeArms
        if !hasActivePodJoin(multiCluster[name](config))
      ]
      + [
        '%s must divide %s by %s.\nGot:\n%s' % [
          name,
          ratioMetrics[name][0],
          ratioMetrics[name][1],
          multiCluster[name](config),
        ]
        for name in std.objectFields(ratioMetrics)
        if !std.member(multiCluster[name](config), ratioMetrics[name][0])
           || !std.member(multiCluster[name](config), ratioMetrics[name][1])
      ];
    assert failures == [] :
           'per-cluster table arms must stay grouped by cluster, filter active pods, and wire matching usage/request/limit sums.\n%s' % std.join('\n\n', failures);
    'PASS: per-cluster table arms keep cluster grouping, active-pod filtering, and matching ratio sums',

  testCustomAttributesReachEverySelector:
    local expectedCounts = {
      cpuUtilisation: 2,
      cpuRequestsCommitment: 4,
      cpuLimitsCommitment: 4,
      memoryUtilisation: 4,
      memoryRequestsCommitment: 4,
      memoryLimitsCommitment: 4,
      cpuUsageByCluster: 1,
      cpuRequestsByCluster: 2,
      cpuUsageVsRequests: 3,
      cpuLimitsByCluster: 2,
      cpuUsageVsLimits: 3,
      memoryUsageByCluster: 1,
      memoryRequestsByCluster: 2,
      memoryUsageVsRequests: 3,
      memoryLimitsByCluster: 2,
      memoryUsageVsLimits: 3,
    };
    local failures = [
      '%s expected %d env="prod" matchers, got %d:\n%s' % [
        name,
        expectedCounts[name],
        std.length(std.findSubstr('env="prod"', multiCluster[name](configWithCustomAttributes))),
        multiCluster[name](configWithCustomAttributes),
      ]
      for name in std.objectFields(expectedCounts)
      if std.length(std.findSubstr('env="prod"', multiCluster[name](configWithCustomAttributes))) != expectedCounts[name]
    ];
    assert failures == [] :
           'custom.attributes must reach every selector, including CPU state selector and active-pod phase joins.\n%s' % std.join('\n\n', failures);
    'PASS: customAttributes applied to every multi-cluster selector',

  testGroupingAttributesKeepScalarHighlightsAndAlignTableArms:
    local groupedCpu = multiCluster.cpuUtilisation(configWithGrouping);
    assert groupedCpu == multiCluster.cpuUtilisation(config) :
           'cpuUtilisation divides per source on the same metric and must stay unaffected by custom.groupingAttributes.\nExpected:\n%s\n\nGot:\n%s' % [multiCluster.cpuUtilisation(config), groupedCpu];
    local groupedMemory = multiCluster.memoryUtilisation(configWithGrouping);
    assert std.startsWith(groupedMemory, '(sum(max by (k8s_cluster_name, k8s_node_name, env) (')
           && std.length(std.findSubstr('by (k8s_cluster_name, k8s_node_name, env)', groupedMemory)) == 2
           && !std.member(groupedMemory, 'sum by') :
           'grouped memoryUtilisation must keep node dedup aligned and the highlight scalar (outer sum ungrouped).\nGot:\n%s' % groupedMemory;
    local commitmentNames = [
      'cpuRequestsCommitment',
      'cpuLimitsCommitment',
      'memoryRequestsCommitment',
      'memoryLimitsCommitment',
    ];
    local badCommitments = [
      '%s must keep env on inner dedup and key the intermediate allocatable filter strictly by k8s_cluster_name.\nGot:\n%s' % [
        name,
        multiCluster[name](configWithGrouping),
      ]
      for name in commitmentNames
      if !std.member(multiCluster[name](configWithGrouping), 'max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_container_name, env) (')
         || std.length(std.findSubstr('max by (k8s_cluster_name, k8s_node_name, env) (', multiCluster[name](configWithGrouping))) != 2
         || std.length(std.findSubstr('sum by (k8s_cluster_name) (', multiCluster[name](configWithGrouping))) != 2
         || std.member(multiCluster[name](configWithGrouping), 'sum by (k8s_cluster_name, env) (')
    ];
    assert badCommitments == [] :
           'grouped commitments must keep pod-only groupingAttributes out of the cluster-level allocatable `and` join.\n%s' % std.join('\n\n', badCommitments);
    local clusterAgg = 'sum by (k8s_cluster_name, env) (';
    local nonRatioArms = [
      'cpuUsageByCluster',
      'cpuRequestsByCluster',
      'cpuLimitsByCluster',
      'memoryUsageByCluster',
      'memoryRequestsByCluster',
      'memoryLimitsByCluster',
    ];
    local ratioArms = [
      'cpuUsageVsRequests',
      'cpuUsageVsLimits',
      'memoryUsageVsRequests',
      'memoryUsageVsLimits',
    ];
    local failures =
      [
        '%s must aggregate by cluster and env.\nGot:\n%s' % [name, multiCluster[name](configWithGrouping)]
        for name in nonRatioArms
        if !std.startsWith(multiCluster[name](configWithGrouping), clusterAgg)
      ]
      + [
        '%s must have matching cluster+env aggregations on both sides.\nGot:\n%s' % [name, multiCluster[name](configWithGrouping)]
        for name in ratioArms
        if std.length(std.findSubstr(clusterAgg, multiCluster[name](configWithGrouping))) != 2
      ];
    assert failures == [] :
           'custom.groupingAttributes must be included on both sides of per-cluster ratios so they match.\n%s' % std.join('\n\n', failures);
    'PASS: groupingAttributes keep scalar highlights and align both sides of table ratios',

  testRenderedGroupedDashboardKeepsTableArmsMatched:
    local dashboard = (mixin { _config+:: { custom+: { groupingAttributes: ['env'] } } }).grafanaDashboards['k8s-resources-multicluster.json'];
    local tables = [p for p in dashboard.panels if p.type == 'table'];
    assert std.length(tables) == 2 :
           'expected two multi-cluster tables, got %d' % std.length(tables);
    local clusterAgg = 'sum by (k8s_cluster_name, env) (';
    local expectedCounts = [1, 1, 2, 1, 2];
    local badTargetCounts = [
      '%s has %d targets, expected %d' % [p.title, std.length(p.targets), std.length(expectedCounts)]
      for p in tables
      if std.length(p.targets) != std.length(expectedCounts)
    ];
    local matchedTables = [p for p in tables if std.length(p.targets) == std.length(expectedCounts)];
    local badTargets = [
      '%s target %d must contain %d "%s" aggregate(s), got %d:\n%s' % [
        p.title,
        i,
        expectedCounts[i],
        clusterAgg,
        std.length(std.findSubstr(clusterAgg, p.targets[i].expr)),
        p.targets[i].expr,
      ]
      for p in matchedTables
      for i in std.range(0, std.length(expectedCounts) - 1)
      if std.length(std.findSubstr(clusterAgg, p.targets[i].expr)) != expectedCounts[i]
    ];
    local badTransforms = [
      p.title
      for p in tables
      if [t.id for t in p.transformations] != ['merge', 'organize']
    ];
    assert badTargetCounts == [] && badTargets == [] && badTransforms == [] :
           'rendered grouped tables must keep merge/organize and cluster+env on every arm.\nTarget counts: %s\nTargets: %s\nTransforms: %s' % [std.join('; ', badTargetCounts), std.join('\n\n', badTargets), std.join(', ', badTransforms)];
    'PASS: rendered grouped dashboard keeps merge tables and matched cluster+env table arms',

  testDashboardRendersWithDatasourceOnlyVariable:
    local dashboards = (import '../../dashboards/resources.libsonnet').grafanaDashboards;
    assert std.objectHas(dashboards, 'k8s-resources-multicluster.json') :
           'multi-cluster dashboard must render even though upstream gates it on showMultiCluster.';
    local dashboard = dashboards['k8s-resources-multicluster.json'];
    assert std.length(dashboard.templating.list) == 1
           && dashboard.templating.list[0].name == 'datasource' :
           'multi-cluster dashboard must have only the datasource variable; upstream template has no cluster variable.\nGot: %s' % std.toString(dashboard.templating.list);
    assert std.all([p.datasource.uid == '${datasource}' for p in dashboard.panels]) :
           'every panel must use the ${datasource} variable.';
    local vars = multiClusterVariables.multiCluster(config);
    assert std.objectFields(vars) == ['datasource'] :
           'local multi-cluster variables must expose only datasource.\nGot: %s' % std.toString(std.objectFields(vars));
    'PASS: multi-cluster dashboard renders with datasource-only variables',

  testHighlightStatPanelsUsePercentUnit:
    local dashboard = mixin.grafanaDashboards['k8s-resources-multicluster.json'];
    local statPanels = [p for p in dashboard.panels if p.type == 'stat'];
    assert std.length(statPanels) == 6 :
           'expected 6 highlight stat panels, got %d' % std.length(statPanels);
    local badUnits = [
      '%s has unit %s' % [p.title, std.get(std.get(std.get(p, 'fieldConfig', {}), 'defaults', {}), 'unit', '<unset>')]
      for p in statPanels
      if std.get(std.get(std.get(p, 'fieldConfig', {}), 'defaults', {}), 'unit', '') != 'percentunit'
    ];
    assert badUnits == [] :
           'all highlight stat panels (including CPU Utilisation, which upstream leaves as none) must use percentunit.\nGot: %s' % std.join(', ', badUnits);
    'PASS: all highlight stat panels use percentunit',

  testTablesUseMergeOrganizeAndPercentEncodedDrillDown:
    local dashboard = (import '../../dashboards/resources.libsonnet').grafanaDashboards['k8s-resources-multicluster.json'];
    local tables = [p for p in dashboard.panels if p.type == 'table'];
    assert std.length(tables) == 2 :
           'expected CPU Quota and Memory Requests by Cluster tables, got %d' % std.length(tables);
    local expectedValueARename = {
      'CPU Quota': 'CPU Usage',
      'Memory Requests by Cluster': 'Memory Usage',
    };
    local badTables = [
      p.title
      for p in tables
      if [t.id for t in p.transformations] != ['merge', 'organize']
         || local org = [t for t in p.transformations if t.id == 'organize'][0].options;
         org.renameByName.k8s_cluster_name != 'Cluster'
         || org.renameByName['Value #A'] != std.get(expectedValueARename, p.title, '')
         || org.excludeByName.Time != true
         || org.indexByName.k8s_cluster_name != 5
    ];
    assert badTables == [] :
           'tables must replace joinByField with merge while keeping upstream organize for k8s_cluster_name.\nBad tables: %s' % std.join(', ', badTables);
    local urls = [
      l.url
      for p in tables
      for o in p.fieldConfig.overrides
      if o.matcher.options == 'Cluster'
      for prop in o.properties
      if prop.id == 'links'
      for l in prop.value
    ];
    assert std.length(urls) == 2 && std.all([
      std.length(std.findSubstr('var-cluster=${__data.fields.Cluster:percentencode}', u)) == 1
      && !std.member(u, 'var-cluster=${__data.fields.Cluster}')
      for u in urls
    ]) :
           'table drill-down links must percent-encode the row Cluster value.\nGot: %s' % std.toString(urls);
    'PASS: tables use merge/organize and percent-encoded row-scoped drill-down links',
}
