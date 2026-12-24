// expect: resolved from target_info
local workloadNamespace = import '../../../dashboards/resources/queries/workload-namespace.libsonnet';

local config = (import '../../../config.libsonnet')._config {
  workloadInfoMode: 'targetInfo',
  custom+: { attributes: [{ label: 'k8s_deployment_name', operator: '=', value: 'api' }] },
};

workloadNamespace.cpuUsage(config)
