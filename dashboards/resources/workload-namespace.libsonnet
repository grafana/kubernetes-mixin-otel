// Import kubernetes-mixin template directly from vendor
// It will use local queries from dashboards/resources/queries/workload-namespace.libsonnet
local localQueries = import './queries/workload-namespace.libsonnet';
local localVariables = import './variables/workload-namespace.libsonnet';
local k8sMixinWorkloadNamespace = import 'github.com/kubernetes-sigs/kubernetes-mixin/dashboards/resources/workload-namespace.libsonnet';

// Override queries and variables to use local ones instead of default
// Takes config explicitly (called with $._config below) so mixin.libsonnet + { _config+:: {...} } overrides are honored.
local merged(config) = {
  _config: config,
  _queries: {
    workloadNamespace: localQueries,
  },
  _variables: {
    workloadNamespace: function(config) localVariables.workloadNamespace(config),
  },
} + k8sMixinWorkloadNamespace;

// Drop trailing placeholder '0' targets from merge-transformed tables: an
// unlabeled scalar frame shrinks Grafana's `merge` key intersection to `Time`
// alone (O(N^2) merge + mis-merged row). Only trailing targets may be dropped
// because targets carry no explicit refId and rely on positional Value #A..#F.
local isPlaceholder(t) = std.get(t, 'expr', '') == '0';

local trimTrailingPlaceholders(targets) =
  local n = std.length(targets);
  if n > 0 && isPlaceholder(targets[n - 1]) then
    trimTrailingPlaceholders(targets[:n - 1])
  else
    assert std.length([t for t in targets if isPlaceholder(t)]) == 0 :
           'non-trailing placeholder "0" target would shift positional Value #A..#F columns';
    targets;

// Rows are keyed by cluster, namespace, workload, and workload_type so
// identically named workloads across clusters, namespaces, or kinds stay
// separate. `indexByName` keeps the identity columns ahead of Value #A..#F
// even when target A returns 0 rows (otherwise `merge` puts Value #A first).
local updateTransformation(t, keptCount, droppedValueKeys) =
  if t.id == 'joinByField' then
    { id: 'merge', options: {} }
  else if t.id == 'organize' then
    local rename = t.options.renameByName;
    t {
      options+: {
        renameByName: {
          [k]: rename[k]
          for k in std.objectFields(rename)
          if k != 'workload' && k != 'workload_type 1' && !std.member(droppedValueKeys, k)
        } + {
          k8s_cluster_name: 'Cluster',
          k8s_namespace_name: 'Namespace',
          workload: 'Workload',
          workload_type: 'Type',
        },
        // `merge` collapses all frames onto a single `Time` field, unlike
        // `joinByField`'s `Time 1`..`Time N`.
        excludeByName: { Time: true },
        indexByName: {
          k8s_cluster_name: 0,
          k8s_namespace_name: 1,
          workload: 2,
          workload_type: 3,
        } + (if keptCount > 0 then {
               ['Value #' + std.char(std.codepoint('A') + i)]: 4 + i
               for i in std.range(0, keptCount - 1)
             } else {}),
      },
    }
  else
    t;

// $cluster and $namespace are multi-select (default All); pass the row's own
// cluster, namespace, type, and workload (percent-encoding cluster and workload
// for non-DNS characters such as ARNs).
local fixLinkUrl(url) =
  std.strReplace(
    std.strReplace(
      url,
      'var-cluster=$cluster&var-namespace=$namespace',
      'var-cluster=${__data.fields.Cluster:percentencode}&var-namespace=${__data.fields.Namespace}',
    ),
    'var-workload=${__data.fields.Workload}',
    'var-workload=${__data.fields.Workload:percentencode}',
  );

local updateOverride(o) =
  o {
    properties: [
      if p.id == 'links' then p { value: [l { url: fixLinkUrl(l.url) } for l in p.value] } else p
      for p in o.properties
    ],
  };

local updateTimeseriesTarget(t) =
  if std.get(t, 'expr', '') != '0'
     && std.member(['{{workload}} - {{workload_type}}', '__auto'], std.get(t, 'legendFormat', '')) then
    t { legendFormat: '{{k8s_cluster_name}}/{{k8s_namespace_name}}/{{workload}} - {{workload_type}}' }
  else
    t;

{
  local config = if std.objectHasAll($, '_config') then $._config else (import '../../config.libsonnet')._config,
  local dashboard = merged(config).grafanaDashboards['k8s-resources-workloads-namespace.json'],
  grafanaDashboards+:: {
    'k8s-resources-workloads-namespace.json': dashboard {
      panels: [
        panel {
          datasource: {
            type: 'datasource',
            uid: '${datasource}',
          },
        }
        + (if panel.type == 'timeseries' then {
             targets: [updateTimeseriesTarget(t) for t in panel.targets],
           } else {})
        + (if panel.type == 'table' && std.objectHas(panel, 'transformations') then
             local keptTargets = trimTrailingPlaceholders(panel.targets);
             local droppedIndices =
               if std.length(keptTargets) < std.length(panel.targets) then
                 std.range(std.length(keptTargets), std.length(panel.targets) - 1)
               else
                 [];
             local droppedValueKeys = ['Value #' + std.char(std.codepoint('A') + i) for i in droppedIndices];
             {
               targets: keptTargets,
               transformations: [updateTransformation(t, std.length(keptTargets), droppedValueKeys) for t in panel.transformations],
               fieldConfig+: { overrides: [updateOverride(o) for o in panel.fieldConfig.overrides] },
             }
           else {})
        for panel in dashboard.panels
      ],
    },
  },
}
