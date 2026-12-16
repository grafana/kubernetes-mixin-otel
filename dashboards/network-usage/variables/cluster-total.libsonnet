// variables path must match the path in the kubernetes-mixin template
local clusterVariables = import '../../resources/variables/cluster.libsonnet';

{
  clusterTotal(config):: clusterVariables.cluster(config),
}
