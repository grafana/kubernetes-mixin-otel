local mixin = import '../../mixin.libsonnet';

local exprFor(alert, config) =
  local m = mixin { _config+:: config };
  local rules = std.flattenArrays([group.rules for group in m.prometheusAlerts.groups]);
  local matching = std.filter(function(r) r.alert == alert, rules);
  assert std.length(matching) == 1 : 'expected exactly one %s rule, found %d' % [alert, std.length(matching)];
  matching[0].expr;

local conditionAlerts = [
  { alert: 'K8sNodeNotReady', metric: 'k8s_node_condition_ready', comparison: '<= 0' },
  { alert: 'K8sNodeMemoryPressure', metric: 'k8s_node_condition_memory_pressure', comparison: '== 1' },
  { alert: 'K8sNodeDiskPressure', metric: 'k8s_node_condition_disk_pressure', comparison: '== 1' },
  { alert: 'K8sNodePIDPressure', metric: 'k8s_node_condition_pid_pressure', comparison: '== 1' },
];

{
  testNodeConditionExprsHaveNoSelectorsByDefault:
    local failures = [
      '%s expected:\n%s\n\ngot:\n%s' % [a.alert, expected, result]
      for a in conditionAlerts
      for expected in ['(max by (k8s_cluster_name, k8s_node_name) (%s) %s)' % [a.metric, a.comparison]]
      for result in [exprFor(a.alert, {})]
      if result != expected
    ];
    assert failures == [] : 'node condition exprs changed unexpectedly with no custom attributes.\n%s' % std.join('\n\n', failures);
    'PASS: all four node condition exprs unchanged when custom.attributes is unset',

  testNodeConditionExprsApplyCustomAttributes:
    local config = { custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] } };
    local failures = [
      '%s expected:\n%s\n\ngot:\n%s' % [a.alert, expected, result]
      for a in conditionAlerts
      for expected in ['(max by (k8s_cluster_name, k8s_node_name) (%s{env="prod"}) %s)' % [a.metric, a.comparison]]
      for result in [exprFor(a.alert, config)]
      if result != expected
    ];
    assert failures == [] : 'custom.attributes not applied to every node condition alert.\n%s' % std.join('\n\n', failures);
    'PASS: custom.attributes applied to all four node condition alerts',

  testNodeEvictionThresholdDefaultsToAnyEviction:
    local expr = exprFor('K8sNodeEviction', {});
    assert std.endsWith(expr, ' > 0)') : 'expected K8sNodeEviction to fire on any eviction by default, got:\n%s' % expr;
    'PASS: K8sNodeEviction defaults to firing above 0 evictions',

  testNodeEvictionThresholdRendersFractionalCounts:
    local expr = exprFor('K8sNodeEviction', { nodeEvictionRateThreshold: 0.0005 });
    assert std.endsWith(expr, ' > 0.45)') : 'expected a 0.0005/s threshold to compare against 0.45 evictions per 15m, got:\n%s' % expr;
    'PASS: nodeEvictionRateThreshold renders fractional 15 minute counts',

  testNodeEvictionThresholdScalesRateToFifteenMinuteCount:
    local expr = exprFor('K8sNodeEviction', { nodeEvictionRateThreshold: 0.01 });
    assert std.endsWith(expr, ' > 9)') : 'expected a 0.01/s threshold to compare against 9 evictions per 15m, got:\n%s' % expr;
    'PASS: nodeEvictionRateThreshold is scaled to a 15 minute count',

  testNodeTooManyPodsDeduplicatesPerUidAndAppliesCustomAttributes:
    local expr = exprFor('K8sNodeTooManyPods', {});
    local expectedActive = 'group by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_node_name) (((max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_node_name, k8s_pod_uid) (k8s_pod_phase) >= 1) <= 2))';
    assert std.member(expr, expectedActive) :
           'K8sNodeTooManyPods must dedup k8s_pod_phase per pod UID before filtering [1, 2] and collapse reused pod names via group by.\nGot:\n%s' % expr;
    local customExpr = exprFor('K8sNodeTooManyPods', { custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] } });
    assert std.member(customExpr, 'k8s_pod_phase{env="prod"}')
           && std.member(customExpr, 'k8s_node_allocatable_pods{env="prod"}') :
           'custom.attributes must reach both k8s_pod_phase and k8s_node_allocatable_pods on K8sNodeTooManyPods.\nGot:\n%s' % customExpr;
    'PASS: K8sNodeTooManyPods deduplicates per UID before phase filtering and applies custom.attributes',
}
