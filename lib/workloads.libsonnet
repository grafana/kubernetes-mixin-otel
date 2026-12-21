// Imported by queries and variables — never import those back.
//
// OTel's k8sattributes processor attaches one resource attribute per owner kind
// (`k8s_<kind>_name`) rather than kube-state-metrics' unified `(workload,
// workload_type)` recording rule. This module resolves those six attributes into
// `(workload, workload_type)` in pure PromQL — either directly from promoted
// series labels (`workloadInfoMode: 'off'`) or from `target_info` via guarded
// PromQL `info()` (`workloadInfoMode: 'targetInfo'`).
local activePods = import './active_pods.libsonnet';
local selectors = import './selectors.libsonnet';
local tsqtsq = import 'github.com/grafana/tsqtsq/jsonnet/promql.libsonnet';

local promql = tsqtsq.promql;
local op = tsqtsq.MatchingOperator;

local ownerLabels = [
  'k8s_deployment_name',
  'k8s_replicaset_name',
  'k8s_statefulset_name',
  'k8s_daemonset_name',
  'k8s_job_name',
  'k8s_cronjob_name',
];

local validInfoModes = ['off', 'targetInfo'];
local requireInstance = { label: 'instance', operator: op.notEqual, value: '' };
local optionalOwnerMatchers = [
  { label: l, operator: op.regexMatch, value: '.*' }
  for l in ownerLabels
];

local infoMode(config) =
  local v = std.get(config, 'workloadInfoMode', 'off');
  assert std.isString(v) : 'workloadInfoMode must be a string (%s), got %s' % [std.join(' | ', validInfoModes), std.type(v)];
  assert std.member(validInfoModes, v) : 'workloadInfoMode must be one of %s, got %s' % [validInfoModes, std.manifestJsonMinified(v)];
  v;

local assertNoOwnerCustomAttributes(metric, config) =
  local customAttributes = std.get(std.get(config, 'custom', {}), 'attributes', []);
  local ownerCollisions = [a.label for a in customAttributes if std.member(ownerLabels, a.label)];
  assert ownerCollisions == [] :
         'custom.attributes label(s) %s are resolved from target_info when workloadInfoMode is enabled and cannot be matched on %s' % [ownerCollisions, metric];
  true;

local formatInfoMatchers(matchers) =
  assert std.length(matchers) > 0 : 'info() data label selector must contain at least one label matcher';
  '{%s}' % std.join(', ', ['%s%s"%s"' % [m.label, m.operator, m.value] for m in matchers]);

local maybeRate(expr, useRate) =
  if useRate then promql.rate({ expr: expr }) else expr;

// Attaches OTel's six k8s_<kind>_name owner labels from target_info when
// workloadInfoMode is enabled; returns the direct metric/rate expression when
// 'off' (byte-for-byte identical). Guards info() with instance!="" because
// pod-level metrics on multi-container pods lack service.instance.id under the
// Helm kubernetesAttributes preset and would otherwise collide on (job, "").
// info() returns an instant vector, so rate() stays inside it (looking up
// target_info at the step instant, not across $__rate_interval).
local enrichWithOwners(metric, values, attributes=[], useRate=false, config) =
  if infoMode(config) == 'off' then
    maybeRate(selectors.selector(metric, values, attributes=attributes, config=config), useRate)
  else
    assert assertNoOwnerCustomAttributes(metric, config);
    local metricExpr = maybeRate(
      selectors.selector(metric, values, attributes=attributes + [requireInstance], config=config),
      useRate,
    );
    'info(%s, %s)' % [metricExpr, formatInfoMatchers(optionalOwnerMatchers)];

// Applies a single workload branch's owner matchers either directly on the
// metric selector ('off') or inside info()'s dataLabelSelectors ('targetInfo').
// Keeps `attributes + ownerAttributes` order in 'off' mode for byte-for-byte
// selector invariance.
local filterMetric(metric, values, ownerAttributes, attributes=[], useRate=false, config) =
  assert std.length(ownerAttributes) > 0 : 'ownerAttributes must contain at least one label matcher';
  if infoMode(config) == 'off' then
    maybeRate(selectors.selector(metric, values, attributes=attributes + ownerAttributes, config=config), useRate)
  else
    assert assertNoOwnerCustomAttributes(metric, config);
    local metricExpr = maybeRate(
      selectors.selector(metric, values, attributes=attributes + [requireInstance], config=config),
      useRate,
    );
    'info(%s, %s)' % [metricExpr, formatInfoMatchers(ownerAttributes)];

local reservedGroupingLabels = ['workload', 'workload_type'];

local validateGroupingAttributes(config) =
  local groupingAttributes = std.get(std.get(config, 'custom', {}), 'groupingAttributes', []);
  local reserved = [a for a in groupingAttributes if std.member(reservedGroupingLabels, a)];
  assert reserved == [] :
         'custom.groupingAttributes cannot contain reserved workload label(s) %s' % [reserved];
  true;

local kindType(config, lower, pascal) =
  if std.get(config, 'usePascalCaseForWorkloadTypeLabelValues', false) then pascal else lower;

// Dropdown display order (used by $type variable and filterByWorkload branches).
// Keep separate from precedenceOrder below: Job must not overwrite CronJob.
local kinds(config) = [
  {
    type: kindType(config, 'deployment', 'Deployment'),
    label: 'k8s_deployment_name',
    guards: [],
  },
  {
    type: kindType(config, 'replicaset', 'ReplicaSet'),
    label: 'k8s_replicaset_name',
    // Pods owned by a Deployment carry both ReplicaSet and Deployment names;
    // exclude them from the standalone ReplicaSet branch.
    guards: [{ label: 'k8s_deployment_name', operator: tsqtsq.MatchingOperator.equal, value: '' }],
  },
  {
    type: kindType(config, 'statefulset', 'StatefulSet'),
    label: 'k8s_statefulset_name',
    guards: [],
  },
  {
    type: kindType(config, 'daemonset', 'DaemonSet'),
    label: 'k8s_daemonset_name',
    guards: [],
  },
  {
    type: kindType(config, 'cronjob', 'CronJob'),
    label: 'k8s_cronjob_name',
    guards: [],
  },
  {
    type: kindType(config, 'job', 'Job'),
    label: 'k8s_job_name',
    // Pods owned by a CronJob carry both Job and CronJob names; exclude them
    // from the standalone Job branch.
    guards: [{ label: 'k8s_cronjob_name', operator: tsqtsq.MatchingOperator.equal, value: '' }],
  },
];

// Lowest -> highest precedence for chained label_replace so Deployment overwrites
// ReplicaSet and CronJob overwrites Job.
local precedenceOrder(config) = [
  { type: kindType(config, 'replicaset', 'ReplicaSet'), label: 'k8s_replicaset_name' },
  { type: kindType(config, 'job', 'Job'), label: 'k8s_job_name' },
  { type: kindType(config, 'daemonset', 'DaemonSet'), label: 'k8s_daemonset_name' },
  { type: kindType(config, 'statefulset', 'StatefulSet'), label: 'k8s_statefulset_name' },
  { type: kindType(config, 'cronjob', 'CronJob'), label: 'k8s_cronjob_name' },
  { type: kindType(config, 'deployment', 'Deployment'), label: 'k8s_deployment_name' },
];

// Constant 1-element vector `{}` iff workloadType matches Grafana's `${type:pipe}`
// full-string regex; empty vector otherwise. Uses PromQL's anchored label_replace
// regex so substring kinds ("job" vs "cronjob") never false-match.
local typeGuard(workloadType) =
  promql.and({
    left: 'vector(1)',
    right: promql.label_replace({
      expr: promql.label_replace({
        expr: 'vector(1)',
        newLabel: '_t',
        replacement: workloadType,
        existingLabel: '',
        regex: '',
      }),
      newLabel: '_t',
      replacement: '',
      existingLabel: '_t',
      regex: '${type:pipe}',
    }),
  });

// Constant union of `{workload_type="<kind>"} => 1` for every allowed kind.
// Joining `and on (workload_type)` filters by `$type` (when filterType=true)
// and drops bare/static/CRD pods whose `workload_type` is empty.
local allowedTypes(config, filterType=true) =
  local arms = [
    promql.label_replace({
      expr: if filterType then typeGuard(k.type) else 'vector(1)',
      newLabel: 'workload_type',
      replacement: k.type,
      existingLabel: '',
      regex: '',
    })
    for k in kinds(config)
  ];
  std.foldl(function(left, right) promql.or({ left: left, right: right }), arms[1:], arms[0]);

// Single-scan workload attribution for queries with no $workload filter
// (workload-namespace, cluster.workloadsByNamespace, and the $workload variable).
// Callers must keep `ownerLabels` in `expr` and aggregate afterward to strip raw
// `k8s_*_name` labels and preserve ratio operator precedence.
local labelWorkload(expr, config, filterType=true) =
  assert validateGroupingAttributes(config);
  local labeled = std.foldl(
    function(acc, k)
      promql.label_replace({
        expr: promql.label_replace({
          expr: acc,
          newLabel: 'workload',
          replacement: '$1',
          existingLabel: k.label,
          regex: '(.+)',
        }),
        newLabel: 'workload_type',
        replacement: k.type,
        existingLabel: k.label,
        regex: '(.+)',
      }),
    precedenceOrder(config),
    expr,
  );
  promql.and({
    left: labeled,
    right: allowedTypes(config, filterType),
    on: ['workload_type'],
  });

// Six-branch selector union for queries filtered by $workload (resources/workload).
// Pushes `k8s_<kind>_name=~"${workload}"` into each branch's TSDB selector using
// Grafana's default Prometheus multi-select interpolation (so dots in DNS
// subdomain workload names are regex-escaped); passes both `!= ""` and
// `=~ "${workload}"` via `attributes` because tsqtsq's `values` map overwrites
// `defaultSelectors` for the same label.
local filterByWorkload(buildExpr, config) =
  assert validateGroupingAttributes(config);
  local branches = [
    local ownerAttributes = [
      { label: k.label, operator: tsqtsq.MatchingOperator.notEqual, value: '' },
      { label: k.label, operator: tsqtsq.MatchingOperator.regexMatch, value: '${workload}' },
    ] + k.guards;
    // tsqtsq's promql.and drops `on` when `on` is empty (std.length(on) > 0),
    // so format empty-label vector matching explicitly.
    '(%s and on () %s)' % [buildExpr(ownerAttributes), typeGuard(k.type)]
    for k in kinds(config)
  ];
  std.foldl(function(left, right) promql.or({ left: left, right: right }), branches[1:], branches[0]);

{
  ownerLabels:: ownerLabels,
  infoMode:: infoMode,
  enrichWithOwners:: enrichWithOwners,
  filterMetric:: filterMetric,
  kinds:: kinds,
  typeGuard:: typeGuard,
  allowedTypes:: allowedTypes,
  labelWorkload:: labelWorkload,
  filterByWorkload:: filterByWorkload,

  // Single-scan query for Grafana's `query_result(...)` on the $workload variable.
  // Reads all pods still reported by k8s_pod_phase (including completed Jobs) so
  // recently finished Jobs remain selectable.
  workloadVariableQuery(values, config)::
    promql.group({
      by: ['workload'],
      expr: labelWorkload(
        promql.max({
          by: activePods.podMaxBy + ownerLabels,
          expr: enrichWithOwners('k8s_pod_phase', values, config=config),
        }),
        config,
        filterType=true,
      ),
    }),
}
