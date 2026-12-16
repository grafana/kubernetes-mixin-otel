// Import kubernetes-mixin template directly from vendor
// It will use local queries from dashboards/network-usage/queries/namespace-by-pod.libsonnet
local localQueries = import './queries/namespace-by-pod.libsonnet';
local localVariables = import './variables/namespace-by-pod.libsonnet';
local k8sMixinNamespaceByPod = import 'github.com/kubernetes-sigs/kubernetes-mixin/dashboards/network-usage/namespace-by-pod.libsonnet';

// Override queries and variables to use local ones instead of default
// Takes config explicitly (called with $._config below) so mixin.libsonnet + { _config+:: {...} } overrides are honored.
local merged(config) = {
  _config: config,
  _queries: {
    namespaceByPod: localQueries,
  },
  _variables: {
    namespaceByPod: function(config) localVariables.namespaceByPod(config),
  },
} + k8sMixinNamespaceByPod;

// Rows are keyed by cluster, namespace and pod, since those variables are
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
        // Cluster and namespace take the pod column's place; the columns after it shift right.
        indexByName: {
          [k]: if index[k] > index.pod then index[k] + 2 else index[k]
          for k in std.objectFields(index)
          if k != 'pod'
        } + { k8s_cluster_name: index.pod, k8s_namespace_name: index.pod + 1, k8s_pod_name: index.pod + 2 },
        renameByName: {
          [k]: rename[k]
          for k in std.objectFields(rename)
          if k != 'pod'
        } + { k8s_cluster_name: 'Cluster', k8s_namespace_name: 'Namespace', k8s_pod_name: rename.pod },
      },
    }
  else
    t;

// Link to the row's own cluster and namespace. Upstream's `var-namespace=${namespace}`
// renders a multi-select value as `{a,b}`, which the Pod dashboard reads as one
// namespace.
local fixLinkUrl(url) =
  std.strReplace(url, 'var-cluster=${cluster}&var-namespace=${namespace}', 'var-cluster=${__data.fields.Cluster}&var-namespace=${__data.fields.Namespace}');

local updateOverride(o) =
  o {
    properties: [
      if p.id == 'links' then p { value: [l { url: fixLinkUrl(l.url) } for l in p.value] } else p
      for p in o.properties
    ],
  };

{
  local config = if std.objectHasAll($, '_config') then $._config else (import '../../config.libsonnet')._config,
  local dashboard = merged(config).grafanaDashboards['namespace-by-pod.json'],
  grafanaDashboards+:: {
    'namespace-by-pod.json': dashboard {
      panels: [
        panel {
          datasource: {
            type: 'datasource',
            uid: '${datasource}',
          },
        }
        // Upstream labels gauges `$namespace`, which with multi-select variables
        // puts every selected namespace's name on each gauge.
        + (if panel.type == 'gauge' then {
             fieldConfig+: { defaults+: { displayName: '${__field.labels.k8s_cluster_name}/${__field.labels.k8s_namespace_name}' } },
           } else {})
        // With several labels, Grafana's auto legend shows the whole label set.
        + (if panel.type == 'timeseries' then {
             targets: [
               t + (if std.member(t.expr, 'k8s_pod_name') then { legendFormat: '{{k8s_cluster_name}}/{{k8s_namespace_name}}/{{k8s_pod_name}}' } else {})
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
