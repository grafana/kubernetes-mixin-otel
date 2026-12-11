// Imported by queries and alerts — never import those back.
local info = import './info.libsonnet';
local podStatus = import './pod_status.libsonnet';
local selectors = import './selectors.libsonnet';
local tsqtsq = import 'github.com/grafana/tsqtsq/jsonnet/promql.libsonnet';

local promql = tsqtsq.promql;

local podMaxBy = ['k8s_cluster_name', 'k8s_namespace_name', 'k8s_pod_name'];

local phaseSelector(phaseValues, config) =
  if std.length(phaseValues) == 0
  then selectors.withCustomAttributes('k8s_pod_phase', config)
  else selectors.selector('k8s_pod_phase', phaseValues, config=config);

// Deduplicate collector replicas per pod UID before filtering to Pending/Running:
// phases advance monotonically within an incarnation (Pending=1 < Running=2 <
// Succeeded=3 < Failed=4 < Unknown=5), so a stale Running series from a replaced
// collector loses to Succeeded/Failed without letting an old incarnation's Failed
// sample hide a recreated pod of the same name when k8s_pod_uid is present.
// group by (<by>) collapses reused pod names to a single 1-valued series per pod
// so joins on podMaxBy never hit many-to-many errors. When k8s_pod_uid is absent,
// grouping on it is a no-op.
// known issue here: https://github.com/open-telemetry/opentelemetry-collector-contrib/issues/36819
local activeBy(by, phaseValues, config) =
  local uidBy = if std.member(by, 'k8s_pod_uid') then by else by + ['k8s_pod_uid'];
  // When grouping by node under nodeInfoMode, look up k8s_node_name from
  // target_info before aggregating away the (job, instance) join labels.
  local phaseExpr =
    if std.member(by, 'k8s_node_name') && info.mode(config) != 'off' then
      info.enrichWithNode('k8s_pod_phase', phaseValues, config=config)
    else
      phaseSelector(phaseValues, config);
  local perUidPhase = promql.max({
    by: uidBy,
    expr: phaseExpr,
  });
  local activePhase = promql.lte({
    left: promql.gte({ left: perUidPhase, right: podStatus.phase.pending }),
    right: podStatus.phase.running,
  });
  promql.group({
    by: by,
    expr: activePhase,
  });

local phaseActive(phaseValues, config) =
  activeBy(podMaxBy, phaseValues, config);

{
  // activeOnly joins on podMaxBy, so a caller deduping on a different tuple stops matching
  podMaxBy:: podMaxBy,
  containerMaxBy:: podMaxBy + ['k8s_container_name'],

  activeBy:: activeBy,

  activeOnly(expr, phaseValues, config)::
    promql.mul({
      left: expr,
      right: phaseActive(phaseValues, config),
      on: podMaxBy,
      groupLeft: [],
    }),
}
