local config = (import '../../../config.libsonnet')._config { nodeInfoMode: 'targetInfo' };
local node = import '../../../dashboards/resources/queries/node.libsonnet';
local nodesOverview = import '../../../dashboards/resources/queries/nodes-overview.libsonnet';

// Substitute Grafana template variables with concrete values so promtool can
// syntax-check and evaluate every generated dashboard query under
// nodeInfoMode: 'targetInfo'.
local substituteVars(expr, nodeValue='node-1') =
  std.strReplace(
    std.strReplace(
      std.strReplace(expr, '$__rate_interval', '5m'),
      '${cluster:pipe}',
      'c1',
    ),
    '${node:pipe}',
    nodeValue,
  );

local rulesFor(prefix, mod) = [
  {
    record: 'test:%s:%s' % [prefix, name],
    expr: substituteVars(expr),
  }
  for name in std.objectFieldsAll(mod)
  for expr in [mod[name](config)]
  if expr != '0'
];

{
  'dashboard_queries.yaml': std.manifestYamlDoc({
    groups: [
      {
        name: 'test.node.info',
        rules: rulesFor('node', node),
      },
      {
        name: 'test.nodes_overview.info',
        rules: rulesFor('nodes_overview', nodesOverview),
      },
      {
        // Regression rules exercising empty and wildcard $node values against
        // info()'s k8s_node_name!="" guard.
        name: 'test.node.info.filter_edge_cases',
        rules: [
          {
            record: 'test:node_empty_filter:cpuUsageByPod',
            expr: substituteVars(node.cpuUsageByPod(config), ''),
          },
          {
            record: 'test:node_wildcard_filter:cpuUsageByPod',
            expr: substituteVars(node.cpuUsageByPod(config), '.*'),
          },
        ],
      },
    ],
  }),
}
