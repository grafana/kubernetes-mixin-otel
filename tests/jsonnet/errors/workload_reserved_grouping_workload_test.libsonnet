// expect: reserved workload label
local workloadNamespace = import '../../../dashboards/resources/queries/workload-namespace.libsonnet';

local config = (import '../../../config.libsonnet')._config {
  custom+: { groupingAttributes: ['workload'] },
};

workloadNamespace.cpuUsage(config)
