// Import kubernetes-mixin template directly from vendor
// It will use local queries from dashboards/resources/queries/cluster.libsonnet
local localQueries = import './queries/cluster.libsonnet';
local localVariables = import './variables/cluster.libsonnet';
local k8sMixinCluster = import 'github.com/kubernetes-sigs/kubernetes-mixin/dashboards/resources/cluster.libsonnet';

// Override queries and variables to use local ones instead of default
// Takes config explicitly (called with $._config below) so mixin.libsonnet + { _config+:: {...} } overrides are honored.
local merged(config) = {
  _config: config,
  _queries: {
    cluster: localQueries,
  },
  _variables: {
    cluster: function(config) localVariables.cluster(config),
  },
} + k8sMixinCluster;

// Work around to fix joinByField transformation on all-placeholder tables
// See this issue: https://github.com/grafana/grafana/issues/113663
local fixJoinByField(transformation) =
  if std.objectHas(transformation, 'id') && transformation.id == 'joinByField'
  then transformation {
    options+: {
      byField: 'Time',
    },
  }
  else transformation;

local isPlaceholder(t) = std.get(t, 'expr', '') == '0';

// For tables with real multi-row frames (CPU Quota, Memory Requests by
// Namespace), assign explicit refIds before dropping '0' placeholders so
// non-trailing placeholders (e.g. target A) do not shift Value #B/#C column
// names, then merge on (k8s_cluster_name, k8s_namespace_name).
local updateMergeTransformation(t, keptValueKeys, droppedValueKeys) =
  if t.id == 'joinByField' then
    { id: 'merge', options: {} }
  else if t.id == 'organize' then
    local rename = t.options.renameByName;
    t {
      options+: {
        renameByName: {
          [k]: rename[k]
          for k in std.objectFields(rename)
          if k != 'namespace' && !std.member(droppedValueKeys, k)
        } + {
          k8s_cluster_name: 'Cluster',
          k8s_namespace_name: 'Namespace',
        },
        excludeByName: { Time: true },
        indexByName: {
          k8s_cluster_name: 0,
          k8s_namespace_name: 1,
        } + {
          [keptValueKeys[i]]: 2 + i
          for i in std.range(0, std.length(keptValueKeys) - 1)
        },
      },
    }
  else
    t;

// $cluster is multi-select (default All); pass the row's own cluster
// (percent-encoded for non-DNS names such as ARNs).
local fixLinkUrl(url) =
  std.strReplace(
    url,
    'var-cluster=$cluster',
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
  local dashboard = merged(config).grafanaDashboards['k8s-resources-cluster.json'],
  grafanaDashboards+:: {
    'k8s-resources-cluster.json': dashboard {
      panels: [
        panel {
          datasource: {
            type: 'datasource',
            uid: '${datasource}',
          },
        } + (
          if panel.type == 'table' && std.objectHas(panel, 'transformations') then
            local numberedTargets = [
              panel.targets[i] { refId: std.char(std.codepoint('A') + i) }
              for i in std.range(0, std.length(panel.targets) - 1)
            ];
            local keptTargets = [t for t in numberedTargets if !isPlaceholder(t)];
            if std.length(keptTargets) > 0 then
              local keptValueKeys = ['Value #' + t.refId for t in keptTargets];
              local droppedValueKeys = ['Value #' + t.refId for t in numberedTargets if isPlaceholder(t)];
              {
                targets: keptTargets,
                transformations: [updateMergeTransformation(t, keptValueKeys, droppedValueKeys) for t in panel.transformations],
                fieldConfig+: { overrides: [updateOverride(o) for o in panel.fieldConfig.overrides] },
              }
            else
              {
                transformations: [fixJoinByField(t) for t in panel.transformations],
              }
          else if std.objectHas(panel, 'transformations') then
            {
              transformations: [fixJoinByField(t) for t in panel.transformations],
            }
          else {}
        )
        for panel in dashboard.panels
      ],
    },
  },
}
