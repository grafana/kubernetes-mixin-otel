local selectors = import '../../lib/selectors.libsonnet';
local workloads = import '../../lib/workloads.libsonnet';

local config = (import '../../config.libsonnet')._config;

local pascalConfig = config {
  usePascalCaseForWorkloadTypeLabelValues: true,
};

local configWithCustomAttributes = config {
  custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] },
};

{
  testWorkloads_Kinds_OrderGuardsAndPascalCase:
    local lowerTypes = [k.type for k in workloads.kinds(config)];
    local minimalTypes = [k.type for k in workloads.kinds({})];
    local pascalTypes = [k.type for k in workloads.kinds(pascalConfig)];
    local expectedLower = ['deployment', 'replicaset', 'statefulset', 'daemonset', 'cronjob', 'job'];
    local expectedPascal = ['Deployment', 'ReplicaSet', 'StatefulSet', 'DaemonSet', 'CronJob', 'Job'];
    assert lowerTypes == expectedLower && minimalTypes == expectedLower :
           'kinds() must default to lowercase dropdown order even on minimal {} config.\nGot: %s / %s' % [lowerTypes, minimalTypes];
    assert pascalTypes == expectedPascal :
           'kinds() must honor usePascalCaseForWorkloadTypeLabelValues.\nGot: %s' % [pascalTypes];
    local byLabel = { [k.label]: k.guards for k in workloads.kinds(config) };
    // ReplicaSet must exclude Deployment-owned pods and Job must exclude CronJob-owned pods.
    assert byLabel.k8s_replicaset_name == [{ label: 'k8s_deployment_name', operator: '=', value: '' }]
           && byLabel.k8s_job_name == [{ label: 'k8s_cronjob_name', operator: '=', value: '' }]
           && byLabel.k8s_deployment_name == []
           && byLabel.k8s_cronjob_name == [] :
           'per-kind guards must keep Deployment/ReplicaSet and CronJob/Job branches disjoint.\nGot: %s' % std.toString(byLabel);
    'PASS: kinds order, guards, minimal config fallback, and PascalCase',

  testWorkloads_LabelWorkload_PrecedenceAndAllowedTypes:
    local withType = workloads.labelWorkload('metric', config, filterType=true);
    local withoutType = workloads.labelWorkload('metric', config, filterType=false);
    // Chained label_replace wraps innermost -> outermost (replicaset -> ... -> deployment),
    // so the outermost label_replace must inspect k8s_deployment_name before k8s_replicaset_name
    // and k8s_cronjob_name before k8s_job_name in text order from left to right.
    // Because outer calls appear to the right of inner calls in the suffix args,
    // deployment's label must appear AFTER replicaset's label, and cronjob AFTER job.
    local posRs = std.findSubstr('"k8s_replicaset_name"', withType)[0];
    local posDeploy = std.findSubstr('"k8s_deployment_name"', withType)[0];
    local posJob = std.findSubstr('"k8s_job_name"', withType)[0];
    local posCron = std.findSubstr('"k8s_cronjob_name"', withType)[0];
    assert posRs < posDeploy && posJob < posCron :
           'labelWorkload must fold lowest -> highest precedence so Deployment overwrites ReplicaSet and CronJob overwrites Job.\nGot:\n%s' % withType;
    assert std.member(withType, ' and on (workload_type) ')
           && std.member(withType, '${type:pipe}') :
           'labelWorkload(filterType=true) must join on workload_type with ${type:pipe} type guards.\nGot:\n%s' % withType;
    assert std.member(withoutType, ' and on (workload_type) ')
           && !std.member(withoutType, '${type:pipe}') :
           'labelWorkload(filterType=false) must drop bare pods without referencing ${type:pipe}.\nGot:\n%s' % withoutType;
    'PASS: labelWorkload precedence order and allowedTypes filtering',

  testWorkloads_FilterByWorkload_ExplicitEmptyOnAndBothOwnerMatchers:
    local expr = workloads.filterByWorkload(
      function(ownerAttributes)
        selectors.selector('k8s_pod_memory_working_set_bytes', { k8s_cluster_name: '${cluster:pipe}' }, attributes=ownerAttributes, config=configWithCustomAttributes),
      configWithCustomAttributes,
    );
    // tsqtsq's promql.and silently strips `on: []`, so each branch must explicitly emit `and on ()`.
    assert std.length(std.findSubstr(' and on () ', expr)) == 6 :
           'filterByWorkload must emit explicit `and on ()` on all 6 branches.\nGot:\n%s' % expr;
    // Passing both != "" and =~ "${workload}" via attributes keeps both matchers
    // instead of values overwriting defaultSelectors, uses Prometheus default
    // regex escaping instead of unescaped :pipe, and propagates custom.attributes.
    local missing = [
      k.label
      for k in workloads.kinds(configWithCustomAttributes)
      if !std.member(expr, '%s!=""' % k.label)
         || !std.member(expr, '%s=~"${workload}"' % k.label)
    ];
    assert missing == [] && !std.member(expr, '${workload:pipe}') :
           'filterByWorkload must emit both != "" and =~ "${workload}" (never :pipe) for every kind; missing: %s\nGot:\n%s' % [missing, expr];
    assert std.length(std.findSubstr('env="prod"', expr)) == 6 :
           'custom.attributes must propagate into every filterByWorkload branch.\nGot:\n%s' % expr;
    'PASS: filterByWorkload preserves explicit `and on ()`, both owner matchers, and custom.attributes',

  testWorkloads_WorkloadVariableQuery_SingleScanWithCustomAttributes:
    local q = workloads.workloadVariableQuery(
      { k8s_cluster_name: '${cluster:pipe}', k8s_namespace_name: '${namespace:pipe}' },
      configWithCustomAttributes,
    );
    assert std.startsWith(q, 'group by (workload) (')
           && std.length(std.findSubstr('k8s_pod_phase{', q)) == 1
           && std.member(q, 'env="prod"') :
           'workloadVariableQuery must be a single-scan group by (workload) over k8s_pod_phase with custom.attributes.\nGot:\n%s' % q;
    'PASS: workloadVariableQuery single-scan with custom.attributes',
}
