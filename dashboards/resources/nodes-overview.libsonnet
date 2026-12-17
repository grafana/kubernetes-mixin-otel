// Import kubernetes-mixin template directly from vendor
// It will use local queries from dashboards/resources/queries/nodes-overview.libsonnet
local localQueries = import './queries/nodes-overview.libsonnet';
local localVariables = import './variables/nodes-overview.libsonnet';
local k8sMixinNodesOverview = import 'github.com/kubernetes-sigs/kubernetes-mixin/dashboards/resources/nodes-overview.libsonnet';

// Override queries and variables to use local ones instead of default
// Takes config explicitly (called with $._config below) so mixin.libsonnet + { _config+:: {...} } overrides are honored.
local merged(config) = {
  _config: config,
  _queries: {
    nodesOverview: localQueries,
  },
  _variables: {
    nodesOverview: function(config) localVariables.nodesOverview(config),
  },
} + k8sMixinNodesOverview;

{
  local config = if std.objectHasAll($, '_config') then $._config else (import '../../config.libsonnet')._config,
  local dashboard = merged(config).grafanaDashboards['k8s-resources-nodes-overview.json'],
  grafanaDashboards+:: {
    'k8s-resources-nodes-overview.json': dashboard {
      panels: [
        panel {
          datasource: {
            type: 'datasource',
            uid: '${datasource}',
          },
        }
        + (if panel.type == 'timeseries' then {
             targets: [
               t + (if std.get(t, 'legendFormat', '') == '{{node}}' then { legendFormat: '{{k8s_cluster_name}}/{{k8s_node_name}}' } else {})
               for t in panel.targets
             ],
           } else {})
        for panel in dashboard.panels
      ],
    },
  },
}
