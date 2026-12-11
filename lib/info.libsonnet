// Imported by queries and alerts — never import those back.
//
// Opt-in PromQL info() helpers for attributing pod and container metrics to
// their node via target_info instead of copying k8s_node_name onto every
// datapoint.
local selectors = import './selectors.libsonnet';
local tsqtsq = import 'github.com/grafana/tsqtsq/jsonnet/promql.libsonnet';

local promql = tsqtsq.promql;
local op = tsqtsq.MatchingOperator;

local requireInstance = { label: 'instance', operator: op.notEqual, value: '' };
local emptyInstance = { label: 'instance', operator: op.equal, value: '' };

local enabled(config) =
  local v = std.get(config, 'useInfoForNodes', false);
  assert std.isBoolean(v) : 'useInfoForNodes must be a boolean, got %s' % std.type(v);
  v;

local hasNodeFilter(values) =
  std.get(values, 'k8s_node_name') != null;

local stripNode(values) = {
  [k]: values[k]
  for k in std.objectFields(values)
  if k != 'k8s_node_name'
};

local maybeRate(expr, useRate) =
  if useRate then promql.rate({ expr: expr }) else expr;

local applyTransform(expr, transform) =
  if transform != null then transform(expr) else expr;

// Keep bare metric selectors (no empty `{}`) when values, attributes and
// custom.attributes are all empty so disabled renders stay byte-for-byte
// identical to selectors.withCustomAttributes.
local baseSelector(metric, values, attributes, config) =
  if values == {} && attributes == [] then
    selectors.withCustomAttributes(metric, config)
  else
    selectors.selector(metric, values, attributes, config=config);

{
  enabled:: enabled,

  // Drops k8s_node_name from phaseValues when useInfoForNodes is enabled so
  // activeOnly joins on pod identity without redundant info() calls on
  // k8s_pod_phase (and without dropping multi-container pods whose container
  // metrics carry a per-container instance while k8s_pod_phase lacks one).
  withoutNode(values, config)::
    if enabled(config) && hasNodeFilter(values) then stripNode(values) else values,

  // Replaces a k8s_node_name filter in `values` with info(..., {k8s_node_name=~"..."})
  // when useInfoForNodes is enabled; passes through unchanged otherwise.
  filterByNode(metric, values, attributes=[], useRate=false, config)::
    if !enabled(config) || !hasNodeFilter(values) then
      maybeRate(selectors.selector(metric, values, attributes, config=config), useRate)
    else
      local customAttributes = std.get(std.get(config, 'custom', {}), 'attributes', []);
      local nodeCollisions = [a.label for a in customAttributes if a.label == 'k8s_node_name'];
      assert nodeCollisions == [] :
             'custom.attributes label(s) %s are already matched by a dashboard variable on %s; the variable wins and the custom matcher would be discarded' % [nodeCollisions, metric];
      local metricExpr = maybeRate(
        selectors.selector(metric, stripNode(values), attributes + [requireInstance], config=config),
        useRate,
      );
      'info(%s, {k8s_node_name=~"%s"})' % [metricExpr, values.k8s_node_name],

  // Attaches k8s_node_name from target_info when useInfoForNodes is enabled.
  // Guards info() with instance!="" because pod-level metrics on
  // multi-container pods lack service.instance.id under the OTel Collector
  // Helm kubernetesAttributes preset and would otherwise collide on (job, "").
  // With keepUnmatched=true, uses {k8s_node_name=~".*"} and passes instance=""
  // series through via `or` so unmatched and multi-container pods stay visible
  // unattributed (matching default behavior when k8s_node_name is absent).
  enrichWithNode(metric, values={}, attributes=[], transform=null, keepUnmatched=false, config)::
    if !enabled(config) then
      applyTransform(baseSelector(metric, values, attributes, config), transform)
    else
      local withInstance = applyTransform(
        selectors.selector(metric, values, attributes + [requireInstance], config=config),
        transform,
      );
      if keepUnmatched then
        local infoExpr = 'info(%s, {k8s_node_name=~".*"})' % [withInstance];
        local withoutInstance = applyTransform(
          selectors.selector(metric, values, attributes + [emptyInstance], config=config),
          transform,
        );
        promql.or({ left: infoExpr, right: withoutInstance })
      else
        'info(%s, {k8s_node_name=~".+"})' % [withInstance],
}
