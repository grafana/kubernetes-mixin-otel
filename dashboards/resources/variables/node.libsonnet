local selectors = import '../../../lib/selectors.libsonnet';
local commonVariables = import './common.libsonnet';
local g = import 'github.com/grafana/grafonnet/gen/grafonnet-latest/main.libsonnet';
local var = g.dashboard.variable;

// Scoped to $cluster and multi-select without All (unlike commonVariables.node),
// mirroring upstream kubernetes-mixin: opening Node (Pods) on a large cluster
// should select one node rather than plotting every pod across every node.
{
  node(config)::
    local datasource = commonVariables.datasource(config);
    {
      datasource: datasource,
      cluster: commonVariables.cluster(datasource, config),
      node:
        var.query.new('node')
        + var.query.withDatasourceFromVariable(datasource)
        + var.query.queryTypes.withLabelValues(
          'k8s_node_name',
          selectors.selector('k8s_node_condition_ready', { k8s_cluster_name: '${cluster:pipe}' }, config=config),
        )
        + var.query.generalOptions.withLabel('node')
        + var.query.selectionOptions.withMulti(true)
        + var.query.refresh.onTime()
        + var.query.generalOptions.showOnDashboard.withLabelAndValue()
        + var.query.withSort(type='alphabetical')
        + {
          allowCustom: false,
        },
    },
}
