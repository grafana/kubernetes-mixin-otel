local workloads = import '../../../lib/workloads.libsonnet';
local commonVariables = import './common.libsonnet';
local g = import 'github.com/grafana/grafonnet/gen/grafonnet-latest/main.libsonnet';
local var = g.dashboard.variable;

// Static custom variable for the six workload kinds supported by OTel's
// k8sattributes processor (there is no unified workload_type label to query
// via label_values without a recording rule).
local workloadType(config) =
  local typeValues = [k.type for k in workloads.kinds(config)];
  var.custom.new('type', typeValues)
  + var.custom.selectionOptions.withMulti(true)
  + var.custom.selectionOptions.withIncludeAll(true)
  + var.custom.generalOptions.withLabel('workload_type')
  + var.custom.generalOptions.showOnDashboard.withLabelAndValue()
  + {
    // Grafonnet's var.custom.new selects only the first value and omits All
    // from options; override explicitly so the dashboard opens with All active.
    query: std.join(',', typeValues),
    current: {
      selected: true,
      text: 'All',
      value: '$__all',
    },
    options: [
      { selected: true, text: 'All', value: '$__all' },
    ] + [
      { selected: false, text: t, value: t }
      for t in typeValues
    ],
  };

{
  workloadType:: workloadType,

  workloadNamespace(config)::
    local datasource = commonVariables.datasource(config);
    {
      datasource: datasource,
      cluster: commonVariables.cluster(datasource, config),
      namespace: commonVariables.namespace(datasource, config),
      workload_type: workloadType(config),
    },
}
