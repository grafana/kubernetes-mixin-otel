local activePods = import '../../lib/active_pods.libsonnet';

local config = (import '../../config.libsonnet')._config;

local configWithCustomAttributes = config {
  custom+: { attributes: [{ label: 'env', operator: '=', value: 'prod' }] },
};

{
  testActivePods_ActiveBy_DedupsPerUidBeforeFiltering:
    local bare = activePods.activeBy(activePods.podMaxBy, {}, config);
    local expectedBare = 'group by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name) (((max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_pod_uid) (k8s_pod_phase) >= 1) <= 2))';
    assert bare == expectedBare :
           'activeBy must dedup per pod UID before filtering [1, 2], collapse reused names via group by, and omit empty braces when phaseValues and custom.attributes are empty.\nExpected:\n%s\n\nGot:\n%s' % [expectedBare, bare];

    local withValues = activePods.activeBy(
      activePods.podMaxBy + ['k8s_node_name'],
      { k8s_cluster_name: '${cluster:pipe}' },
      configWithCustomAttributes,
    );
    local expectedWithValues = 'group by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_node_name) (((max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_node_name, k8s_pod_uid) (k8s_pod_phase{env="prod", k8s_cluster_name=~"${cluster:pipe}"}) >= 1) <= 2))';
    assert withValues == expectedWithValues :
           'activeBy must preserve extra grouping labels, phaseValues, and custom.attributes in a single k8s_pod_phase scan.\nExpected:\n%s\n\nGot:\n%s' % [expectedWithValues, withValues];

    // Passing a tuple that already includes k8s_pod_uid must not duplicate it in max by.
    local alreadyHasUid = activePods.activeBy(activePods.podMaxBy + ['k8s_pod_uid'], {}, config);
    assert std.length(std.findSubstr('k8s_pod_uid', alreadyHasUid)) == 2 :
           'activeBy must not duplicate k8s_pod_uid when already present in by.\nGot:\n%s' % alreadyHasUid;
    'PASS: activeBy deduplicates per pod UID before filtering and preserves selectors',

  testActivePods_ActiveOnly_JoinsOnPodMaxByWithSinglePhaseScan:
    local joined = activePods.activeOnly('k8s_container_cpu_request{env="prod"}', {}, configWithCustomAttributes);
    local expected = '(k8s_container_cpu_request{env="prod"} * on (k8s_cluster_name, k8s_namespace_name, k8s_pod_name) group_left() group by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name) (((max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_pod_uid) (k8s_pod_phase{env="prod"}) >= 1) <= 2)))';
    assert joined == expected :
           'activeOnly must join on podMaxBy with a single per-UID phase scan.\nExpected:\n%s\n\nGot:\n%s' % [expected, joined];
    'PASS: activeOnly joins on podMaxBy with a single per-UID phase scan',

  testActivePods_ActiveBy_ResolvesNodeFromTargetInfoWhenGroupingByNode:
    local configInfo = config { nodeInfoMode: 'targetInfo' };
    local nodeGrouped = activePods.activeBy(activePods.podMaxBy + ['k8s_node_name'], {}, configInfo);
    local expected = 'group by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_node_name) (((max by (k8s_cluster_name, k8s_namespace_name, k8s_pod_name, k8s_node_name, k8s_pod_uid) (info(k8s_pod_phase{instance!=""}, {k8s_node_name=~".+"})) >= 1) <= 2))';
    assert nodeGrouped == expected :
           'activeBy grouping by node under nodeInfoMode: "targetInfo" must resolve k8s_node_name via info() before per-UID dedup.\nExpected:\n%s\n\nGot:\n%s' % [expected, nodeGrouped];
    local podOnly = activePods.activeBy(activePods.podMaxBy, {}, configInfo);
    assert podOnly == activePods.activeBy(activePods.podMaxBy, {}, config) :
           'activeBy not grouping by node must not call info() on k8s_pod_phase under nodeInfoMode: "targetInfo".\nGot:\n%s' % podOnly;
    'PASS: activeBy resolves k8s_node_name via info() only when grouping by node',
}
