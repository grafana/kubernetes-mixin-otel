// alerts path must match the path in the kubernetes-mixin template
local activePods = import '../lib/active_pods.libsonnet';
local info = import '../lib/info.libsonnet';
local podStatus = import '../lib/pod_status.libsonnet';
local selectors = import '../lib/selectors.libsonnet';
local tsqtsq = import 'github.com/grafana/tsqtsq/jsonnet/promql.libsonnet';

local promql = tsqtsq.promql;

{
  prometheusAlerts+:: {
    groups+: [
      {
        name: 'k8s.node_component.kubelet',
        rules: [
          {
            alert: 'K8sNodeNotReady',
            expr: promql.lte({
              left: promql.max({ by: ['k8s_cluster_name', 'k8s_node_name'], expr: selectors.withCustomAttributes('k8s_node_condition_ready', $._config) }),
              right: '0',
            }),
            'for': '15m',
            labels: {
              severity: 'warning',
            },
            annotations: {
              description: '{{ $labels.k8s_node_name }} has been unready for more than 15 minutes.',
              summary: 'Node is not ready.',
            },
          },
          {
            alert: 'K8sNodeMemoryPressure',
            expr: promql.eq({
              left: promql.max({ by: ['k8s_cluster_name', 'k8s_node_name'], expr: selectors.withCustomAttributes('k8s_node_condition_memory_pressure', $._config) }),
              right: '1',
            }),
            'for': '10m',
            labels: {
              severity: 'info',
            },
            annotations: {
              description: '{{ $labels.k8s_node_name }} has an active MemoryPressure Condition. Available memory has fallen below the eviction threshold and the kubelet may start evicting pods.',
              summary: 'Node has an active MemoryPressure Condition.',
            },
          },
          {
            alert: 'K8sNodeDiskPressure',
            expr: promql.eq({
              left: promql.max({ by: ['k8s_cluster_name', 'k8s_node_name'], expr: selectors.withCustomAttributes('k8s_node_condition_disk_pressure', $._config) }),
              right: '1',
            }),
            'for': '10m',
            labels: {
              severity: 'info',
            },
            annotations: {
              description: '{{ $labels.k8s_node_name }} has an active DiskPressure Condition. Available disk space or inodes have fallen below the eviction threshold; the kubelet will garbage collect images and may start evicting pods.',
              summary: 'Node has an active DiskPressure Condition.',
            },
          },
          {
            alert: 'K8sNodePIDPressure',
            expr: promql.eq({
              left: promql.max({ by: ['k8s_cluster_name', 'k8s_node_name'], expr: selectors.withCustomAttributes('k8s_node_condition_pid_pressure', $._config) }),
              right: '1',
            }),
            'for': '10m',
            labels: {
              severity: 'info',
            },
            annotations: {
              description: '{{ $labels.k8s_node_name }} has an active PIDPressure Condition. The number of processes on the node is approaching the limit and the kubelet may start evicting pods.',
              summary: 'Node has an active PIDPressure Condition.',
            },
          },
          {
            local evictionWindowMinutes = 15,
            alert: 'K8sNodeEviction',
            expr: promql.gt({
              left: promql.count({
                by: ['k8s_cluster_name', 'k8s_node_name'],
                expr: promql.unless({
                  left: promql.max({
                    by: ['k8s_cluster_name', 'k8s_namespace_name', 'k8s_pod_name', 'k8s_node_name'],
                    expr: info.enrichWithNode(
                      'k8s_pod_status_reason',
                      transform=function(s) promql.eq({ left: s, right: podStatus.reason.evicted }),
                      keepUnmatched=true,
                      config=$._config,
                    ),
                  }),
                  right: promql.max({
                    by: ['k8s_cluster_name', 'k8s_namespace_name', 'k8s_pod_name'],
                    expr: promql.eq({ left: selectors.withCustomAttributes('k8s_pod_status_reason', $._config) + ' ' + promql.offset({ units: { m: evictionWindowMinutes } }), right: podStatus.reason.evicted }),
                  }),
                  on: ['k8s_cluster_name', 'k8s_namespace_name', 'k8s_pod_name'],
                }),
              }),
              right: if $._config.nodeEvictionRateThreshold == 0 then '0' else '%g' % [$._config.nodeEvictionRateThreshold * evictionWindowMinutes * 60],
            }),
            labels: {
              severity: 'info',
            },
            annotations: {
              // Under nodeInfoMode: 'targetInfo', multi-container and unmatched pods
              // pass through without k8s_node_name; guard the template only in that
              // mode so the default render stays byte-for-byte unchanged.
              description:
                (if info.mode($._config) == 'targetInfo' then
                   '{{ if $labels.k8s_node_name }}Node {{ $labels.k8s_node_name }} has evicted {{ $value }} pod(s){{ else }}{{ $value }} pod(s) with unattributed node were evicted{{ end }}'
                 else
                   'Node {{ $labels.k8s_node_name }} has evicted {{ $value }} pod(s)')
                + ' in the last %d minutes.' % evictionWindowMinutes,
              summary: 'Node is evicting pods.',
            },
          },
          {
            alert: 'K8sNodeTooManyPods',
            expr: promql.gt({
              left: promql.div({
                left: promql.count({
                  by: ['k8s_cluster_name', 'k8s_node_name'],
                  expr: activePods.activeBy(activePods.podMaxBy + ['k8s_node_name'], {}, $._config),
                }),
                // ignore nodes with a pod capacity of 1, like AWS Fargate nodes that only exist while their pod runs
                right: promql.gt({
                  left: promql.max({ by: ['k8s_cluster_name', 'k8s_node_name'], expr: selectors.withCustomAttributes('k8s_node_allocatable_pods', $._config) }),
                  right: '1',
                }),
              }),
              right: '0.95',
            }),
            'for': '15m',
            labels: {
              severity: 'info',
            },
            annotations: {
              description: 'Node {{ $labels.k8s_node_name }} is running {{ $value | humanizePercentage }} of its pod limit.',
              summary: 'Node is close to its pod limit.',
            },
          },
        ],
      },
    ],
  },
}
