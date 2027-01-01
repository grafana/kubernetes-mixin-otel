// expect: already matched by a query attribute
local workload = import '../../../dashboards/resources/queries/workload.libsonnet';

local config = (import '../../../config.libsonnet')._config {
  custom+: { attributes: [{ label: 'k8s_deployment_name', operator: '=', value: 'api' }] },
};

workload.cpuUsage(config)
