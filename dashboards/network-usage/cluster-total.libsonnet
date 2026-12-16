// Import kubernetes-mixin template directly from vendor
// It will use local queries from dashboards/network-usage/queries/cluster-total.libsonnet
local localQueries = import './queries/cluster-total.libsonnet';
local localVariables = import './variables/cluster-total.libsonnet';
local k8sMixinClusterTotal = import 'github.com/kubernetes-sigs/kubernetes-mixin/dashboards/network-usage/cluster-total.libsonnet';

// Override queries and variables to use local ones instead of default
// Takes config explicitly (called with $._config below) so mixin.libsonnet + { _config+:: {...} } overrides are honored.
local merged(config) = {
  _config: config,
  _queries: {
    clusterTotal: localQueries,
  },
  _variables: {
    clusterTotal: function(config) localVariables.clusterTotal(config),
  },
} + k8sMixinClusterTotal;

// Rows are keyed by cluster and namespace, since the cluster variable is
// multi-select. joinByField takes a single field, so `merge` replaces it: it
// matches rows on every label the queries share.
local updateTransformation(t) =
  if t.id == 'joinByField' then
    { id: 'merge', options: {} }
  else if t.id == 'organize' then
    local index = t.options.indexByName;
    local rename = t.options.renameByName;
    t {
      options+: {
        // Cluster takes the namespace column's place; the columns after it shift right.
        indexByName: {
          [k]: if index[k] > index.namespace then index[k] + 1 else index[k]
          for k in std.objectFields(index)
          if k != 'namespace'
        } + { k8s_cluster_name: index.namespace, k8s_namespace_name: index.namespace + 1 },
        renameByName: {
          [k]: rename[k]
          for k in std.objectFields(rename)
          if k != 'namespace'
        } + { k8s_cluster_name: 'Cluster', k8s_namespace_name: rename.namespace },
      },
    }
  else
    t;

// Link to the row's own cluster. Upstream's `var-cluster=${cluster}` renders a
// multi-select value as `{a,b}`, which the Namespace (Pods) dashboard reads as
// one cluster.
local fixLinkUrl(url) =
  std.strReplace(url, 'var-cluster=${cluster}', 'var-cluster=${__data.fields.Cluster}');

local updateOverride(o) =
  o {
    properties: [
      if p.id == 'links' then p { value: [l { url: fixLinkUrl(l.url) } for l in p.value] } else p
      for p in o.properties
    ],
  };

{
  local config = if std.objectHasAll($, '_config') then $._config else (import '../../config.libsonnet')._config,
  local dashboard = merged(config).grafanaDashboards['cluster-total.json'],
  grafanaDashboards+:: {
    'cluster-total.json': dashboard {
      panels: [
        panel {
          datasource: {
            type: 'datasource',
            uid: '${datasource}',
          },
        }
        // With several labels, Grafana's auto legend shows the whole label set.
        + (if panel.type == 'timeseries' then {
             targets: [
               t + (if std.member(t.expr, 'k8s_namespace_name') then { legendFormat: '{{k8s_cluster_name}}/{{k8s_namespace_name}}' } else {})
               for t in panel.targets
             ],
           } else {})
        + (if std.objectHas(panel, 'transformations') then {
             transformations: [updateTransformation(t) for t in panel.transformations],
             fieldConfig+: { overrides: [updateOverride(o) for o in panel.fieldConfig.overrides] },
           } else {})
        for panel in dashboard.panels
      ],
    },
  },
}
