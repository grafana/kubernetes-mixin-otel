// expect: nodeInfoMode must be one of
local info = import '../../../lib/info.libsonnet';

info.mode({ nodeInfoMode: 'unknown' })
