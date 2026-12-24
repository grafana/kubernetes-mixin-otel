// Grafonnet-free unit tests for workloadInfoMode ('off' | 'targetInfo') so
// targeted jsonnet-lint can lint this file without triggering go-jsonnet's
// Grafonnet OOM bug. Full mixin/dashboard assertions live in
// tests/jsonnet/workload_info_dashboards_test.libsonnet.
local clusterQueries = import '../../dashboards/resources/queries/cluster.libsonnet';
local workloadNamespaceQueries = import '../../dashboards/resources/queries/workload-namespace.libsonnet';
local workloadQueries = import '../../dashboards/resources/queries/workload.libsonnet';
local workloads = import '../../lib/workloads.libsonnet';

local config = (import '../../config.libsonnet')._config;
local offConfig = config { workloadInfoMode: 'off' };
local infoConfig = config { workloadInfoMode: 'targetInfo' };

local infoCustomAttrConfig = infoConfig {
  custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] },
};

local infoGroupedConfig = infoConfig {
  custom+: { groupingAttributes: ['env'] },
};

local minimalOffConfig = { units: { networkMultiplier: 8 } };
local varValues = {
  k8s_cluster_name: '${cluster:pipe}',
  k8s_namespace_name: '${namespace:pipe}',
};

local allOptionalOwnerSelector =
  '{k8s_deployment_name=~".*", k8s_replicaset_name=~".*", k8s_statefulset_name=~".*", k8s_daemonset_name=~".*", k8s_job_name=~".*", k8s_cronjob_name=~".*"}';

{
  testWorkloadInfo_OffModeInvariance:
    // Default config, explicit workloadInfoMode: 'off', and minimal {} configs
    // must emit identical queries with zero info() calls and zero instance!="" guards.
    local wnFields = std.objectFieldsAll(workloadNamespaceQueries);
    local wFields = std.objectFieldsAll(workloadQueries);
    local wnDiffs = [
      name
      for name in wnFields
      if workloadNamespaceQueries[name](config) != workloadNamespaceQueries[name](offConfig)
         || workloadNamespaceQueries[name](config) != workloadNamespaceQueries[name](minimalOffConfig)
         || std.member(std.toString(workloadNamespaceQueries[name](config)), 'info(')
         || std.member(std.toString(workloadNamespaceQueries[name](config)), 'instance!=""')
    ];
    local wDiffs = [
      name
      for name in wFields
      if workloadQueries[name](config) != workloadQueries[name](offConfig)
         || workloadQueries[name](config) != workloadQueries[name](minimalOffConfig)
         || std.member(std.toString(workloadQueries[name](config)), 'info(')
         || std.member(std.toString(workloadQueries[name](config)), 'instance!=""')
    ];
    assert wnDiffs == [] && wDiffs == [] :
           'workloadInfoMode: "off" must stay byte-for-byte identical without info() or instance guards.\nwn=%s w=%s' % [wnDiffs, wDiffs];
    assert clusterQueries.workloadsByNamespace(config) == clusterQueries.workloadsByNamespace(offConfig)
           && clusterQueries.workloadsByNamespace(config) == clusterQueries.workloadsByNamespace({})
           && workloads.workloadVariableQuery(varValues, config) == workloads.workloadVariableQuery(varValues, offConfig)
           && workloads.workloadVariableQuery(varValues, config) == workloads.workloadVariableQuery(varValues, {}) :
           'cluster.workloadsByNamespace and workloadVariableQuery must stay identical when workloadInfoMode is off.';
    // Verify `attributes + ownerAttributes` order is preserved on network queries in 'off' mode.
    assert std.member(workloadQueries.receiveBandwidth(config), 'k8s_pod_network_io_bytes_total{direction="receive", k8s_deployment_name!=""') :
           'filterMetric must preserve attributes before ownerAttributes in off mode.';
    'PASS: off mode is byte-for-byte invariant across default, explicit off, and minimal configs',

  testWorkloadInfo_SingleScanEnrichWithOwners:
    // Each single-scan query must call info() exactly once before max by with
    // instance!="" and all six optional owner matchers, while leaving activeOnly's
    // k8s_pod_phase unguarded and ResourceQuota queries untouched.
    local singleScanExprs = {
      cpuUsage: workloadNamespaceQueries.cpuUsage(infoConfig),
      memUsage: workloadNamespaceQueries.memUsage(infoConfig),
      cpuRequests: workloadNamespaceQueries.cpuRequests(infoConfig),
      cpuLimits: workloadNamespaceQueries.cpuLimits(infoConfig),
      memRequests: workloadNamespaceQueries.memRequests(infoConfig),
      memLimits: workloadNamespaceQueries.memLimits(infoConfig),
      podCount: workloadNamespaceQueries.podCount(infoConfig),
      receiveBandwidth: workloadNamespaceQueries.receiveBandwidth(infoConfig),
      avgContainerReceiveBandwidth: workloadNamespaceQueries.avgContainerReceiveBandwidth(infoConfig),
      clusterWorkloads: clusterQueries.workloadsByNamespace(infoConfig),
      workloadVar: workloads.workloadVariableQuery(varValues, infoConfig),
    };
    local failures = [
      '%s:\n%s' % [name, singleScanExprs[name]]
      for name in std.objectFields(singleScanExprs)
      if std.length(std.findSubstr('info(', singleScanExprs[name])) != 1
         || std.length(std.findSubstr('instance!=""', singleScanExprs[name])) != 1
         || !std.member(singleScanExprs[name], ', %s)' % allOptionalOwnerSelector)
    ];
    assert failures == [] :
           'single-scan queries must emit exactly one guarded info() with all 6 optional owner matchers.\n%s' % std.join('\n\n', failures);

    // activeOnly joins on unguarded k8s_pod_phase (no instance!="" on k8s_pod_phase)
    // so multi-container container-level requests/limits keep working.
    assert !std.member(workloadNamespaceQueries.cpuRequests(infoConfig), 'k8s_pod_phase{instance!=""') :
           'activeOnly k8s_pod_phase must remain unguarded on workload-namespace.';

    // ResourceQuota reference lines are namespace-scoped and must stay unchanged.
    local quotaFields = ['cpuQuotaRequests', 'cpuQuotaLimits', 'memoryQuotaRequests', 'memoryQuotaLimits'];
    local quotaChanged = [
      name
      for name in quotaFields
      if workloadNamespaceQueries[name](infoConfig) != workloadNamespaceQueries[name](config)
    ];
    assert quotaChanged == [] :
           'ResourceQuota queries must remain unaffected by workloadInfoMode: %s' % [quotaChanged];
    'PASS: single-scan enrichWithOwners wraps once with instance!="" and leaves activeOnly and quotas untouched',

  testWorkloadInfo_SixBranchFilterMetric:
    // Each resources/workload query pushes per-kind owner matchers (including
    // k8s_deployment_name="" on ReplicaSet and k8s_cronjob_name="" on Job) into
    // info()'s dataLabelSelectors with instance!="" on the metric selector, while
    // leaving outer activeOnly unguarded.
    local exprs = {
      cpuUsage: workloadQueries.cpuUsage(infoConfig),
      memUsage: workloadQueries.memUsage(infoConfig),
      cpuRequests: workloadQueries.cpuRequests(infoConfig),
      memLimits: workloadQueries.memLimits(infoConfig),
      receiveBandwidth: workloadQueries.receiveBandwidth(infoConfig),
    };
    local failures = [
      '%s:\n%s' % [name, exprs[name]]
      for name in std.objectFields(exprs)
      if std.length(std.findSubstr('info(', exprs[name])) != 6
         || std.length(std.findSubstr('instance!=""', exprs[name])) != 6
         || !std.member(exprs[name], '{k8s_deployment_name!="", k8s_deployment_name=~"${workload}"}')
         || !std.member(exprs[name], '{k8s_replicaset_name!="", k8s_replicaset_name=~"${workload}", k8s_deployment_name=""}')
         || !std.member(exprs[name], '{k8s_job_name!="", k8s_job_name=~"${workload}", k8s_cronjob_name=""}')
    ];
    assert failures == [] :
           'workload queries must emit 6 guarded info() branches with per-kind owner guards.\n%s' % std.join('\n\n', failures);
    assert !std.member(workloadQueries.cpuRequests(infoConfig), 'k8s_pod_phase{instance!=""') :
           'activeOnly k8s_pod_phase must remain unguarded on resources/workload.';
    'PASS: 6-branch filterMetric moves owner matchers into info() with instance!="" and unguarded activeOnly',

  testWorkloadInfo_CustomAttributesAndGroupingPropagate:
    // custom.attributes reaches base selectors inside info() AND activeOnly phase arms.
    assert std.length(std.findSubstr('env="prod"', workloadNamespaceQueries.cpuRequests(infoCustomAttrConfig))) == 2
           && std.length(std.findSubstr('env="prod"', workloadQueries.cpuRequests(infoCustomAttrConfig))) == 7
           && std.length(std.findSubstr('env="prod"', clusterQueries.workloadsByNamespace(infoCustomAttrConfig))) == 1
           && std.length(std.findSubstr('env="prod"', workloads.workloadVariableQuery(varValues, infoCustomAttrConfig))) == 1 :
           'custom.attributes must propagate into every info() base selector and activeOnly arm.';
    // custom.groupingAttributes stays on every max/sum/count by clause outside info().
    assert std.startsWith(workloadNamespaceQueries.cpuUsage(infoGroupedConfig), 'sum by (k8s_cluster_name, k8s_namespace_name, workload, workload_type, env) (')
           && std.length(std.findSubstr('sum by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, env) (', workloadQueries.cpuUsage(infoGroupedConfig))) == 6
           && std.startsWith(clusterQueries.workloadsByNamespace(infoGroupedConfig), 'count by (k8s_cluster_name, k8s_namespace_name, env) (') :
           'custom.groupingAttributes must propagate cleanly under workloadInfoMode: "targetInfo".';
    'PASS: custom.attributes and custom.groupingAttributes propagate cleanly under targetInfo',
}
