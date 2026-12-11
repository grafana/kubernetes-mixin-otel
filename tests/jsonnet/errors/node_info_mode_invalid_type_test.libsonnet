// expect: nodeInfoMode must be a string
local info = import '../../../lib/info.libsonnet';

info.mode({ nodeInfoMode: true })
