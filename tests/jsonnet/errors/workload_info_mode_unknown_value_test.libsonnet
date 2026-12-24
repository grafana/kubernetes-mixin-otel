// expect: workloadInfoMode must be one of
local workloads = import '../../../lib/workloads.libsonnet';

workloads.infoMode({ workloadInfoMode: 'own' })
