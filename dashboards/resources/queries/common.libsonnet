// Shared query builders for all resource dashboards, built on the tsqtsq
// jsonnet library (the same PromQL query API as the TypeScript tsqtsq).
//
// The helpers here encode this mixin's conventions -- OTel semantic
// convention labels, and de-duplication of series via max by the container or
// pod identity labels -- expressed through the shared tsqtsq primitives.
local activePods = import '../../../lib/active_pods.libsonnet';
local grouping = import '../../../lib/grouping.libsonnet';
local info = import '../../../lib/info.libsonnet';
local selectors = import '../../../lib/selectors.libsonnet';
local tsqtsq = import 'github.com/grafana/tsqtsq/jsonnet/promql.libsonnet';

local promql = tsqtsq.promql;

local maxBy = activePods.containerMaxBy;
local podMaxBy = activePods.podMaxBy;
local nodeMaxBy = ['k8s_cluster_name', 'k8s_node_name'];

local selector = selectors.selector;
local maybeWithGrouping = grouping.maybeWithGrouping;
local activeOnly = activePods.activeOnly;

{
  metricSum(metric, values, by=null, attributes=[], config)::
    promql.sum({
      by: maybeWithGrouping(by, config),
      expr: promql.max({ by: maybeWithGrouping(maxBy, config), expr: info.filterByNode(metric, values, attributes, config=config) }),
    }),

  metricSumPodLevel(metric, values, by=null, attributes=[], config)::
    promql.sum({
      by: maybeWithGrouping(by, config),
      expr: promql.max({ by: maybeWithGrouping(podMaxBy, config), expr: info.filterByNode(metric, values, attributes, config=config) }),
    }),

  metricSumNodeLevel(metric, values, by=null, attributes=[], config)::
    promql.sum({
      by: maybeWithGrouping(by, config),
      expr: promql.max({ by: maybeWithGrouping(nodeMaxBy, config), expr: selector(metric, values, attributes, config=config) }),
    }),

  rateSum(metric, values, by=null, attributes=[], config)::
    promql.sum({
      by: maybeWithGrouping(by, config),
      expr: promql.max({ by: maybeWithGrouping(maxBy, config), expr: info.filterByNode(metric, values, attributes, useRate=true, config=config) }),
    }),

  rateSumPodLevel(metric, values, by=null, attributes=[], config)::
    promql.sum({
      by: maybeWithGrouping(by, config),
      expr: promql.max({ by: maybeWithGrouping(podMaxBy, config), expr: info.filterByNode(metric, values, attributes, useRate=true, config=config) }),
    }),

  // For k8s.pod.network.* metrics: keeps `interface` in the dedup so a pod with
  // several interfaces reports their sum rather than its busiest one.
  rateSumPodNetwork(metric, values, by=null, attributes=[], config)::
    promql.sum({
      by: maybeWithGrouping(by, config),
      expr: promql.max({ by: maybeWithGrouping(podMaxBy + ['interface'], config), expr: info.filterByNode(metric, values, attributes, useRate=true, config=config) }),
    }),

  rateAvg(metric, values, by=null, attributes=[], config)::
    promql.avg({
      by: maybeWithGrouping(by, config),
      expr: promql.max({ by: maybeWithGrouping(maxBy, config), expr: info.filterByNode(metric, values, attributes, useRate=true, config=config) }),
    }),

  ratioSum(numeratorMetric, denominatorMetric, values, by=null, useRate=false, config)::
    promql.sum({
      by: maybeWithGrouping(by, config),
      expr: promql.div({
        left: promql.max({ by: maybeWithGrouping(maxBy, config), expr: info.filterByNode(numeratorMetric, values, useRate=useRate, config=config) }),
        right: promql.max({ by: maybeWithGrouping(maxBy, config), expr: info.filterByNode(denominatorMetric, values, config=config) }),
      }),
    }),

  ratioSumPodLevel(numeratorMetric, denominatorMetric, values, by=null, useRate=false, config)::
    promql.sum({
      by: maybeWithGrouping(by, config),
      expr: promql.div({
        left: promql.max({ by: maybeWithGrouping(podMaxBy, config), expr: info.filterByNode(numeratorMetric, values, useRate=useRate, config=config) }),
        right: promql.sum({
          by: maybeWithGrouping(podMaxBy, config),
          expr: promql.max({ by: maybeWithGrouping(maxBy, config), expr: info.filterByNode(denominatorMetric, values, config=config) }),
        }),
      }),
    }),

  differenceSum(metric1, metric2, values, by=null, config)::
    promql.sum({
      by: maybeWithGrouping(by, config),
      expr: promql.sub({
        left: promql.max({ by: maybeWithGrouping(maxBy, config), expr: info.filterByNode(metric1, values, config=config) }),
        right: promql.max({ by: maybeWithGrouping(maxBy, config), expr: info.filterByNode(metric2, values, config=config) }),
      }),
    }),

  differenceSumPodLevel(metric1, metric2, values, by=null, config)::
    promql.sum({
      by: maybeWithGrouping(by, config),
      expr: promql.sub({
        left: promql.max({ by: maybeWithGrouping(podMaxBy, config), expr: info.filterByNode(metric1, values, config=config) }),
        right: promql.max({ by: maybeWithGrouping(podMaxBy, config), expr: info.filterByNode(metric2, values, config=config) }),
      }),
    }),

  metricSumActiveOnly(metric, values, phaseValues, by=null, config)::
    promql.sum({
      by: maybeWithGrouping(by, config),
      expr: promql.max({ by: maybeWithGrouping(maxBy, config), expr: activeOnly(info.filterByNode(metric, values, config=config), info.withoutNode(phaseValues, config), config) }),
    }),

  ratioSumActiveOnly(numeratorMetric, denominatorMetric, values, phaseValues, by=null, useRate=false, config)::
    promql.sum({
      by: maybeWithGrouping(by, config),
      expr: promql.div({
        left: promql.max({ by: maybeWithGrouping(maxBy, config), expr: info.filterByNode(numeratorMetric, values, useRate=useRate, config=config) }),
        right: promql.max({ by: maybeWithGrouping(maxBy, config), expr: activeOnly(info.filterByNode(denominatorMetric, values, config=config), info.withoutNode(phaseValues, config), config) }),
      }),
    }),

  ratioSumActiveOnlyPodLevel(numeratorMetric, denominatorMetric, values, phaseValues, by=null, useRate=false, config)::
    promql.sum({
      by: maybeWithGrouping(by, config),
      expr: promql.div({
        left: promql.max({ by: maybeWithGrouping(podMaxBy, config), expr: info.filterByNode(numeratorMetric, values, useRate=useRate, config=config) }),
        right: activeOnly(
          promql.sum({
            by: maybeWithGrouping(podMaxBy, config),
            expr: promql.max({ by: maybeWithGrouping(maxBy, config), expr: info.filterByNode(denominatorMetric, values, config=config) }),
          }),
          info.withoutNode(phaseValues, config),
          config,
        ),
      }),
    }),
}
