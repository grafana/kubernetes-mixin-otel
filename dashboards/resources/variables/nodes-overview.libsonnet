local commonVariables = import './common.libsonnet';

{
  nodesOverview(config)::
    local datasource = commonVariables.datasource(config);
    {
      datasource: datasource,
      cluster: commonVariables.cluster(datasource, config),
    },
}
