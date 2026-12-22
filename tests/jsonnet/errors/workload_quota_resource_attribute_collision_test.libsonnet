// expect: already matched by a query attribute
local workloadNamespace = import '../../../dashboards/resources/queries/workload-namespace.libsonnet';

local config = (import '../../../config.libsonnet')._config {
  custom+: { attributes: [{ label: 'resource', operator: '=', value: 'cpu' }] },
};

workloadNamespace.cpuQuotaRequests(config)
