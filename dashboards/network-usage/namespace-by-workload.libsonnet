// Import kubernetes-mixin template directly from vendor
// It will use local queries from dashboards/network-usage/queries/namespace-by-workload.libsonnet
local localQueries = import './queries/namespace-by-workload.libsonnet';
local localVariables = import './variables/namespace-by-workload.libsonnet';
local k8sMixinNamespaceByWorkload = import 'github.com/kubernetes-sigs/kubernetes-mixin/dashboards/network-usage/namespace-by-workload.libsonnet';

// Override queries and variables to use local ones instead of default
// Takes config explicitly (called with $._config below) so mixin.libsonnet + { _config+:: {...} } overrides are honored.
local merged(config) = {
  _config: config,
  _queries: {
    namespaceByWorkload: localQueries,
  },
  _variables: {
    namespaceByWorkload: function(config) localVariables.namespaceByWorkload(config),
  },
} + k8sMixinNamespaceByWorkload;

local valueKey(i) = 'Value #' + std.char(std.codepoint('A') + i);

// An unlabeled '0' frame shares no label with the other frames, so Grafana's
// `merge` would match rows on `Time` alone. Only trailing targets may be
// dropped: columns are positional (Value #A, #B, ...).
local trimPlaceholders(targets) =
  local kept = [t for t in targets if t.expr != '0'];
  assert kept == targets[:std.length(kept)] :
         'a "0" target before a real one would shift the positional Value #A.. columns';
  kept;

// Rows are keyed by cluster, namespace, workload and type, since those
// variables are multi-select and kinds can share a workload name. joinByField
// takes a single field, so `merge` replaces it: it matches rows on every label
// the queries share.
local updateTransformation(t, keptCount) =
  if t.id == 'joinByField' then
    { id: 'merge', options: {} }
  else if t.id == 'organize' then
    local valueKeys = [valueKey(i) for i in std.range(0, keptCount - 1)];
    t {
      options+: {
        excludeByName: { Time: true },
        indexByName: {
          k8s_cluster_name: 0,
          k8s_namespace_name: 1,
          workload: 2,
          workload_type: 3,
        } + { [valueKeys[i]]: 4 + i for i in std.range(0, keptCount - 1) },
        renameByName: {
          k8s_cluster_name: 'Cluster',
          k8s_namespace_name: 'Namespace',
          workload: 'Workload',
          workload_type: 'Type',
        } + { [k]: t.options.renameByName[k] for k in valueKeys },
      },
    }
  else
    t;

// Link to the row's own cluster and namespace. Upstream's `var-cluster=${cluster}`
// renders a multi-select value as `{a,b}`, which the target dashboard reads as
// one cluster. Cluster and workload can hold characters that need encoding.
local fixLinkUrl(url) =
  std.strReplace(
    std.strReplace(
      url,
      'var-cluster=${cluster}&var-namespace=${namespace}',
      'var-cluster=${__data.fields.Cluster:percentencode}&var-namespace=${__data.fields.Namespace}',
    ),
    'var-workload=${__data.fields.Workload}',
    'var-workload=${__data.fields.Workload:percentencode}',
  );

// Bar gauges truncate long names, so there the workload comes first.
local legends = {
  timeseries: '{{k8s_cluster_name}}/{{k8s_namespace_name}}/{{workload}} - {{workload_type}}',
  bargauge: '{{workload}} - {{workload_type}} ({{k8s_cluster_name}}/{{k8s_namespace_name}})',
};

local updateOverride(o) =
  o {
    properties: [
      if p.id == 'links' then p { value: [l { url: fixLinkUrl(l.url) } for l in p.value] } else p
      for p in o.properties
    ],
  };

{
  local config = if std.objectHasAll($, '_config') then $._config else (import '../../config.libsonnet')._config,
  local dashboard = merged(config).grafanaDashboards['namespace-by-workload.json'],
  grafanaDashboards+:: {
    'namespace-by-workload.json': dashboard {
      panels: [
        panel {
          datasource: {
            type: 'datasource',
            uid: '${datasource}',
          },
        }
        // With several labels, Grafana's auto legend shows the whole label set.
        + (if std.objectHas(legends, panel.type) then {
             targets: [
               t + (if t.expr != '0' then { legendFormat: legends[panel.type] } else {})
               for t in panel.targets
             ],
           } else {})
        + (if std.objectHas(panel, 'transformations') then
             local targets = trimPlaceholders(panel.targets);
             {
               targets: targets,
               transformations: [updateTransformation(t, std.length(targets)) for t in panel.transformations],
               fieldConfig+: { overrides: [updateOverride(o) for o in panel.fieldConfig.overrides] },
             }
           else {})
        for panel in dashboard.panels
      ],
    },
  },
}
