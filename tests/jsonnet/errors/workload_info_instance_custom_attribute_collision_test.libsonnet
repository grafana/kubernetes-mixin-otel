// expect: already matched by a query attribute
local workloadNamespace = import '../../../dashboards/resources/queries/workload-namespace.libsonnet';

local config = (import '../../../config.libsonnet')._config {
  workloadInfoMode: 'targetInfo',
  custom+: { attributes: [{ label: 'instance', operator: '=', value: 'pod-1' }] },
};

workloadNamespace.cpuUsage(config)
