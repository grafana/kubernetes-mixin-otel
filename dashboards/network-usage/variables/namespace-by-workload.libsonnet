// variables path must match the path in the kubernetes-mixin template
local workloadNamespaceVariables = import '../../resources/variables/workload-namespace.libsonnet';

{
  namespaceByWorkload(config):: workloadNamespaceVariables.workloadNamespace(config),
}
