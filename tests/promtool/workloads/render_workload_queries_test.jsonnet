// Renders a self-contained promtool `promql_expr_test` suite from the actual
// workload, workload-namespace, namespace-by-workload, and cluster dashboard
// queries. Executed by `make test-workload-queries` into gitignored
// `tmp/workloads-test.yaml`.
local namespaceByWorkloadQueries = import '../../../dashboards/network-usage/queries/namespace-by-workload.libsonnet';
local clusterQueries = import '../../../dashboards/resources/queries/cluster.libsonnet';
local workloadNamespaceQueries = import '../../../dashboards/resources/queries/workload-namespace.libsonnet';
local workloadQueries = import '../../../dashboards/resources/queries/workload.libsonnet';
local workloads = import '../../../lib/workloads.libsonnet';

local baseConfig = (import '../../../config.libsonnet')._config;

local pascalConfig = baseConfig {
  usePascalCaseForWorkloadTypeLabelValues: true,
};

local groupedConfig = baseConfig {
  custom+: { groupingAttributes: ['env'] },
};

local allLowerTypes = 'deployment|replicaset|statefulset|daemonset|cronjob|job';
local allPascalTypes = 'Deployment|ReplicaSet|StatefulSet|DaemonSet|CronJob|Job';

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

local suite = {
  evaluation_interval: '1m',
  tests: [
    // 1. All 6 kinds, Deployment->ReplicaSet & CronJob->Job precedence, bare-pod
    //    exclusion, same-named workloads, PascalCase, $type edge cases, and
    //    $workload variable + selector isolation.
    {
      interval: '1m',
      name: 'six workload kinds, owner precedence, bare-pod exclusion, $type filtering, and PascalCase',
      input_series: [
        // Deployment `web` (carries both k8s_deployment_name and k8s_replicaset_name) + duplicate collector scrape
        {
          series: 'k8s_pod_memory_working_set_bytes{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-a",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}',
          values: '100x5',
        },
        {
          series: 'k8s_pod_memory_working_set_bytes{collector="b",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-a",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}',
          values: '100x5',
        },
        {
          series: 'k8s_pod_memory_working_set_bytes{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-b",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}',
          values: '200x5',
        },
        // Standalone ReplicaSet
        {
          series: 'k8s_pod_memory_working_set_bytes{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="legacy-1",k8s_replicaset_name="legacy-rs"}',
          values: '50x5',
        },
        // StatefulSet sharing the name `web` with the Deployment above
        {
          series: 'k8s_pod_memory_working_set_bytes{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-0",k8s_statefulset_name="web"}',
          values: '400x5',
        },
        // DaemonSet
        {
          series: 'k8s_pod_memory_working_set_bytes{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="agent-1",k8s_daemonset_name="agent"}',
          values: '60x5',
        },
        // CronJob (carries both k8s_cronjob_name and k8s_job_name)
        {
          series: 'k8s_pod_memory_working_set_bytes{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="nightly-pod",k8s_cronjob_name="nightly",k8s_job_name="nightly-29000"}',
          values: '70x5',
        },
        // Standalone Job
        {
          series: 'k8s_pod_memory_working_set_bytes{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="migrate-pod",k8s_job_name="migrate"}',
          values: '80x5',
        },
        // Bare/unowned pod (must be excluded)
        {
          series: 'k8s_pod_memory_working_set_bytes{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="bare-pod"}',
          values: '999x5',
        },
        // k8s_pod_phase series for $workload variable query_result tests
        {
          series: 'k8s_pod_phase{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-a",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}',
          values: '2x5',
        },
        {
          series: 'k8s_pod_phase{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-0",k8s_statefulset_name="web"}',
          values: '2x5',
        },
        {
          series: 'k8s_pod_phase{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="nightly-pod",k8s_cronjob_name="nightly",k8s_job_name="nightly-29000"}',
          values: '3x5',
        },
        {
          series: 'k8s_pod_phase{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="bare-pod"}',
          values: '2x5',
        },
      ],
      promql_expr_test: [
        // All 6 kinds with lowercase defaults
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
        // PascalCase workload_type values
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
        // $type = deployment
        {
          expr: render(workloadNamespaceQueries.memUsage(baseConfig), type='deployment'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="deployment"}', value: 300 },
          ],
        },
        // $type = statefulset|cronjob
        {
          expr: render(workloadNamespaceQueries.memUsage(baseConfig), type='statefulset|cronjob'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="statefulset"}', value: 400 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="nightly", workload_type="cronjob"}', value: 70 },
          ],
        },
        // $type = .* (wildcard matches all 6 kinds, still drops bare pod)
        {
          expr: render(workloadNamespaceQueries.memUsage(baseConfig), type='.*'),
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
        // $type = "" and non-matching value return empty
        {
          expr: render(workloadNamespaceQueries.memUsage(baseConfig), type=''),
          eval_time: '5m',
          exp_samples: [],
        },
        {
          expr: render(workloadNamespaceQueries.memUsage(baseConfig), type='nonexistent'),
          eval_time: '5m',
          exp_samples: [],
        },
        // Substring non-match: $type = job must NOT match cronjob
        {
          expr: render(workloadNamespaceQueries.memUsage(baseConfig), type='job'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="migrate", workload_type="job"}', value: 80 },
          ],
        },
        // resources/workload isolates same-named Deployment `web` vs StatefulSet `web` by $type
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
        // resources/workload guards exclude Deployment-owned RS and CronJob-owned Job from lower branches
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
        // $workload variable includes completed CronJob pods and drops bare pods
        {
          expr: render(
            workloads.workloadVariableQuery({ k8s_cluster_name: '${cluster:pipe}', k8s_namespace_name: '${namespace:pipe}' }, baseConfig),
            type='deployment|statefulset|cronjob',
          ),
          eval_time: '5m',
          exp_samples: [
            { labels: '{workload="web"}', value: 1 },
            { labels: '{workload="nightly"}', value: 1 },
          ],
        },
      ],
    },

    // 2. Concatenated ratio queries and activeOnly exclusion on both dashboards
    {
      interval: '1m',
      name: 'concatenated usage/request and usage/limit ratios with activeOnly on both dashboards',
      input_series: [
        // Active Deployment `api` (phase=2): CPU rate 0.5 cores/s (30s per 60s), mem 500
        {
          series: 'k8s_pod_cpu_time_seconds_total{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1",k8s_deployment_name="api",k8s_replicaset_name="api-rs"}',
          values: '0+30x5',
        },
        {
          series: 'k8s_pod_memory_working_set_bytes{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1",k8s_deployment_name="api",k8s_replicaset_name="api-rs"}',
          values: '500x6',
        },
        {
          series: 'k8s_pod_phase{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1",k8s_deployment_name="api",k8s_replicaset_name="api-rs"}',
          values: '2x6',
        },
        {
          series: 'k8s_container_cpu_request{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1",k8s_container_name="app",k8s_deployment_name="api",k8s_replicaset_name="api-rs"}',
          values: '0.6x6',
        },
        {
          series: 'k8s_container_cpu_request{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1",k8s_container_name="sidecar",k8s_deployment_name="api",k8s_replicaset_name="api-rs"}',
          values: '0.4x6',
        },
        {
          series: 'k8s_container_cpu_limit{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1",k8s_container_name="app",k8s_deployment_name="api",k8s_replicaset_name="api-rs"}',
          values: '2x6',
        },
        {
          series: 'k8s_container_memory_request_bytes{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1",k8s_container_name="app",k8s_deployment_name="api",k8s_replicaset_name="api-rs"}',
          values: '600x6',
        },
        {
          series: 'k8s_container_memory_request_bytes{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1",k8s_container_name="sidecar",k8s_deployment_name="api",k8s_replicaset_name="api-rs"}',
          values: '400x6',
        },
        {
          series: 'k8s_container_memory_limit_bytes{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-1",k8s_container_name="app",k8s_deployment_name="api",k8s_replicaset_name="api-rs"}',
          values: '2000x6',
        },
        // Completed (3) and Failed (4) Job pods with lingering container requests (must be excluded by activeOnly)
        {
          series: 'k8s_pod_phase{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="done-1",k8s_job_name="done-job"}',
          values: '3x6',
        },
        {
          series: 'k8s_container_cpu_request{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="done-1",k8s_container_name="main",k8s_job_name="done-job"}',
          values: '1x6',
        },
        {
          series: 'k8s_pod_phase{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="fail-1",k8s_job_name="fail-job"}',
          values: '4x6',
        },
        {
          series: 'k8s_container_memory_request_bytes{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="fail-1",k8s_container_name="main",k8s_job_name="fail-job"}',
          values: '512x6',
        },
      ],
      promql_expr_test: [
        // workload-namespace: completed/failed Jobs excluded from requests
        {
          expr: render(workloadNamespaceQueries.cpuRequests(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="api", workload_type="deployment"}', value: 1 },
          ],
        },
        {
          expr: render(workloadNamespaceQueries.memRequests(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="api", workload_type="deployment"}', value: 1000 },
          ],
        },
        // workload-namespace: concatenated ratios match upstream template concatenation
        {
          expr: render(workloadNamespaceQueries.cpuUsage(baseConfig) + '/' + workloadNamespaceQueries.cpuRequests(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="api", workload_type="deployment"}', value: 0.5 },
          ],
        },
        {
          expr: render(workloadNamespaceQueries.cpuUsage(baseConfig) + '/' + workloadNamespaceQueries.cpuLimits(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="api", workload_type="deployment"}', value: 0.25 },
          ],
        },
        {
          expr: render(workloadNamespaceQueries.memUsage(baseConfig) + '/' + workloadNamespaceQueries.memRequests(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="api", workload_type="deployment"}', value: 0.5 },
          ],
        },
        {
          expr: render(workloadNamespaceQueries.memUsage(baseConfig) + '/' + workloadNamespaceQueries.memLimits(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="api", workload_type="deployment"}', value: 0.25 },
          ],
        },
        // workload: completed Job excluded by outer activeOnly, ratios preserve precedence
        {
          expr: render(workloadQueries.cpuRequests(baseConfig), type='job', workload='done-job'),
          eval_time: '5m',
          exp_samples: [],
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
      ],
    },

    // 3. Multi-interface per-pod averaged network bandwidth vs workload sum
    {
      interval: '1m',
      name: 'multi-interface per-pod averaged bandwidth on workload-namespace vs sum and per-pod workload',
      input_series: [
        // Pod net-1: eth0 = 1 B/s (60/min), eth1 = 2 B/s (120/min) -> 3 B/s = 24 bit/s
        {
          series: 'k8s_pod_network_io_bytes_total{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="net-1",interface="eth0",direction="receive",k8s_deployment_name="net"}',
          values: '0+60x5',
        },
        {
          series: 'k8s_pod_network_io_bytes_total{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="net-1",interface="eth1",direction="receive",k8s_deployment_name="net"}',
          values: '0+120x5',
        },
        // Pod net-2: eth0 = 5 B/s (300/min) -> 40 bit/s
        {
          series: 'k8s_pod_network_io_bytes_total{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="net-2",interface="eth0",direction="receive",k8s_deployment_name="net"}',
          values: '0+300x5',
        },
      ],
      promql_expr_test: [
        // Total receive bandwidth across both pods: 24 + 40 = 64 bit/s
        {
          expr: render(workloadNamespaceQueries.receiveBandwidth(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="net", workload_type="deployment"}', value: 64 },
          ],
        },
        // Average per-pod interface-summed bandwidth: (24 + 40) / 2 = 32 bit/s (neither 64 nor 21.33)
        {
          expr: render(workloadNamespaceQueries.avgContainerReceiveBandwidth(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="net", workload_type="deployment"}', value: 32 },
          ],
        },
        // Per-pod bandwidth on resources/workload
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

    // 4. Monotonic phase dedup on podCount and cluster.workloadsByNamespace
    {
      interval: '1m',
      name: 'monotonic phase dedup beats stale Running duplicates and counts distinct workloads per namespace',
      input_series: [
        // ns-a: Deployment `web` has 2 Running pods + 1 Pending pod
        {
          series: 'k8s_pod_phase{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-1",k8s_deployment_name="web",k8s_replicaset_name="web-rs"}',
          values: '2x5',
        },
        {
          series: 'k8s_pod_phase{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-2",k8s_deployment_name="web",k8s_replicaset_name="web-rs"}',
          values: '2x5',
        },
        {
          series: 'k8s_pod_phase{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-3",k8s_deployment_name="web",k8s_replicaset_name="web-rs"}',
          values: '1x5',
        },
        // ns-a: StatefulSet `web` (same name as Deployment) has 1 Running pod
        {
          series: 'k8s_pod_phase{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-0",k8s_statefulset_name="web"}',
          values: '2x5',
        },
        // ns-a: Finished Job with stale Running=2 from old collector + Succeeded=3 from new collector
        {
          series: 'k8s_pod_phase{collector="old",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="batch-1",k8s_job_name="batch"}',
          values: '2x5',
        },
        {
          series: 'k8s_pod_phase{collector="new",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="batch-1",k8s_job_name="batch"}',
          values: '3x5',
        },
        // ns-a: Running bare pod (excluded)
        {
          series: 'k8s_pod_phase{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="bare-1"}',
          values: '2x5',
        },
        // ns-a: StatefulSet `db` recreated `db-0` (old UID Failed=4 must not hide new UID Running=2)
        {
          series: 'k8s_pod_phase{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="db-0",k8s_pod_uid="db-uid-1",k8s_statefulset_name="db"}',
          values: '4x5',
        },
        {
          series: 'k8s_pod_phase{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="db-0",k8s_pod_uid="db-uid-2",k8s_statefulset_name="db"}',
          values: '2x5',
        },
        // ns-a: StatefulSet `cache` recreated `cache-0` with lingering Running=2 on old UID (must collapse to 1, not double-count)
        {
          series: 'k8s_pod_phase{collector="old",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="cache-0",k8s_pod_uid="cache-uid-1",k8s_statefulset_name="cache"}',
          values: '2x5',
        },
        {
          series: 'k8s_pod_phase{collector="new",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="cache-0",k8s_pod_uid="cache-uid-2",k8s_statefulset_name="cache"}',
          values: '2x5',
        },
        // ns-b: Deployment with only a Pending pod (included in workloadsByNamespace, excluded from Running podCount)
        {
          series: 'k8s_pod_phase{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-b",k8s_pod_name="p-1",k8s_deployment_name="pending-app"}',
          values: '1x5',
        },
      ],
      promql_expr_test: [
        // Running Pods only: Deploy web=2 (Pending web-3 excluded), STS web=1, recreated STS db=1, overlapping Running STS cache=1, finished Job excluded
        {
          expr: render(workloadNamespaceQueries.podCount(baseConfig), namespace='ns-a'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="deployment"}', value: 2 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="statefulset"}', value: 1 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="db", workload_type="statefulset"}', value: 1 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="cache", workload_type="statefulset"}', value: 1 },
          ],
        },
        // Distinct active workloads per namespace: ns-a=4 (Deploy web + STS web + recreated STS db + STS cache), ns-b=1 (Pending Deploy)
        {
          expr: render(clusterQueries.workloadsByNamespace(baseConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a"}', value: 4 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-b"}', value: 1 },
          ],
        },
      ],
    },

    // 5. ResourceQuota dedup (max), unit normalization (requests.cpu millicores vs bare cpu cores), tightest per namespace (min), multi-namespace sum
    {
      interval: '1m',
      name: 'resource quota unit normalization, dedup, tightest-per-namespace min, and multi-namespace sum',
      input_series: [
        // ns-a: bare resource="cpu" is emitted in whole cores (4) while requests.cpu is in millicores (2000m = 2 cores) + duplicate collector scrape
        {
          series: 'k8s_resource_quota_hard_limit{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_resourcequota_name="rq-wide",resource="cpu"}',
          values: '4x5',
        },
        {
          series: 'k8s_resource_quota_hard_limit{collector="b",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_resourcequota_name="rq-wide",resource="cpu"}',
          values: '4x5',
        },
        {
          series: 'k8s_resource_quota_hard_limit{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_resourcequota_name="rq-tight",resource="requests.cpu"}',
          values: '2000x5',
        },
        {
          series: 'k8s_resource_quota_hard_limit{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_resourcequota_name="rq-wide",resource="limits.cpu"}',
          values: '8000x5',
        },
        {
          series: 'k8s_resource_quota_hard_limit{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_resourcequota_name="rq-wide",resource="requests.memory"}',
          values: '4000000000x5',
        },
        {
          series: 'k8s_resource_quota_hard_limit{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_resourcequota_name="rq-tight",resource="memory"}',
          values: '2000000000x5',
        },
        {
          series: 'k8s_resource_quota_hard_limit{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_resourcequota_name="rq-wide",resource="limits.memory"}',
          values: '8000000000x5',
        },
        // ns-b: single quota
        {
          series: 'k8s_resource_quota_hard_limit{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-b",k8s_resourcequota_name="rq-b",resource="requests.cpu"}',
          values: '1500x5',
        },
        {
          series: 'k8s_resource_quota_hard_limit{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-b",k8s_resourcequota_name="rq-b",resource="limits.cpu"}',
          values: '3000x5',
        },
        {
          series: 'k8s_resource_quota_hard_limit{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-b",k8s_resourcequota_name="rq-b",resource="requests.memory"}',
          values: '1000000000x5',
        },
        // ns-c: bare resource="cpu" (1 core) tighter than requests.cpu (2000m = 2 cores)
        {
          series: 'k8s_resource_quota_hard_limit{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-c",k8s_resourcequota_name="rq-tight",resource="cpu"}',
          values: '1x5',
        },
        {
          series: 'k8s_resource_quota_hard_limit{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-c",k8s_resourcequota_name="rq-wide",resource="requests.cpu"}',
          values: '2000x5',
        },
        // ns-d: standalone bare resource="cpu" (3 cores, must not be divided by 1000)
        {
          series: 'k8s_resource_quota_hard_limit{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-d",k8s_resourcequota_name="rq-bare",resource="cpu"}',
          values: '3x5',
        },
      ],
      promql_expr_test: [
        // Single namespace ns-a: tightest quota min(4, 2000/1000) = 2 cores
        {
          expr: render(workloadNamespaceQueries.cpuQuotaRequests(baseConfig), namespace='ns-a'),
          eval_time: '5m',
          exp_samples: [{ labels: '{}', value: 2 }],
        },
        // Single namespace ns-c: bare cpu (1 core) wins over requests.cpu (2000m = 2 cores)
        {
          expr: render(workloadNamespaceQueries.cpuQuotaRequests(baseConfig), namespace='ns-c'),
          eval_time: '5m',
          exp_samples: [{ labels: '{}', value: 1 }],
        },
        // Single namespace ns-d: standalone bare cpu (3 cores) stays unscaled
        {
          expr: render(workloadNamespaceQueries.cpuQuotaRequests(baseConfig), namespace='ns-d'),
          eval_time: '5m',
          exp_samples: [{ labels: '{}', value: 3 }],
        },
        {
          expr: render(workloadNamespaceQueries.cpuQuotaLimits(baseConfig), namespace='ns-a'),
          eval_time: '5m',
          exp_samples: [{ labels: '{}', value: 8 }],
        },
        {
          expr: render(workloadNamespaceQueries.memoryQuotaRequests(baseConfig), namespace='ns-a'),
          eval_time: '5m',
          exp_samples: [{ labels: '{}', value: 2000000000 }],
        },
        {
          expr: render(workloadNamespaceQueries.memoryQuotaLimits(baseConfig), namespace='ns-a'),
          eval_time: '5m',
          exp_samples: [{ labels: '{}', value: 8000000000 }],
        },
        // Multi-namespace ns-a|ns-b: sum of tightest quotas per namespace
        {
          expr: render(workloadNamespaceQueries.cpuQuotaRequests(baseConfig), namespace='ns-a|ns-b'),
          eval_time: '5m',
          exp_samples: [{ labels: '{}', value: 3.5 }],
        },
        {
          expr: render(workloadNamespaceQueries.cpuQuotaLimits(baseConfig), namespace='ns-a|ns-b'),
          eval_time: '5m',
          exp_samples: [{ labels: '{}', value: 11 }],
        },
        {
          expr: render(workloadNamespaceQueries.memoryQuotaRequests(baseConfig), namespace='ns-a|ns-b'),
          eval_time: '5m',
          exp_samples: [{ labels: '{}', value: 3000000000 }],
        },
        // Namespace without ResourceQuota returns empty vector (not scalar 0 / NaN)
        {
          expr: render(workloadNamespaceQueries.cpuQuotaRequests(baseConfig), namespace='ns-empty'),
          eval_time: '5m',
          exp_samples: [],
        },
      ],
    },

    // 6. custom.groupingAttributes propagated across usage, requests, ratios, podCount, workloadsByNamespace
    {
      interval: '1m',
      name: 'custom.groupingAttributes preserved through usage, requests, ratios, podCount, and workloadsByNamespace',
      input_series: [
        // env="prod": 1 pod, mem 100 / req 200 = 0.5
        {
          series: 'k8s_pod_memory_working_set_bytes{env="prod",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-prod-1",k8s_deployment_name="web"}',
          values: '100x5',
        },
        {
          series: 'k8s_container_memory_request_bytes{env="prod",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-prod-1",k8s_container_name="app",k8s_deployment_name="web"}',
          values: '200x5',
        },
        {
          series: 'k8s_pod_phase{env="prod",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-prod-1",k8s_deployment_name="web"}',
          values: '2x5',
        },
        // env="staging": 2 pods, mem 100+200=300 / req 200+200=400 = 0.75
        {
          series: 'k8s_pod_memory_working_set_bytes{env="staging",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-stg-1",k8s_deployment_name="web"}',
          values: '100x5',
        },
        {
          series: 'k8s_pod_memory_working_set_bytes{env="staging",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-stg-2",k8s_deployment_name="web"}',
          values: '200x5',
        },
        {
          series: 'k8s_container_memory_request_bytes{env="staging",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-stg-1",k8s_container_name="app",k8s_deployment_name="web"}',
          values: '200x5',
        },
        {
          series: 'k8s_container_memory_request_bytes{env="staging",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-stg-2",k8s_container_name="app",k8s_deployment_name="web"}',
          values: '200x5',
        },
        {
          series: 'k8s_pod_phase{env="staging",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-stg-1",k8s_deployment_name="web"}',
          values: '2x5',
        },
        {
          series: 'k8s_pod_phase{env="staging",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-stg-2",k8s_deployment_name="web"}',
          values: '2x5',
        },
      ],
      promql_expr_test: [
        {
          expr: render(workloadNamespaceQueries.memUsage(groupedConfig) + '/' + workloadNamespaceQueries.memRequests(groupedConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{env="prod", k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="deployment"}', value: 0.5 },
            { labels: '{env="staging", k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="deployment"}', value: 0.75 },
          ],
        },
        {
          expr: render(workloadNamespaceQueries.podCount(groupedConfig)),
          eval_time: '5m',
          exp_samples: [
            { labels: '{env="prod", k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="deployment"}', value: 1 },
            { labels: '{env="staging", k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="deployment"}', value: 2 },
          ],
        },
        {
          expr: render(workloadQueries.memUsage(groupedConfig) + '/' + workloadQueries.memRequests(groupedConfig), type='deployment', workload='web'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{env="prod", k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="web-prod-1"}', value: 0.5 },
            { labels: '{env="staging", k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="web-stg-1"}', value: 0.5 },
            { labels: '{env="staging", k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="web-stg-2"}', value: 1 },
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

    // 7. Dotted workload name isolation via Prometheus default regex escaping
    {
      interval: '1m',
      name: 'dotted workload names are regex-escaped so api.v1 excludes api-v1 in single and multi-select',
      input_series: [
        {
          series: 'k8s_pod_memory_working_set_bytes{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-dot-1",k8s_deployment_name="api.v1"}',
          values: '100x5',
        },
        {
          series: 'k8s_pod_memory_working_set_bytes{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="api-dash-1",k8s_deployment_name="api-v1"}',
          values: '200x5',
        },
        {
          series: 'k8s_pod_memory_working_set_bytes{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-1",k8s_deployment_name="web"}',
          values: '300x5',
        },
      ],
      promql_expr_test: [
        // Single-select dotted workload excludes api-v1
        {
          expr: render(workloadQueries.memUsage(baseConfig), type='deployment', workload='api.v1'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="api-dot-1"}', value: 100 },
          ],
        },
        // Multi-select with dotted workload wraps in (...) and still excludes api-v1
        {
          expr: render(workloadQueries.memUsage(baseConfig), type='deployment', workload=['api.v1', 'web']),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="api-dot-1"}', value: 100 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", k8s_pod_name="web-1"}', value: 300 },
          ],
        },
      ],
    },

    // 8. Networking / Namespace (Workload)
    {
      interval: '1m',
      name: 'namespace-by-workload bandwidth across namespaces, kinds, interfaces and duplicate collectors',
      input_series: [
        // Deployment `web`, two pods: web-a receives 1 B/s on eth0 (reported by two
        // collectors) and 2 B/s on eth1, web-b receives 5 B/s
        {
          series: 'k8s_pod_network_io_bytes_total{collector="a",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-a",interface="eth0",direction="receive",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}',
          values: '0+60x5',
        },
        {
          series: 'k8s_pod_network_io_bytes_total{collector="b",k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-a",interface="eth0",direction="receive",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}',
          values: '0+60x5',
        },
        {
          series: 'k8s_pod_network_io_bytes_total{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-a",interface="eth1",direction="receive",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}',
          values: '0+120x5',
        },
        {
          series: 'k8s_pod_network_io_bytes_total{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-b",interface="eth0",direction="receive",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}',
          values: '0+300x5',
        },
        {
          series: 'k8s_pod_network_io_bytes_total{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-a",interface="eth0",direction="transmit",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}',
          values: '0+600x5',
        },
        {
          series: 'k8s_pod_network_io_bytes_total{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-b",interface="eth0",direction="transmit",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}',
          values: '0+1200x5',
        },
        // StatefulSet in the same namespace, and Deployment in another, also named `web`
        {
          series: 'k8s_pod_network_io_bytes_total{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="web-0",interface="eth0",direction="receive",k8s_statefulset_name="web"}',
          values: '0+420x5',
        },
        {
          series: 'k8s_pod_network_io_bytes_total{k8s_cluster_name="c1",k8s_namespace_name="ns-b",k8s_pod_name="web-c",interface="eth0",direction="receive",k8s_deployment_name="web",k8s_replicaset_name="web-rs-1"}',
          values: '0+660x5',
        },
        // CronJob pods carry the Job name too
        {
          series: 'k8s_pod_network_io_bytes_total{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="nightly-pod",interface="eth0",direction="receive",k8s_cronjob_name="nightly",k8s_job_name="nightly-29000"}',
          values: '0+180x5',
        },
        // Bare pod (must be excluded)
        {
          series: 'k8s_pod_network_io_bytes_total{k8s_cluster_name="c1",k8s_namespace_name="ns-a",k8s_pod_name="bare-pod",interface="eth0",direction="receive",node="n1"}',
          values: '0+6000x5',
        },
      ],
      promql_expr_test: [
        // Interfaces sum, collectors deduplicate: (1 + 2 + 5) * 8 = 64 bit/s for ns-a/web
        {
          expr: render(namespaceByWorkloadQueries.receiveBandwidth(baseConfig), namespace='ns-a|ns-b'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="deployment"}', value: 64 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="statefulset"}', value: 56 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-b", workload="web", workload_type="deployment"}', value: 88 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="nightly", workload_type="cronjob"}', value: 24 },
          ],
        },
        // Averaged over pods: (24 + 40) / 2 = 32 bit/s for ns-a/web
        {
          expr: render(namespaceByWorkloadQueries.avgContainerReceiveBandwidth(baseConfig), namespace='ns-a|ns-b'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="deployment"}', value: 32 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="statefulset"}', value: 56 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-b", workload="web", workload_type="deployment"}', value: 88 },
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="nightly", workload_type="cronjob"}', value: 24 },
          ],
        },
        // Transmit: (10 + 20) * 8 = 240 bit/s
        {
          expr: render(namespaceByWorkloadQueries.transmitBandwidth(baseConfig), namespace='ns-a|ns-b'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="deployment"}', value: 240 },
          ],
        },
        // Transmit, averaged over pods
        {
          expr: render(namespaceByWorkloadQueries.avgContainerTransmitBandwidth(baseConfig), namespace='ns-a|ns-b'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="deployment"}', value: 120 },
          ],
        },
        // $type keeps the StatefulSet apart from the Deployments of the same name
        {
          expr: render(namespaceByWorkloadQueries.receiveBandwidth(baseConfig), namespace='ns-a|ns-b', type='statefulset'),
          eval_time: '5m',
          exp_samples: [
            { labels: '{k8s_cluster_name="c1", k8s_namespace_name="ns-a", workload="web", workload_type="statefulset"}', value: 56 },
          ],
        },
      ],
    },
  ],
};

std.manifestYamlDoc(suite)
