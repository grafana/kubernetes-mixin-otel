local config = (import '../../../config.libsonnet')._config { useInfoForNodes: true };
local node = import '../../../dashboards/resources/queries/node.libsonnet';
local nodesOverview = import '../../../dashboards/resources/queries/nodes-overview.libsonnet';

// Substitute Grafana template variables with concrete values so promtool can
// syntax-check and evaluate every generated dashboard query under
// useInfoForNodes: true.
local substituteVars(expr) =
  std.strReplace(
    std.strReplace(
      std.strReplace(expr, '$__rate_interval', '5m'),
      '${cluster:pipe}',
      'c1',
    ),
    '${node:pipe}',
    'node-1',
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
    ],
  }),
}
