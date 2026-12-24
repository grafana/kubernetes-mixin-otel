// Renders two YAML files into tmp/workload-info/ via `jsonnet -S -m`:
//   1. `workload_queries.yaml`   — recording-rule wrapper over every query under
//      `workloadInfoMode: 'targetInfo'` (including concatenated ratios, $workload
//      variable, empty/wildcard $workload edge cases, and custom attributes/grouping)
//      for `promtool check rules --enable-feature=promql-experimental-functions`.
//   2. `workload-info-test.yaml` — self-contained `promql_expr_test` suite for
//      `promtool test rules --enable-feature=promql-experimental-functions`.
local clusterQueries = import '../../../dashboards/resources/queries/cluster.libsonnet';
local workloadNamespaceQueries = import '../../../dashboards/resources/queries/workload-namespace.libsonnet';
local workloadQueries = import '../../../dashboards/resources/queries/workload.libsonnet';
local workloads = import '../../../lib/workloads.libsonnet';

local baseConfig = (import '../../../config.libsonnet')._config {
  workloadInfoMode: 'targetInfo',
};

local pascalConfig = baseConfig {
  usePascalCaseForWorkloadTypeLabelValues: true,
};

local groupedConfig = baseConfig {
  custom+: { groupingAttributes: ['env'] },
};

local customAttrConfig = baseConfig {
  custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] },
};

local allLowerTypes = 'deployment|replicaset|statefulset|daemonset|cronjob|job';
local allPascalTypes = 'Deployment|ReplicaSet|StatefulSet|DaemonSet|CronJob|Job';
local varValues = {
  k8s_cluster_name: '${cluster:pipe}',
  k8s_namespace_name: '${namespace:pipe}',
};

// Mirror Grafana's PrometheusDatasource.interpolateQueryExpr for multi-select
// variables: double-escape backslashes and RE2 metacharacters for PromQL
// double-quoted strings, and wrap multi-value selections in parentheses.
local promRegexMeta = ['.', '+', '*', '?', '(', ')', '[', ']', '{', '}', '^', '$', '|'];

local escapePromRegex(s) =
  std.foldl(
    function(acc, ch) std.strReplace(acc, ch, '\\\\' + ch),
    promRegexMeta,
    std.strReplace(s, '\\', '\\\\\\\\'),
  );

local formatWorkloadVar(workload) =
  if std.isArray(workload) then
    if std.length(workload) == 1
    then escapePromRegex(workload[0])
    else '(' + std.join('|', [escapePromRegex(w) for w in workload]) + ')'
  else
    escapePromRegex(workload);

// Substitute Grafana template variables and $__rate_interval so promtool can
// evaluate the exact expressions emitted into the dashboards.
local render(expr, cluster='c1', namespace='ns-a', type=allLowerTypes, workload='web', rateInterval='5m') =
  std.strReplace(
    std.strReplace(
      std.strReplace(
        std.strReplace(
          std.strReplace(expr, '${cluster:pipe}', cluster),
          '${namespace:pipe}',
          namespace,
        ),
        '${type:pipe}',
        type,
      ),
      '${workload}',
      formatWorkloadVar(workload),
    ),
    '$__rate_interval',
    rateInterval,
  );

local flattenQueries(mod, cfg) = std.flattenArrays([
  local v = mod[name](cfg);
  if std.isArray(v) then
    [{ name: '%s_%d' % [name, i], expr: v[i] } for i in std.range(0, std.length(v) - 1) if v[i] != '0']
  else if v != '0' then
    [{ name: name, expr: v }]
  else
    []
  for name in std.objectFieldsAll(mod)
]);

local checkRules = {
  groups: [
    {
      name: 'test.workload_namespace.info',
      rules: [
        { record: 'test:wn:%s' % q.name, expr: render(q.expr) }
        for q in flattenQueries(workloadNamespaceQueries, baseConfig)
      ] + [
        { record: 'test:wn:cpuRatioReq', expr: render(workloadNamespaceQueries.cpuUsage(baseConfig) + '/' + workloadNamespaceQueries.cpuRequests(baseConfig)) },
        { record: 'test:wn:cpuRatioLim', expr: render(workloadNamespaceQueries.cpuUsage(baseConfig) + '/' + workloadNamespaceQueries.cpuLimits(baseConfig)) },
        { record: 'test:wn:memRatioReq', expr: render(workloadNamespaceQueries.memUsage(baseConfig) + '/' + workloadNamespaceQueries.memRequests(baseConfig)) },
        { record: 'test:wn:memRatioLim', expr: render(workloadNamespaceQueries.memUsage(baseConfig) + '/' + workloadNamespaceQueries.memLimits(baseConfig)) },
      ],
    },
    {
      name: 'test.workload.info',
      rules: [
        { record: 'test:w:%s' % q.name, expr: render(q.expr) }
        for q in flattenQueries(workloadQueries, baseConfig)
      ] + [
        { record: 'test:w:cpuRatioReq', expr: render(workloadQueries.cpuUsage(baseConfig) + '/' + workloadQueries.cpuRequests(baseConfig)) },
        { record: 'test:w:cpuRatioLim', expr: render(workloadQueries.cpuUsage(baseConfig) + '/' + workloadQueries.cpuLimits(baseConfig)) },
        { record: 'test:w:memRatioReq', expr: render(workloadQueries.memUsage(baseConfig) + '/' + workloadQueries.memRequests(baseConfig)) },
        { record: 'test:w:memRatioLim', expr: render(workloadQueries.memUsage(baseConfig) + '/' + workloadQueries.memLimits(baseConfig)) },
      ],
    },
    {
      name: 'test.workload.info.edge_and_custom_variants',
      rules: [
        { record: 'test:cluster:workloadsByNamespace', expr: render(clusterQueries.workloadsByNamespace(baseConfig)) },
        { record: 'test:var:workload', expr: render(workloads.workloadVariableQuery(varValues, baseConfig)) },
        { record: 'test:w_empty:cpuUsage', expr: render(workloadQueries.cpuUsage(baseConfig), workload='') },
        { record: 'test:w_escaped:cpuUsage', expr: render(workloadQueries.cpuUsage(baseConfig), workload='.*') },
        { record: 'test:wn_grouped:cpuRequests', expr: render(workloadNamespaceQueries.cpuRequests(groupedConfig)) },
        { record: 'test:w_grouped:cpuRequests', expr: render(workloadQueries.cpuRequests(groupedConfig)) },
        { record: 'test:wn_custom_attr:cpuUsage', expr: render(workloadNamespaceQueries.cpuUsage(customAttrConfig)) },
        { record: 'test:w_custom_attr:cpuUsage', expr: render(workloadQueries.cpuUsage(customAttrConfig)) },
      ],
    },
  ],
};

local testSuite = {
  evaluation_interval: '1m',
  tests: [
    // 1. All 6 kinds resolved purely from target_info (zero k8s_*_name labels
    //    on datapoints), precedence, bare/missing target_info exclusion,
    //    multi-collector dedup with differing (job, instance), PascalCase, and
    //    $workload empty/wildcard/same-named isolation.
    {
      interval: '1m',
      name: 'six workload kinds from target_info, precedence, bare/missing exclusion, collector dedup, and filter edge cases',
      input_series: [
        // Deployment `web` (2 pods; web-a scraped by two collectors with different job/instance)
        { series: 'target_info{job="ns-a/web",instance="ns-a.web-a.app",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}', values: '1x6' },
        { series: 'target_info{job="ns-a/web-dup",instance="ns-a.web-a.app-2",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}', values: '1x6' },
        { series: 'target_info{job="ns-a/web",instance="ns-a.web-b.app",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}', values: '1x6' },
        { series: 'k8s_pod_memory_working_set_bytes{job="ns-a/web",instance="ns-a.web-a.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-a"}', values: '100x6' },
        { series: 'k8s_pod_memory_working_set_bytes{job="ns-a/web-dup",instance="ns-a.web-a.app-2",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-a"}', values: '100x6' },
        { series: 'k8s_pod_memory_working_set_bytes{job="ns-a/web",instance="ns-a.web-b.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-b"}', values: '200x6' },
        // Standalone ReplicaSet
        { series: 'target_info{job="ns-a/legacy-rs",instance="ns-a.legacy-1.app",k8s_replicaset_name="legacy-rs"}', values: '1x6' },
        { series: 'k8s_pod_memory_working_set_bytes{job="ns-a/legacy-rs",instance="ns-a.legacy-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="legacy-1"}', values: '50x6' },
        // StatefulSet sharing the name `web`
        { series: 'target_info{job="ns-a/web-sts",instance="ns-a.web-0.db",k8s_statefulset_name="web"}', values: '1x6' },
        { series: 'k8s_pod_memory_working_set_bytes{job="ns-a/web-sts",instance="ns-a.web-0.db",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-0"}', values: '400x6' },
        // DaemonSet
        { series: 'target_info{job="ns-a/agent",instance="ns-a.agent-1.agent",k8s_daemonset_name="agent"}', values: '1x6' },
        { series: 'k8s_pod_memory_working_set_bytes{job="ns-a/agent",instance="ns-a.agent-1.agent",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="agent-1"}', values: '60x6' },
        // CronJob (carries both k8s_cronjob_name and k8s_job_name)
        { series: 'target_info{job="ns-a/nightly",instance="ns-a.nightly-1.job",k8s_cronjob_name="nightly",k8s_job_name="nightly-29000"}', values: '1x6' },
        { series: 'k8s_pod_memory_working_set_bytes{job="ns-a/nightly",instance="ns-a.nightly-1.job",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="nightly-1"}', values: '70x6' },
        // Standalone Job
        { series: 'target_info{job="ns-a/migrate",instance="ns-a.migrate-1.job",k8s_job_name="migrate"}', values: '1x6' },
        { series: 'k8s_pod_memory_working_set_bytes{job="ns-a/migrate",instance="ns-a.migrate-1.job",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="migrate-1"}', values: '80x6' },
        // Bare pod (target_info without any owner label) and pod with no target_info at all
        { series: 'target_info{job="ns-a/bare",instance="ns-a.bare-1.app"}', values: '1x6' },
        { series: 'k8s_pod_memory_working_set_bytes{job="ns-a/bare",instance="ns-a.bare-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="bare-1"}', values: '999x6' },
        { series: 'k8s_pod_memory_working_set_bytes{job="ns-a/noinfo",instance="ns-a.noinfo-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="noinfo-1"}', values: '888x6' },
        // Phase series for $workload variable
        { series: 'k8s_pod_phase{job="ns-a/web",instance="ns-a.web-a.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-a"}', values: '2x6' },
        { series: 'k8s_pod_phase{job="ns-a/nightly",instance="ns-a.nightly-1.job",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="nightly-1"}', values: '3x6' },
        { series: 'k8s_pod_phase{job="ns-a/bare",instance="ns-a.bare-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="bare-1"}', values: '2x6' },
      ],
      promql_expr_test: [
        {
          expr: render(workloadNamespaceQueries.memUsage(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="deployment"}', value: 300 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="legacy-rs", workload_type="replicaset"}', value: 50 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="statefulset"}', value: 400 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="agent", workload_type="daemonset"}', value: 60 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="nightly", workload_type="cronjob"}', value: 70 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="migrate", workload_type="job"}', value: 80 },
          ],
        },
        {
          expr: render(workloadNamespaceQueries.memUsage(pascalConfig), type=allPascalTypes),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="Deployment"}', value: 300 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="legacy-rs", workload_type="ReplicaSet"}', value: 50 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="StatefulSet"}', value: 400 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="agent", workload_type="DaemonSet"}', value: 60 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="nightly", workload_type="CronJob"}', value: 70 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="migrate", workload_type="Job"}', value: 80 },
          ],
        },
        // Same-named Deployment `web` vs StatefulSet `web` isolated by $type on resources/workload
        {
          expr: render(workloadQueries.memUsage(baseConfig), type='deployment', workload='web'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="web-a"}', value: 100 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="web-b"}', value: 200 },
          ],
        },
        {
          expr: render(workloadQueries.memUsage(baseConfig), type='statefulset', workload='web'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="web-0"}', value: 400 },
          ],
        },
        // Per-kind guards inside info() keep Deployment-owned RS and CronJob-owned Job out of lower branches
        {
          expr: render(workloadQueries.memUsage(baseConfig), type='replicaset', workload='web-rs-1'),
          eval_time: '5m',
          exp_samples: [],
        },
        {
          expr: render(workloadQueries.memUsage(baseConfig), type='job', workload='nightly-29000'),
          eval_time: '5m',
          exp_samples: [],
        },
        // Empty and regex-metacharacter $workload values are escaped literally
        // and must never pass through bare or missing-target_info pods
        {
          expr: render(workloadQueries.memUsage(baseConfig), type='deployment', workload=''),
          eval_time: '5m',
          exp_samples: [],
        },
        {
          expr: render(workloadQueries.memUsage(baseConfig), type='deployment', workload='.*'),
          eval_time: '5m',
          exp_samples: [],
        },
        // $workload variable resolves from target_info and excludes bare pods
        {
          expr: render(workloads.workloadVariableQuery(varValues, baseConfig), type='deployment|cronjob'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{workload="web"}', value: 1 },
            { labels: '{workload="nightly"}', value: 1 },
          ],
        },
      ],
    },

    // 2. Concatenated ratios, activeOnly, and multi-container pod behavior
    {
      interval: '1m',
      name: 'concatenated ratios, activeOnly exclusion, and multi-container pod vs container behavior under targetInfo',
      input_series: [
        // Single-container Deployment `api`: CPU rate 0.5 cores/s, mem 500, req 1 CPU / 1000 mem, lim 2 CPU / 2000 mem
        { series: 'target_info{job="ns-a/api",instance="ns-a.api-1.app",k8s_deployment_name="api",k8s_replicaset_name="api-rs"}', values: '1x6' },
        { series: 'k8s_pod_cpu_time_seconds_total{job="ns-a/api",instance="ns-a.api-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1"}', values: '0+30x5' },
        { series: 'k8s_pod_memory_working_set_bytes{job="ns-a/api",instance="ns-a.api-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1"}', values: '500x6' },
        { series: 'k8s_pod_phase{job="ns-a/api",instance="ns-a.api-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1"}', values: '2x6' },
        { series: 'k8s_container_cpu_request{job="ns-a/api",instance="ns-a.api-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1",k8s_container_name="app"}', values: '1x6' },
        { series: 'k8s_container_memory_limit_bytes{job="ns-a/api",instance="ns-a.api-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1",k8s_container_name="app"}', values: '2000x6' },
        // Completed Job excluded by activeOnly
        { series: 'target_info{job="ns-a/done",instance="ns-a.done-1.main",k8s_job_name="done"}', values: '1x6' },
        { series: 'k8s_pod_phase{job="ns-a/done",instance="ns-a.done-1.main",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="done-1"}', values: '3x6' },
        { series: 'k8s_container_cpu_request{job="ns-a/done",instance="ns-a.done-1.main",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="done-1",k8s_container_name="main"}', values: '1x6' },
        // Multi-container Deployment `multi`: pod metrics lack instance (with duplicate (job, "") target_info
        // in TSDB to prove instance!="" prevents duplicate errors), while container requests carry per-container instance.
        { series: 'target_info{job="ns-a/multi",k8s_deployment_name="multi",k8s_pod_name="multi-1"}', values: '1x6' },
        { series: 'target_info{job="ns-a/multi",k8s_deployment_name="multi",k8s_pod_name="multi-2"}', values: '1x6' },
        { series: 'target_info{job="ns-a/multi",instance="ns-a.multi-1.app",k8s_deployment_name="multi"}', values: '1x6' },
        { series: 'target_info{job="ns-a/multi",instance="ns-a.multi-1.sidecar",k8s_deployment_name="multi"}', values: '1x6' },
        { series: 'k8s_pod_memory_working_set_bytes{job="ns-a/multi",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="multi-1"}', values: '300x6' },
        { series: 'k8s_pod_phase{job="ns-a/multi",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="multi-1"}', values: '2x6' },
        { series: 'k8s_container_cpu_request{job="ns-a/multi",instance="ns-a.multi-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="multi-1",k8s_container_name="app"}', values: '0.7x6' },
        { series: 'k8s_container_cpu_request{job="ns-a/multi",instance="ns-a.multi-1.sidecar",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="multi-1",k8s_container_name="sidecar"}', values: '0.3x6' },
      ],
      promql_expr_test: [
        // workload-namespace: multi-container pod requests survive via per-container instance + unguarded activeOnly
        {
          expr: render(workloadNamespaceQueries.cpuRequests(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="api", workload_type="deployment"}', value: 1 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="multi", workload_type="deployment"}', value: 1 },
          ],
        },
        // workload-namespace: pod usage omits multi-container pod cleanly without failing on duplicate (job, "") target_info
        {
          expr: render(workloadNamespaceQueries.memUsage(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="api", workload_type="deployment"}', value: 500 },
          ],
        },
        // Concatenated ratios on both dashboards
        {
          expr: render(workloadNamespaceQueries.cpuUsage(baseConfig) + '/' + workloadNamespaceQueries.cpuRequests(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="api", workload_type="deployment"}', value: 0.5 },
          ],
        },
        {
          expr: render(workloadQueries.cpuUsage(baseConfig) + '/' + workloadQueries.cpuRequests(baseConfig), type='deployment', workload='api'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="api-1"}', value: 0.5 },
          ],
        },
        {
          expr: render(workloadQueries.memUsage(baseConfig) + '/' + workloadQueries.memLimits(baseConfig), type='deployment', workload='api'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="api-1"}', value: 0.25 },
          ],
        },
        // resources/workload: multi-container container requests still populate via unguarded activeOnly
        {
          expr: render(workloadQueries.cpuRequests(baseConfig), type='deployment', workload='multi'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="multi-1"}', value: 1 },
          ],
        },
      ],
    },

    // 3. Multi-interface per-pod averaged network bandwidth via info(rate(...))
    {
      interval: '1m',
      name: 'multi-interface per-pod averaged bandwidth resolved from target_info',
      input_series: [
        { series: 'target_info{job="ns-a/net",instance="ns-a.net-1.app",k8s_deployment_name="net"}', values: '1x6' },
        { series: 'target_info{job="ns-a/net",instance="ns-a.net-2.app",k8s_deployment_name="net"}', values: '1x6' },
        { series: 'k8s_pod_network_io_bytes_total{job="ns-a/net",instance="ns-a.net-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="net-1",interface="eth0",direction="receive"}', values: '0+60x5' },
        { series: 'k8s_pod_network_io_bytes_total{job="ns-a/net",instance="ns-a.net-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="net-1",interface="eth1",direction="receive"}', values: '0+120x5' },
        { series: 'k8s_pod_network_io_bytes_total{job="ns-a/net",instance="ns-a.net-2.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="net-2",interface="eth0",direction="receive"}', values: '0+300x5' },
      ],
      promql_expr_test: [
        {
          expr: render(workloadNamespaceQueries.receiveBandwidth(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="net", workload_type="deployment"}', value: 64 },
          ],
        },
        {
          expr: render(workloadNamespaceQueries.avgContainerReceiveBandwidth(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="net", workload_type="deployment"}', value: 32 },
          ],
        },
        {
          expr: render(workloadQueries.receiveBandwidth(baseConfig), type='deployment', workload='net'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="net-1"}', value: 24 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="net-2"}', value: 40 },
          ],
        },
      ],
    },

    // 4. Monotonic podCount and cluster.workloadsByNamespace + custom.groupingAttributes
    {
      interval: '1m',
      name: 'monotonic podCount, cluster workloadsByNamespace, and custom.groupingAttributes under targetInfo',
      input_series: [
        // Deployment `web` (env="prod"): 1 Running pod + 1 Pending pod
        { series: 'target_info{job="ns-a/web",instance="ns-a.web-1.app",k8s_deployment_name="web",k8s_replicaset_name="web-rs"}', values: '1x6' },
        { series: 'target_info{job="ns-a/web",instance="ns-a.web-2.app",k8s_deployment_name="web",k8s_replicaset_name="web-rs"}', values: '1x6' },
        { series: 'k8s_pod_phase{env="prod",job="ns-a/web",instance="ns-a.web-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-1"}', values: '2x6' },
        { series: 'k8s_pod_phase{env="prod",job="ns-a/web",instance="ns-a.web-2.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-2"}', values: '1x6' },
        { series: 'k8s_pod_memory_working_set_bytes{env="prod",job="ns-a/web",instance="ns-a.web-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-1"}', values: '100x6' },
        { series: 'k8s_container_memory_request_bytes{env="prod",job="ns-a/web",instance="ns-a.web-1.app",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-1",k8s_container_name="app"}', values: '200x6' },
        // StatefulSet `web` (env="staging"): 1 Running pod
        { series: 'target_info{job="ns-a/web-sts",instance="ns-a.web-0.db",k8s_statefulset_name="web"}', values: '1x6' },
        { series: 'k8s_pod_phase{env="staging",job="ns-a/web-sts",instance="ns-a.web-0.db",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-0"}', values: '2x6' },
        // Finished Job with stale Running=2 from old collector + Succeeded=3 from new collector
        { series: 'target_info{job="ns-a/batch-old",instance="ns-a.batch-1.job",k8s_job_name="batch"}', values: '1x6' },
        { series: 'target_info{job="ns-a/batch-new",instance="ns-a.batch-1.job",k8s_job_name="batch"}', values: '1x6' },
        { series: 'k8s_pod_phase{env="prod",job="ns-a/batch-old",instance="ns-a.batch-1.job",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="batch-1"}', values: '2x6' },
        { series: 'k8s_pod_phase{env="prod",job="ns-a/batch-new",instance="ns-a.batch-1.job",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="batch-1"}', values: '3x6' },
      ],
      promql_expr_test: [
        {
          expr: render(workloadNamespaceQueries.podCount(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="deployment"}', value: 1 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="statefulset"}', value: 1 },
          ],
        },
        {
          expr: render(clusterQueries.workloadsByNamespace(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a"}', value: 2 },
          ],
        },
        {
          expr: render(workloadNamespaceQueries.memUsage(groupedConfig) + '/' + workloadNamespaceQueries.memRequests(groupedConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{env="prod", k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="deployment"}', value: 0.5 },
          ],
        },
        {
          expr: render(clusterQueries.workloadsByNamespace(groupedConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{env="prod", k8s_cluster_name="c1", k8s_namespace_name="ns-a"}', value: 1 },
            { labels: '{env="staging", k8s_cluster_name="c1", k8s_namespace_name="ns-a"}', value: 1 },
          ],
        },
      ],
    },
  ],
};

{
  'workload_queries.yaml': std.manifestYamlDoc(checkRules),
  'workload-info-test.yaml': std.manifestYamlDoc(testSuite),
}
