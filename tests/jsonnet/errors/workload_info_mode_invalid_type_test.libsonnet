// expect: workloadInfoMode must be a string
local workloads = import '../../../lib/workloads.libsonnet';

workloads.infoMode({ workloadInfoMode: true })
