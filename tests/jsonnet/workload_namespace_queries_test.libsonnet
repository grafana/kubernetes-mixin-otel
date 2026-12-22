local queries = import '../../dashboards/resources/queries/workload-namespace.libsonnet';
local variables = import '../../dashboards/resources/variables/workload-namespace.libsonnet';

local config = (import '../../config.libsonnet')._config;

local configWithCustomAttributes = config {
  custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] },
};

local configWithGrouping = config {
  custom+: { groupingAttributes: ['env'] },
};

local pascalConfig = config {
  usePascalCaseForWorkloadTypeLabelValues: true,
};

{
  testWorkloadNamespace_SingleScanAndSingleActiveOnly:
    // Each usage/request/limit query must scan its primary metric once and
    // apply activeOnly once (a single per-UID k8s_pod_phase scan), never 6x
    // per workload kind.
    local usageCases = {
      cpuUsage: 'k8s_pod_cpu_time_seconds_total',
      memUsage: 'k8s_pod_memory_working_set_bytes',
    };
    local usageFailures = [
      '%s: %s' % [name, queries[name](config)]
      for name in std.objectFields(usageCases)
      if !std.startsWith(queries[name](config), 'sum by (k8s_cluster_name, k8s_namespace_name, workload, workload_type) (')
         || std.length(std.findSubstr(usageCases[name] + '{', queries[name](config))) != 1
    ];
    assert usageFailures == [] :
           'usage queries must use single-scan labelWorkload + outer sum by workload.\n%s' % std.join('\n', usageFailures);

    local activeCases = {
      cpuRequests: 'k8s_container_cpu_request',
      cpuLimits: 'k8s_container_cpu_limit',
      memRequests: 'k8s_container_memory_request_bytes',
      memLimits: 'k8s_container_memory_limit_bytes',
    };
    local activeFailures = [
      '%s: %s' % [name, queries[name](config)]
      for name in std.objectFields(activeCases)
      if !std.startsWith(queries[name](config), 'sum by (k8s_cluster_name, k8s_namespace_name, workload, workload_type) (')
         || std.length(std.findSubstr(activeCases[name] + '{', queries[name](config))) != 1
         || std.length(std.findSubstr('k8s_pod_phase{', queries[name](config))) != 1
    ];
    assert activeFailures == [] :
           'requests/limits must scan the metric once and apply activeOnly once (1 k8s_pod_phase ref).\n%s' % std.join('\n', activeFailures);
    'PASS: single-scan usage and single-activeOnly requests/limits',

  testWorkloadNamespace_PodCountMonotonicDedup:
    local q = queries.podCount(config);
    // Dedup collector replicas per pod UID before checking `== 2` so stale
    // Running samples lose to terminal phases without old incarnations hiding
    // recreated pods, then collapse reused pod names via group by before counting.
    assert std.startsWith(q, 'count by (k8s_cluster_name, k8s_namespace_name, workload, workload_type) (')
           && std.member(q, 'group by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_deployment_name, k8s_replicaset_name, k8s_statefulset_name, k8s_daemonset_name, k8s_job_name, k8s_cronjob_name) (')
           && std.member(q, 'max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_deployment_name, k8s_replicaset_name, k8s_statefulset_name, k8s_daemonset_name, k8s_job_name, k8s_cronjob_name, k8s_pod_uid) (')
           && std.member(q, ') == 2)')
           && std.length(std.findSubstr('k8s_pod_phase{', q)) == 1 :
           'podCount must dedup per pod UID, filter == 2, and group by pod name before counting on a single k8s_pod_phase scan.\nGot:\n%s' % q;
    'PASS: podCount monotonic per-UID phase dedup and reused-name collapse',

  testWorkloadNamespace_ResourceQuotas:
    // cpuQuotaRequests must scale requests.cpu (millicores) before taking the
    // namespace minimum with bare resource="cpu" (already in whole cores).
    local cpuReq = queries.cpuQuotaRequests(config);
    assert std.member(cpuReq, 'resource="requests.cpu"')
           && std.member(cpuReq, 'resource="cpu"')
           && std.member(cpuReq, ' / 1000) or max by (')
           && std.length(std.findSubstr('/ 1000', cpuReq)) == 1
           && !std.endsWith(cpuReq, ' / 1000)')
           && std.member(cpuReq, 'max by (k8s_cluster_name, k8s_namespace_name, k8s_resourcequota_name, resource) (')
           && std.member(cpuReq, 'sum(min by (k8s_cluster_name, k8s_namespace_name) (')
           && !std.member(cpuReq, 'scalar(') :
           'cpuQuotaRequests must normalize requests.cpu by 1000 before unioning with unscaled bare cpu and taking min per namespace.\nGot:\n%s' % cpuReq;
    local cases = [
      { name: 'cpuQuotaLimits', matcher: 'resource="limits.cpu"', divided: true },
      { name: 'memoryQuotaRequests', matcher: 'resource=~"(requests[.])?memory"', divided: false },
      { name: 'memoryQuotaLimits', matcher: 'resource="limits.memory"', divided: false },
    ];
    local failures = [
      '%s: %s' % [c.name, q]
      for c in cases
      for q in [queries[c.name](config)]
      if !std.member(q, 'k8s_resource_quota_hard_limit{')
         || !std.member(q, c.matcher)
         || !std.member(q, 'max by (k8s_cluster_name, k8s_namespace_name, k8s_resourcequota_name, resource) (')
         || !std.member(q, 'sum(min by (k8s_cluster_name, k8s_namespace_name) (')
         || std.member(q, 'scalar(')
         || (c.divided && !std.member(q, ' / 1000)'))
         || (!c.divided && std.member(q, '/ 1000'))
    ];
    assert failures == [] :
           'resource quota queries must dedup per quota, take tightest per namespace, sum ungrouped, scale *.cpu by 1000, and omit scalar().\n%s' % std.join('\n', failures);
    // Ungrouped quota reference lines must ignore custom.groupingAttributes so legends stay fixed.
    assert queries.cpuQuotaRequests(configWithGrouping) == queries.cpuQuotaRequests(config) :
           'quota reference lines must stay ungrouped even with custom.groupingAttributes.';
    'PASS: resource quota unit normalization, dedup, tightest-per-namespace min, and ungrouped sum',

  testWorkloadNamespace_NetworkAvgPreservesPodAndPlaceholdersZero:
    local rxAvg = queries.avgContainerReceiveBandwidth(config);
    local txAvg = queries.avgContainerTransmitBandwidth(config);
    assert std.member(rxAvg, 'avg by (k8s_cluster_name, k8s_namespace_name, workload, workload_type) (')
           && std.member(rxAvg, 'sum by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_deployment_name,')
           && std.member(rxAvg, 'direction="receive"')
           && std.member(txAvg, 'direction="transmit"') :
           'avgContainer*Bandwidth must sum interfaces per pod (preserving k8s_pod_name) before averaging by workload.\nGot:\n%s\n%s' % [rxAvg, txAvg];
    local cols = queries.networkColumns(config);
    assert std.length(cols) == 6
           && cols[0] == queries.receiveBandwidth(config)
           && cols[1] == queries.transmitBandwidth(config)
           && cols[2:] == ['0', '0', '0', '0']
           && queries.rateReceivedPackets(config) == '0'
           && queries.rateTransmittedPackets(config) == '0'
           && queries.rateReceivedPacketsDropped(config) == '0'
           && queries.rateTransmittedPacketsDropped(config) == '0' :
           'packet/drop queries must return 0 placeholders.';
    'PASS: network avg preserves k8s_pod_name and packet/drop placeholders return 0',

  testWorkloadNamespace_CustomAttributesAndGrouping:
    // Verify custom.attributes propagates into every selector, including the activeOnly selector and both cpuQuotaRequests branches.
    assert std.length(std.findSubstr('env="prod"', queries.cpuUsage(configWithCustomAttributes))) == 1
           && std.length(std.findSubstr('env="prod"', queries.cpuRequests(configWithCustomAttributes))) == 2
           && std.length(std.findSubstr('env="prod"', queries.cpuQuotaRequests(configWithCustomAttributes))) == 2
           && std.length(std.findSubstr('env="prod"', queries.avgContainerReceiveBandwidth(configWithCustomAttributes))) == 1 :
           'custom.attributes must reach every selector.';
    // Verify custom.groupingAttributes propagates through every inner max/sum and outer by.
    local cpuReq = queries.cpuRequests(configWithGrouping);
    assert std.startsWith(cpuReq, 'sum by (k8s_cluster_name, k8s_namespace_name, workload, workload_type, env) (')
           && std.member(cpuReq, 'sum by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_deployment_name, k8s_replicaset_name, k8s_statefulset_name, k8s_daemonset_name, k8s_job_name, k8s_cronjob_name, env) (')
           && std.member(cpuReq, 'max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_container_name, k8s_deployment_name, k8s_replicaset_name, k8s_statefulset_name, k8s_daemonset_name, k8s_job_name, k8s_cronjob_name, env) (') :
           'custom.groupingAttributes must propagate through every inner and outer by clause.\nGot:\n%s' % cpuReq;
    local podCountGrouped = queries.podCount(configWithGrouping);
    assert std.startsWith(podCountGrouped, 'count by (k8s_cluster_name, k8s_namespace_name, workload, workload_type, env) (')
           && std.member(podCountGrouped, 'group by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_deployment_name, k8s_replicaset_name, k8s_statefulset_name, k8s_daemonset_name, k8s_job_name, k8s_cronjob_name, env) (')
           && std.member(podCountGrouped, 'max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_deployment_name, k8s_replicaset_name, k8s_statefulset_name, k8s_daemonset_name, k8s_job_name, k8s_cronjob_name, k8s_pod_uid, env) (') :
           'podCount must propagate custom.groupingAttributes through count, group, and per-UID max.\nGot:\n%s' % podCountGrouped;
    'PASS: custom.attributes and custom.groupingAttributes propagate cleanly',

  testWorkloadNamespace_DashboardTablesLegendsLinksAndTypeVariable:
    local dashboard = (import '../../dashboards/resources.libsonnet').grafanaDashboards['k8s-resources-workloads-namespace.json'];
    local panels = dashboard.panels;
    local tsPanels = [p for p in panels if p.type == 'timeseries'];
    local tables = [p for p in panels if p.type == 'table'];

    assert std.all([p.datasource.uid == '${datasource}' for p in panels]) :
           'every panel must use ${datasource}.';

    // Non-'0' timeseries legends must use cluster/namespace/workload - workload_type,
    // quota lines keep their fixed legends, and '0' placeholder panels keep __auto.
    local badLegends = [
      '%s: %s (expr=%s)' % [p.title, t.legendFormat, t.expr]
      for p in tsPanels
      for t in p.targets
      if (t.expr == '0' && t.legendFormat != '__auto')
         || (t.expr != '0' && !std.member(['{{k8s_cluster_name}}/{{k8s_namespace_name}}/{{workload}} - {{workload_type}}', 'quota - requests', 'quota - limits'], t.legendFormat))
    ];
    assert badLegends == [] :
           'timeseries legends must guard "0" targets and preserve quota labels.\nBad:\n%s' % std.join('\n', badLegends);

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
         || org.renameByName.workload != 'Workload'
         || org.renameByName.workload_type != 'Type'
         || std.objectHas(org.renameByName, 'workload_type 1')
         || org.excludeByName != { Time: true }
         || org.indexByName.k8s_cluster_name != 0
         || org.indexByName.k8s_namespace_name != 1
         || org.indexByName.workload != 2
         || org.indexByName.workload_type != 3
         || org.indexByName['Value #A'] != 4
    ];
    assert badTables == [] :
           'all 3 tables (including Current Network Usage) must merge on 4 identity columns without "0" targets.\nBad: %s' % std.join(', ', badTables);

    local netTable = [p for p in tables if p.title == 'Current Network Usage'][0];
    local netOrg = [t for t in netTable.transformations if t.id == 'organize'][0].options;
    assert std.length(netTable.targets) == 2
           && !std.objectHas(netOrg.renameByName, 'Value #C')
           && !std.objectHas(netOrg.indexByName, 'Value #C')
           && netOrg.indexByName['Value #B'] == 5 :
           'Current Network Usage must drop trailing "0" targets C..F.';

    local urls = [
      l.url
      for p in tables
      for o in p.fieldConfig.overrides
      if o.matcher.options == 'Workload'
      for prop in o.properties
      if prop.id == 'links'
      for l in prop.value
    ];
    assert std.length(urls) == 3 && std.all([
      std.member(u, 'var-cluster=${__data.fields.Cluster:percentencode}&var-namespace=${__data.fields.Namespace}&var-type=${__data.fields.Type}&var-workload=${__data.fields.Workload:percentencode}')
      for u in urls
    ]) :
           'all 3 table Workload links must pass row Cluster/Namespace/Type/Workload.\nGot: %s' % std.toString(urls);

    // $type custom variable must explicitly open with All selected.
    local typeVar = [v for v in dashboard.templating.list if v.name == 'type'][0];
    assert typeVar.type == 'custom'
           && typeVar.query == 'deployment,replicaset,statefulset,daemonset,cronjob,job'
           && typeVar.current == { selected: true, text: 'All', value: '$__all' }
           && typeVar.options[0] == { selected: true, text: 'All', value: '$__all' }
           && std.length(typeVar.options) == 7 :
           '$type must open with All selected and list all 6 kinds.\nGot: %s' % std.toString(typeVar);

    local pascalTypeVar = variables.workloadNamespace(pascalConfig).workload_type;
    assert pascalTypeVar.query == 'Deployment,ReplicaSet,StatefulSet,DaemonSet,CronJob,Job' :
           '$type must honor usePascalCaseForWorkloadTypeLabelValues.\nGot: %s' % pascalTypeVar.query;
    'PASS: workload-namespace dashboard tables, legends, links, and $type variable',
}
