// Import kubernetes-mixin template directly from vendor
// It will use local queries from dashboards/resources/queries/multi-cluster.libsonnet
local localQueries = import './queries/multi-cluster.libsonnet';
local localVariables = import './variables/multi-cluster.libsonnet';
local k8sMixinMultiCluster = import 'github.com/kubernetes-sigs/kubernetes-mixin/dashboards/resources/multi-cluster.libsonnet';

// Override queries and variables to use local ones instead of default.
// The upstream template is gated on showMultiCluster and interpolates
// clusterLabel into its table transformations, so force both for this
// dashboard only instead of changing shared config for every dashboard.
local merged(config) = {
  _config: config {
    showMultiCluster: true,
    clusterLabel: 'k8s_cluster_name',
  },
  _queries: {
    multiCluster: localQueries,
  },
  _variables: {
    multiCluster: function(config) localVariables.multiCluster(config),
  },
} + k8sMixinMultiCluster;

// Rows are keyed by cluster (plus custom.groupingAttributes when configured).
// joinByField takes a single field, so `merge` replaces it and matches rows on
// every shared label. Upstream's `organize` already excludes Time and renames
// the forced k8s_cluster_name column, so leave it unchanged.
local fixTransformation(t) =
  if t.id == 'joinByField' then { id: 'merge', options: {} } else t;

// Drill-down links pass the row's Cluster; percent-encode it for cluster names
// that contain characters needing escaping in URL query values.
local fixLinkUrl(url) =
  std.strReplace(
    url,
    'var-cluster=${__data.fields.Cluster}',
    'var-cluster=${__data.fields.Cluster:percentencode}',
  );

local updateOverride(o) =
  o {
    properties: [
      if p.id == 'links' then p { value: [l { url: fixLinkUrl(l.url) } for l in p.value] } else p
      for p in o.properties
    ],
  };

{
  local config = if std.objectHasAll($, '_config') then $._config else (import '../../config.libsonnet')._config,
  local dashboard = merged(config).grafanaDashboards['k8s-resources-multicluster.json'],
  grafanaDashboards+:: {
    'k8s-resources-multicluster.json': dashboard {
      panels: [
        panel {
          datasource: {
            type: 'datasource',
            uid: '${datasource}',
          },
        }
        // Upstream sets unit='none' on CPU Utilisation even though the query
        // returns a 0-1 ratio and the other five stat panels use 'percentunit'.
        + (if panel.type == 'stat' && panel.title == 'CPU Utilisation' then {
             fieldConfig+: { defaults+: { unit: 'percentunit' } },
           } else {})
        + (if panel.type == 'table' && std.objectHas(panel, 'transformations') then {
             transformations: [fixTransformation(t) for t in panel.transformations],
             fieldConfig+: { overrides: [updateOverride(o) for o in panel.fieldConfig.overrides] },
           } else {})
        for panel in dashboard.panels
      ],
    },
  },
}
