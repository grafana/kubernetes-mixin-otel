local kubeletAlerts = import '../../alerts/kubelet.libsonnet';
local config = (import '../../config.libsonnet')._config;
local resourcesDashboards = import '../../dashboards/resources.libsonnet';
local node = import '../../dashboards/resources/queries/node.libsonnet';
local nodesOverview = import '../../dashboards/resources/queries/nodes-overview.libsonnet';
local nodeVariables = import '../../dashboards/resources/variables/node.libsonnet';
local info = import '../../lib/info.libsonnet';

local configDefault = config;
local configInfo = config { nodeInfoMode: 'targetInfo' };
local configInfoWithCustom = configInfo {
  custom+: {
    attributes: [{ label: 'env', operator: '=', value: 'prod' }],
    groupingAttributes: ['team'],
  },
};

local kubeletRuleFor(alert, cfg) =
  local rendered = kubeletAlerts { _config:: cfg };
  local rules = std.flattenArrays([g.rules for g in rendered.prometheusAlerts.groups]);
  local matching = std.filter(function(r) r.alert == alert, rules);
  assert std.length(matching) == 1 : 'expected one %s rule, got %d' % [alert, std.length(matching)];
  matching[0];

local kubeletExprFor(alert, cfg) =
  kubeletRuleFor(alert, cfg).expr;

local podNodeQueries = [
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

local nodeScopedQueries = [
  'cpuCapacity',
  'cpuAllocatable',
  'memoryCapacity',
  'memoryAllocatable',
];

local nodeConditionAlerts = [
  'K8sNodeNotReady',
  'K8sNodeMemoryPressure',
  'K8sNodeDiskPressure',
  'K8sNodePIDPressure',
];

{
  // Setting nodeInfoMode to 'off' (default) must match an unset config byte-for-byte
  // and emit no info() calls anywhere in alerts or node dashboards.
  testDefaultInvariance:
    local cfgUnset = { [k]: config[k] for k in std.objectFields(config) if k != 'nodeInfoMode' };
    local alertsDefault = (kubeletAlerts { _config:: configDefault }).prometheusAlerts;
    local alertsUnset = (kubeletAlerts { _config:: cfgUnset }).prometheusAlerts;
    local dashboardsDefault = (resourcesDashboards { _config:: configDefault }).grafanaDashboards;
    local dashboardsUnset = (resourcesDashboards { _config:: cfgUnset }).grafanaDashboards;
    assert alertsDefault == alertsUnset && dashboardsDefault == dashboardsUnset :
           'nodeInfoMode: "off" must render alerts and dashboards identically to unset config';
    assert std.length(std.findSubstr('info(', std.toString(alertsDefault))) == 0
           && std.length(std.findSubstr('info(', std.toString(dashboardsDefault['k8s-resources-node.json']))) == 0
           && std.length(std.findSubstr('info(', std.toString(dashboardsDefault['k8s-resources-nodes-overview.json']))) == 0 :
           'default render (nodeInfoMode: "off") must not emit info() calls';
    'PASS: nodeInfoMode: "off" matches unset config byte-for-byte with no info() calls',

  // In Node (Pods), pod/container queries filter via info(..., {k8s_node_name!="", k8s_node_name=~"${node:pipe}"})
  // guarded by instance!="", activeOnly drops k8s_node_name from k8s_pod_phase, while
  // node-scoped capacity/allocatable queries and the $node variable keep direct selectors.
  testNodeDashboardInfoMode:
    local badPod = [
      name
      for name in podNodeQueries
      for expr in [node[name](configInfo)]
      if std.length(std.findSubstr('info(', expr)) == 0
         || std.length(std.findSubstr('instance!=""', expr)) == 0
         || std.length(std.findSubstr('{k8s_node_name!="", k8s_node_name=~"${node:pipe}"}', expr)) == 0
         || std.length(std.findSubstr('k8s_cluster_name=~"${cluster:pipe}", k8s_node_name=~"${node:pipe}"', expr)) > 0
    ];
    assert badPod == [] :
           'pod/container queries in Node (Pods) must move k8s_node_name into info() with instance!="".\nBad queries: %s' % std.join(', ', badPod);
    local badNodeScoped = [
      name
      for name in nodeScopedQueries
      for expr in [node[name](configInfo)]
      if expr != node[name](configDefault) || std.length(std.findSubstr('info(', expr)) > 0
    ];
    assert badNodeScoped == [] :
           'node-scoped capacity/allocatable queries must stay direct selectors under nodeInfoMode: "targetInfo".\nBad queries: %s' % std.join(', ', badNodeScoped);
    local requestsExpr = node.cpuRequestsByPod(configInfo);
    assert std.length(std.findSubstr('k8s_pod_phase{k8s_cluster_name=~"${cluster:pipe}"}', requestsExpr)) == 1
           && std.length(std.findSubstr('info(', requestsExpr)) == 1 :
           'activeOnly must filter k8s_pod_phase by cluster without redundant info() calls so multi-container container requests survive.\nGot:\n%s' % requestsExpr;
    local nodeVarQuery = nodeVariables.node(configInfo).node.query;
    assert nodeVarQuery == nodeVariables.node(configDefault).node.query :
           'node template variable uses node-scoped k8s_node_condition_ready and must remain unchanged.\nGot: %s' % nodeVarQuery;
    'PASS: Node (Pods) moves only pod/container node filters into info() and strips node from phaseActive',

  // In Nodes Overview, only per-node utilization wraps pod usage in info(..., {k8s_node_name=~".+"})
  // inside max by (..., k8s_node_name); cluster totals and counts stay unchanged.
  testNodesOverviewInfoMode:
    local cpuExpr = nodesOverview.cpuUtilizationPerNode(configInfo);
    local memExpr = nodesOverview.memoryUtilizationPerNode(configInfo);
    assert std.length(std.findSubstr('info(rate(k8s_pod_cpu_time_seconds_total{instance!="", k8s_cluster_name=~"${cluster:pipe}"}[$__rate_interval]), {k8s_node_name=~".+"})', cpuExpr)) == 1 :
           'cpuUtilizationPerNode must wrap rate(...) in info(..., {k8s_node_name=~".+"}).\nGot:\n%s' % cpuExpr;
    assert std.length(std.findSubstr('info(k8s_pod_memory_working_set_bytes{instance!="", k8s_cluster_name=~"${cluster:pipe}"}, {k8s_node_name=~".+"})', memExpr)) == 1 :
           'memoryUtilizationPerNode must wrap memory usage in info(..., {k8s_node_name=~".+"}).\nGot:\n%s' % memExpr;
    local untouched = ['nodeCount', 'podCount', 'cpuAllocatable', 'cpuRequests', 'cpuUsage', 'memoryAllocatable', 'memoryRequests', 'memoryUsage'];
    local changed = [
      name
      for name in untouched
      if nodesOverview[name](configInfo) != nodesOverview[name](configDefault)
    ];
    assert changed == [] :
           'non-per-node queries in Nodes Overview must stay unchanged under nodeInfoMode: "targetInfo".\nChanged: %s' % std.join(', ', changed);
    'PASS: Nodes Overview enriches only per-node utilization via info()',

  // K8sNodeEviction preserves unmatched and instance="" pods via =~".*" + or while leaving
  // offset 15m untouched and guarding its description for empty k8s_node_name;
  // K8sNodeTooManyPods uses =~".+"; node condition alerts stay unchanged.
  testKubeletAlertsInfoMode:
    local evictionRule = kubeletRuleFor('K8sNodeEviction', configInfo);
    local eviction = evictionRule.expr;
    local tooMany = kubeletExprFor('K8sNodeTooManyPods', configInfo);
    assert std.length(std.findSubstr('(info((k8s_pod_status_reason{instance!=""} == 1), {k8s_node_name=~".*"}) or (k8s_pod_status_reason{instance=""} == 1))', eviction)) == 1
           && std.length(std.findSubstr('(k8s_pod_status_reason offset 15m == 1)', eviction)) == 1 :
           'K8sNodeEviction must guard info() with instance!="", keep unmatched/instance="" pods via or, and leave offset 15m untouched.\nGot:\n%s' % eviction;
    assert std.length(std.findSubstr('{{ if $labels.k8s_node_name }}', evictionRule.annotations.description)) == 1
           && std.length(std.findSubstr('{{ if $labels.k8s_node_name }}', kubeletRuleFor('K8sNodeEviction', configDefault).annotations.description)) == 0 :
           'K8sNodeEviction must guard its description for unattributed evictions only under nodeInfoMode: "targetInfo".\nGot:\n%s' % evictionRule.annotations.description;
    assert std.length(std.findSubstr('group by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_node_name) (((max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_node_name, k8s_pod_uid) (info(k8s_pod_phase{instance!=""}, {k8s_node_name=~".+"})) >= 1) <= 2))', tooMany)) == 1
           && std.length(std.findSubstr('max by (k8s_cluster_name, k8s_node_name) (k8s_node_allocatable_pods)', tooMany)) == 1 :
           'K8sNodeTooManyPods must dedup active k8s_pod_phase per pod UID with info(..., {k8s_node_name=~".+"}) and leave k8s_node_allocatable_pods direct.\nGot:\n%s' % tooMany;
    local changedConditions = [
      alert
      for alert in nodeConditionAlerts
      if kubeletExprFor(alert, configInfo) != kubeletExprFor(alert, configDefault)
    ];
    assert changedConditions == [] :
           'node condition alerts must stay unchanged under nodeInfoMode: "targetInfo".\nChanged: %s' % std.join(', ', changedConditions);
    'PASS: kubelet alerts enrich only K8sNodeEviction and K8sNodeTooManyPods via info()',

  // custom.attributes and custom.groupingAttributes compose with nodeInfoMode: 'targetInfo' across
  // dashboards and alerts (including both branches of K8sNodeEviction's or fallback).
  testCustomAttributesAndGroupingComposeWithInfoMode:
    local nodeCpu = node.cpuUsageByPod(configInfoWithCustom);
    local overviewCpu = nodesOverview.cpuUtilizationPerNode(configInfoWithCustom);
    local eviction = kubeletExprFor('K8sNodeEviction', configInfoWithCustom);
    assert std.length(std.findSubstr('info(rate(k8s_pod_cpu_time_seconds_total{instance!="", env="prod", k8s_cluster_name=~"${cluster:pipe}"}[$__rate_interval]), {k8s_node_name!="", k8s_node_name=~"${node:pipe}"})', nodeCpu)) == 1
           && std.length(std.findSubstr(', team)', nodeCpu)) == 2 :
           'Node (Pods) must apply custom.attributes and groupingAttributes with nodeInfoMode: "targetInfo".\nGot:\n%s' % nodeCpu;
    assert std.length(std.findSubstr('info(rate(k8s_pod_cpu_time_seconds_total{instance!="", env="prod", k8s_cluster_name=~"${cluster:pipe}"}[$__rate_interval]), {k8s_node_name=~".+"})', overviewCpu)) == 1
           && std.length(std.findSubstr(', team)', overviewCpu)) == 4 :
           'Nodes Overview must apply custom.attributes and groupingAttributes on both arms with nodeInfoMode: "targetInfo".\nGot:\n%s' % overviewCpu;
    assert std.length(std.findSubstr('env="prod"', eviction)) == 3 :
           'K8sNodeEviction must apply custom.attributes to info branch, instance="" fallback, and offset 15m branch.\nGot:\n%s' % eviction;
    'PASS: custom.attributes and groupingAttributes compose cleanly with nodeInfoMode: "targetInfo"',

  // Passing k8s_node_name: null matches tsqtsq's null-omission semantics (no info() wrapping).
  testNullNodeValueIsIgnored:
    local expr = info.filterByNode('k8s_pod_memory_working_set_bytes', { k8s_cluster_name: '${cluster:pipe}', k8s_node_name: null }, config=configInfo);
    assert expr == 'k8s_pod_memory_working_set_bytes{k8s_cluster_name=~"${cluster:pipe}"}' :
           'null k8s_node_name in values must not trigger info() wrapping.\nGot: %s' % expr;
    'PASS: null k8s_node_name in values does not trigger info() wrapping',
}
