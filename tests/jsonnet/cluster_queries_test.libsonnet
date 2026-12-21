local cluster = import '../../dashboards/resources/queries/cluster.libsonnet';

local config = (import '../../config.libsonnet')._config;

local configWithCustomAttributes = config {
  custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] },
};

local configWithGrouping = config {
  custom+: { groupingAttributes: ['env'] },
};

local expectedCpuUsageByNamespace =
  'sum by (k8s_cluster_name, k8s_namespace_name) (max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name) (rate(k8s_pod_cpu_time_seconds_total{k8s_cluster_name=~"${cluster:pipe}"}[$__rate_interval])))';

local expectedMemoryUsageByNamespace =
  'sum by (k8s_cluster_name, k8s_namespace_name) (max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name) (k8s_pod_memory_working_set_bytes{k8s_cluster_name=~"${cluster:pipe}"}))';

{
  testCpuUsageByNamespace:
    local result = cluster.cpuUsageByNamespace(config);
    assert result == expectedCpuUsageByNamespace :
           'cpuUsageByNamespace failed.\nExpected:\n%s\n\nGot:\n%s' % [expectedCpuUsageByNamespace, result];
    'PASS: cpuUsageByNamespace',

  testCustomAttributesOnCpuUsageByNamespace:
    local result = cluster.cpuUsageByNamespace(configWithCustomAttributes);
    local expected = 'sum by (k8s_cluster_name, k8s_namespace_name) (max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name) (rate(k8s_pod_cpu_time_seconds_total{env="prod", k8s_cluster_name=~"${cluster:pipe}"}[$__rate_interval])))';
    assert result == expected :
           'customAttributes not applied to cpuUsageByNamespace.\nExpected:\n%s\n\nGot:\n%s' % [expected, result];
    'PASS: customAttributes applied to cpuUsageByNamespace',

  testMemoryUsageByNamespace:
    local result = cluster.memoryUsageByNamespace(config);
    assert result == expectedMemoryUsageByNamespace :
           'memoryUsageByNamespace failed.\nExpected:\n%s\n\nGot:\n%s' % [expectedMemoryUsageByNamespace, result];
    'PASS: memoryUsageByNamespace',

  testCustomAttributesOnMemoryUsageByNamespace:
    local result = cluster.memoryUsageByNamespace(configWithCustomAttributes);
    local expected = 'sum by (k8s_cluster_name, k8s_namespace_name) (max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name) (k8s_pod_memory_working_set_bytes{env="prod", k8s_cluster_name=~"${cluster:pipe}"}))';
    assert result == expected :
           'customAttributes not applied to memoryUsageByNamespace.\nExpected:\n%s\n\nGot:\n%s' % [expected, result];
    'PASS: customAttributes applied to memoryUsageByNamespace',

  testWorkloadsByNamespace_SingleScanDistinctActiveCount:
    local result = cluster.workloadsByNamespace(config);
    assert std.startsWith(result, 'count by (k8s_cluster_name, k8s_namespace_name) (group by (k8s_cluster_name, k8s_namespace_name, workload, workload_type) (')
           && std.member(result, 'max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_deployment_name, k8s_replicaset_name, k8s_statefulset_name, k8s_daemonset_name, k8s_job_name, k8s_cronjob_name, k8s_pod_uid) (')
           && std.length(std.findSubstr('k8s_pod_phase{', result)) == 1
           && std.member(result, '>= 1) <= 2)')
           && !std.member(result, '${type:pipe}') :
           'workloadsByNamespace must dedup per pod UID and count distinct active workloads per namespace in a single scan without $type.\nGot:\n%s' % result;
    assert std.member(cluster.workloadsByNamespace(configWithCustomAttributes), 'env="prod"') :
           'custom.attributes must propagate into workloadsByNamespace.';
    local grouped = cluster.workloadsByNamespace(configWithGrouping);
    assert std.startsWith(grouped, 'count by (k8s_cluster_name, k8s_namespace_name, env) (group by (k8s_cluster_name, k8s_namespace_name, workload, workload_type, env) (')
           && std.member(grouped, 'max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_deployment_name, k8s_replicaset_name, k8s_statefulset_name, k8s_daemonset_name, k8s_job_name, k8s_cronjob_name, k8s_pod_uid, env) (') :
           'custom.groupingAttributes must propagate through every aggregation in workloadsByNamespace.\nGot:\n%s' % grouped;
    'PASS: workloadsByNamespace counts distinct active workloads with per-UID phase dedup, custom attributes, and grouping',

  testClusterDashboard_QuotaTablesMergeWithExplicitRefIds:
    local dashboard = (import '../../dashboards/resources.libsonnet').grafanaDashboards['k8s-resources-cluster.json'];
    local tables = [p for p in dashboard.panels if p.type == 'table'];
    local quotaTables = [p for p in tables if std.member(['CPU Quota', 'Memory Requests by Namespace'], p.title)];
    local placeholderTables = [p for p in tables if std.member(['Current Network Usage', 'Current Storage IO'], p.title)];
    assert std.length(quotaTables) == 2 && std.length(placeholderTables) == 2 :
           'expected 2 quota tables and 2 placeholder tables on Cluster dashboard.';

    local badQuota = [
      p.title
      for p in quotaTables
      if [t.id for t in p.transformations] != ['merge', 'organize']
         || [t.refId for t in p.targets] != ['B', 'C']
         || std.any([std.get(t, 'expr', '') == '0' for t in p.targets])
         || local org = [t for t in p.transformations if t.id == 'organize'][0].options;
         org.renameByName.k8s_cluster_name != 'Cluster'
         || org.renameByName.k8s_namespace_name != 'Namespace'
         || std.objectHas(org.renameByName, 'Value #A')
         || std.objectHas(org.renameByName, 'Value #D')
         || !std.objectHas(org.renameByName, 'Value #B')
         || !std.objectHas(org.renameByName, 'Value #C')
         || org.excludeByName != { Time: true }
         || org.indexByName != { k8s_cluster_name: 0, k8s_namespace_name: 1, 'Value #B': 2, 'Value #C': 3 }
    ];
    assert badQuota == [] :
           'CPU Quota and Memory Requests by Namespace must merge on cluster+namespace with explicit refIds B and C.\nBad: %s' % std.join(', ', badQuota);

    // All-'0' tables keep the existing joinByField workaround untouched.
    local badPlaceholder = [
      p.title
      for p in placeholderTables
      if [t.id for t in p.transformations] != ['joinByField', 'organize']
         || [t for t in p.transformations if t.id == 'joinByField'][0].options.byField != 'Time'
    ];
    assert badPlaceholder == [] :
           'all-placeholder tables must keep joinByField(byField: Time).\nBad: %s' % std.join(', ', badPlaceholder);

    local urls = [
      l.url
      for p in quotaTables
      for o in p.fieldConfig.overrides
      if o.matcher.options == 'Namespace'
      for prop in o.properties
      if prop.id == 'links'
      for l in prop.value
    ];
    assert std.length(urls) == 2 && std.all([
      std.member(u, 'var-cluster=${__data.fields.Cluster:percentencode}&var-namespace=${__data.fields.Namespace}')
      for u in urls
    ]) :
           'Cluster quota table Namespace links must pass the row Cluster percent-encoded.\nGot: %s' % std.toString(urls);
    'PASS: Cluster quota tables merge with explicit refIds B/C and row-scoped Namespace links',
}
