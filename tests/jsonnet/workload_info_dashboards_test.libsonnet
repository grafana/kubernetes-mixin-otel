// Full-mixin integration test for workloadInfoMode: 'targetInfo' (kept separate
// from workload_info_test.libsonnet because importing mixin.libsonnet pulls in
// Grafonnet, which OOMs go-jsonnet's jsonnet-lint).
local mixin = import '../../mixin.libsonnet';

local infoMixin = mixin {
  _config+:: {
    workloadInfoMode: 'targetInfo',
  },
};

local dashboards = infoMixin.grafanaDashboards;
local expectedInfoDashboards = [
  'k8s-resources-workloads-namespace.json',
  'k8s-resources-workload.json',
  'k8s-resources-cluster.json',
];

{
  testWorkloadInfo_FullMixinRendersAndScopesInfoToWorkloadDashboards:
    local missingInfo = [
      name
      for name in expectedInfoDashboards
      if !std.member(std.manifestJsonMinified(dashboards[name]), 'info(')
    ];
    assert missingInfo == [] :
           'workloadInfoMode: "targetInfo" must emit info() in workload-namespace, workload, and cluster dashboards; missing in: %s' % [missingInfo];

    // Confirm $workload template variable query_result uses info().
    local workloadVar = [v for v in dashboards['k8s-resources-workload.json'].templating.list if v.name == 'workload'][0];
    assert std.startsWith(workloadVar.query, 'query_result(group by (workload) (')
           && std.member(workloadVar.query, 'info(k8s_pod_phase{instance!=""') :
           '$workload variable must use info() under workloadInfoMode: "targetInfo".\nGot:\n%s' % workloadVar.query;

    // Confirm info() does not leak into unrelated dashboards or alert rules.
    local leakedDashboards = [
      name
      for name in std.objectFields(dashboards)
      if !std.member(expectedInfoDashboards, name)
         && std.member(std.manifestJsonMinified(dashboards[name]), 'info(')
    ];
    assert leakedDashboards == [] :
           'workloadInfoMode: "targetInfo" must not leak info() into unrelated dashboards: %s' % [leakedDashboards];
    assert !std.member(std.manifestJsonMinified(infoMixin.prometheusAlerts), 'info(') :
           'workloadInfoMode: "targetInfo" must not leak info() into prometheusAlerts.';
    'PASS: full mixin renders with workloadInfoMode: "targetInfo" scoped strictly to the 3 workload-aware dashboards',
}
