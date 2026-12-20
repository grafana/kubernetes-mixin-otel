local commonVariables = import './common.libsonnet';

{
  multiCluster(config)::
    {
      datasource: commonVariables.datasource(config),
    },
}
