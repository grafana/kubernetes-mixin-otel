// expect: useInfoForNodes must be a boolean
local info = import '../../../lib/info.libsonnet';

info.enabled({ useInfoForNodes: 'true' })
