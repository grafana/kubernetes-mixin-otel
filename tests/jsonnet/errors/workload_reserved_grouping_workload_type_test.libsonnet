// expect: reserved workload label
local workload = import '../../../dashboards/resources/queries/workload.libsonnet';

local config = (import '../../../config.libsonnet')._config {
  custom+: { groupingAttributes: ['workload_type'] },
};

workload.cpuUsage(config)
