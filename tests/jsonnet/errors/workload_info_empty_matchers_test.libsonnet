// expect: at least one label matcher
local workloads = import '../../../lib/workloads.libsonnet';

workloads.filterMetric(
  'k8s_pod_memory_working_set_bytes',
  { k8s_cluster_name: '${cluster:pipe}' },
  ownerAttributes=[],
  config={ workloadInfoMode: 'targetInfo' },
)
