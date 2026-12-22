local workloads = import '../../../lib/workloads.libsonnet';
local commonVariables = import './common.libsonnet';
local workloadNamespaceVariables = import './workload-namespace.libsonnet';
local g = import 'github.com/grafana/grafonnet/gen/grafonnet-latest/main.libsonnet';
local var = g.dashboard.variable;

local values = {
  k8s_cluster_name: '${cluster:pipe}',
  k8s_namespace_name: '${namespace:pipe}',
};

// Scoped to $cluster, $namespace, and $type, multi-select without All (mirroring
// variables/node.libsonnet): opening the Workload dashboard should select one
// workload rather than expanding every workload name into a 6-branch regex.
//
// Caveat: Grafana evaluates query_result(...) as an instant query at time = to
// (unlike label_values over [from, to]), so workloads deleted before `to` will
// not appear in the dropdown.
{
  workload(config)::
    local datasource = commonVariables.datasource(config);
    {
      datasource: datasource,
      cluster: commonVariables.cluster(datasource, config),
      namespace: commonVariables.namespace(datasource, config),
      workload_type: workloadNamespaceVariables.workloadType(config),
      workload:
        var.query.new('workload')
        + var.query.withDatasourceFromVariable(datasource)
        + var.query.queryTypes.withQueryResult(workloads.workloadVariableQuery(values, config))
        + var.query.withRegex('/workload="([^"]+)"/')
        + var.query.generalOptions.withLabel('workload')
        + var.query.selectionOptions.withMulti(true)
        + var.query.refresh.onTime()
        + var.query.generalOptions.showOnDashboard.withLabelAndValue()
        + var.query.withSort(type='alphabetical')
        + {
          allowCustom: false,
        },
    },
}
