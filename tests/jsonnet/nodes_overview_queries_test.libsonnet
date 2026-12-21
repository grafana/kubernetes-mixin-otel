local nodesOverview = import '../../dashboards/resources/queries/nodes-overview.libsonnet';

local config = (import '../../config.libsonnet')._config;

local configWithCustomAttributes = config {
  custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] },
};

local configWithGrouping = config {
  custom+: { groupingAttributes: ['env'] },
};

{
  testNodeAndPodCountsDeduplicatePerEntity:
    local nodes = nodesOverview.nodeCount(config);
    local pods = nodesOverview.podCount(config);
    assert nodes == 'count(max by (k8s_cluster_name, k8s_node_name) (k8s_node_condition_ready{k8s_cluster_name=~"${cluster:pipe}"}))' :
           'nodeCount must dedup k8s_node_condition_ready per node before counting.\nGot:\n%s' % nodes;
    assert pods == 'count(group by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name) ((max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_pod_uid) (k8s_pod_phase{k8s_cluster_name=~"${cluster:pipe}"}) == 2)))' :
           'podCount must dedup k8s_pod_phase per pod UID before filtering to Running (phase 2) and collapse reused pod names via group by.\nGot:\n%s' % pods;
    'PASS: nodeCount and podCount deduplicate per entity',

  testClusterTotalsDeduplicateAndFilterActiveRequests:
    assert std.member(nodesOverview.cpuAllocatable(config), 'max by (k8s_cluster_name, k8s_node_name) (k8s_node_allocatable_cpu{') :
           'cpuAllocatable must dedup per node.\nGot:\n%s' % nodesOverview.cpuAllocatable(config);
    assert std.member(nodesOverview.memoryAllocatable(config), 'max by (k8s_cluster_name, k8s_node_name) (k8s_node_allocatable_memory_bytes{') :
           'memoryAllocatable must dedup per node.\nGot:\n%s' % nodesOverview.memoryAllocatable(config);
    assert std.member(nodesOverview.cpuRequests(config), 'k8s_container_cpu_request{') && std.member(nodesOverview.cpuRequests(config), 'k8s_pod_phase{') :
           'cpuRequests must filter to active pods.\nGot:\n%s' % nodesOverview.cpuRequests(config);
    assert std.member(nodesOverview.memoryRequests(config), 'k8s_container_memory_request_bytes{') && std.member(nodesOverview.memoryRequests(config), 'k8s_pod_phase{') :
           'memoryRequests must filter to active pods.\nGot:\n%s' % nodesOverview.memoryRequests(config);
    assert std.member(nodesOverview.cpuUsage(config), 'rate(k8s_pod_cpu_time_seconds_total{') :
           'cpuUsage must take the rate of k8s_pod_cpu_time_seconds_total.\nGot:\n%s' % nodesOverview.cpuUsage(config);
    assert std.member(nodesOverview.memoryUsage(config), 'k8s_pod_memory_working_set_bytes{') :
           'memoryUsage must read working set bytes.\nGot:\n%s' % nodesOverview.memoryUsage(config);
    'PASS: cluster total queries deduplicate and filter active requests',

  testPerNodeUtilizationPreservesClusterAndNodeThroughDedup:
    local queries = [
      nodesOverview.cpuUtilizationPerNode(config),
      nodesOverview.memoryUtilizationPerNode(config),
    ];
    local failures = [
      q
      for q in queries
      if !std.member(q, 'max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_node_name) (')
         || std.length(std.findSubstr('sum by (k8s_cluster_name, k8s_node_name) (', q)) != 2
    ];
    assert failures == [] :
           'per-node utilization must keep cluster + node on both sides of the division so identically named nodes across clusters stay separate.\n%s' % std.join('\n\n', failures);
    'PASS: per-node utilization preserves k8s_cluster_name and k8s_node_name on both sides of the division',

  testCustomAttributesAppliedToAllArms:
    local expectedCounts = {
      nodeCount: 1,
      podCount: 1,
      cpuRequests: 2,
      cpuUtilizationPerNode: 2,
      memoryUtilizationPerNode: 2,
    };
    local failures = [
      '%s expected %d env="prod" matchers, got %d:\n%s' % [
        name,
        expectedCounts[name],
        std.length(std.findSubstr('env="prod"', nodesOverview[name](configWithCustomAttributes))),
        nodesOverview[name](configWithCustomAttributes),
      ]
      for name in std.objectFields(expectedCounts)
      if std.length(std.findSubstr('env="prod"', nodesOverview[name](configWithCustomAttributes))) != expectedCounts[name]
    ];
    assert failures == [] :
           'custom.attributes must reach every selector.\n%s' % std.join('\n\n', failures);
    'PASS: customAttributes applied to counts, active requests, and per-node utilization',

  testGroupingAttributesAlignPerNodeUtilizationDivision:
    local queries = [
      nodesOverview.cpuUtilizationPerNode(configWithGrouping),
      nodesOverview.memoryUtilizationPerNode(configWithGrouping),
    ];
    local failures = [
      q
      for q in queries
      if std.length(std.findSubstr('sum by (k8s_cluster_name, k8s_node_name, env) (', q)) != 2
         || !std.member(q, 'max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_node_name, env) (')
         || !std.member(q, 'max by (k8s_cluster_name, k8s_node_name, env) (')
    ];
    assert failures == [] :
           'both sides of the per-node utilization division must include custom.groupingAttributes or the division matches nothing.\n%s' % std.join('\n\n', failures);
    assert !std.member(nodesOverview.nodeCount(configWithGrouping), 'env')
           && !std.member(nodesOverview.podCount(configWithGrouping), 'env') :
           'unaggregated count queries must stay unaffected by groupingAttributes.';
    'PASS: groupingAttributes stay aligned across both sides of per-node utilization',

  testDashboardUsesOtelNodeLegendAndVariables:
    local dashboard = (import '../../dashboards/resources.libsonnet').grafanaDashboards['k8s-resources-nodes-overview.json'];
    local panels = dashboard.panels;
    assert std.all([p.datasource.uid == '${datasource}' for p in panels]) :
           'every panel must use the ${datasource} variable.';
    local legends = [t.legendFormat for p in panels for t in p.targets];
    assert std.count(legends, '{{k8s_cluster_name}}/{{k8s_node_name}}') == 2
           && std.count(legends, '{{node}}') == 0 :
           'per-node utilization panels must use {{k8s_cluster_name}}/{{k8s_node_name}} instead of {{node}}.\nGot: %s' % std.toString(legends);
    local clusterVar = [v for v in dashboard.templating.list if v.name == 'cluster'][0];
    assert clusterVar.query == 'label_values(k8s_node_condition_ready, k8s_cluster_name)' :
           'cluster variable must use OTel k8s_node_condition_ready.\nGot: %s' % clusterVar.query;
    'PASS: nodes-overview dashboard uses OTel legends and variables',
}
