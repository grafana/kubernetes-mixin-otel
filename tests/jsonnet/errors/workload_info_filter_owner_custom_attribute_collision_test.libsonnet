// expect: resolved from target_info
local workload = import '../../../dashboards/resources/queries/workload.libsonnet';

local config = (import '../../../config.libsonnet')._config {
  workloadInfoMode: 'targetInfo',
  custom+: { attributes: [{ label: 'k8s_deployment_name', operator: '=', value: 'api' }] },
};

workload.cpuUsage(config)
