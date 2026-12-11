// expect: already matched by a dashboard variable
local info = import '../../../lib/info.libsonnet';

info.filterByNode(
  'k8s_pod_memory_working_set_bytes',
  { k8s_cluster_name: '${cluster:pipe}', k8s_node_name: '${node:pipe}' },
  config={
    nodeInfoMode: 'targetInfo',
    custom: { attributes: [{ label: 'k8s_node_name', operator: '=', value: 'node-1' }] },
  }
)
