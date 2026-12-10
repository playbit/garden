-- std.wgpu.adapter: GPUAdapter's methods.

-- A device with no feature and the default limits, requestdevicewith's
-- default descriptor.
fn requestdevice g ref Gpu, adapter Adapter -> opt Device = requestdevicewith g adapter DeviceDescriptor { }

-- AdapterRequestDeviceTransfer, WGPUDeviceDescriptorTransfer, the
-- required features' WGPUFeatureNames and the required limits'
-- WGPULimitsTransfer: a device with the features and the limits desc
-- asks for, which Dawn makes when the adapter has them (Adapter.features
-- and Adapter.limits). None when Dawn makes none, once that device's
-- loss, LOST_FAILED_CREATION, has come too, which Dawn's server sends
-- with the answer. Its errors and its loss come on g.events
-- (std.wgpu.Gpu), and what it has is std.wgpu.device.features and
-- std.wgpu.device.limits. A connection has one device at a time: another
-- may be asked for once the loss of the one before has come.
fn requestdevicewith g ref Gpu, adapter Adapter, desc DeviceDescriptor -> opt Device = {
  if g.lostdevice != 0 && !g.lostcame then fail "requestdevice: a second device while the first is not lost"
  if desc.requiredfeatures & (FEATURE_SUBGROUPS ^ 0xFFFFFFFFFFFFFFFF) != 0 then fail "requestdevice: a feature that is not a FEATURE_"
  let subgroups = desc.requiredfeatures & FEATURE_SUBGROUPS != 0
  room 272
  let start = len
  let future = newfuture g
  let h = newid g ObjDevice
  let lost = newfuture g
  put RequestDevice { cmd = CmdAdapterRequestDevice, adapter = adapter.id, manager = Handle { INSTANCE, 0 }, future = future, device = h, lost = lost } 48
  put DeviceDesc { label = nolabel (), features = (if subgroups then 1 else 0), haslimits = (if let _ = desc.requiredlimits then 1 else 0), queue = Labelled { label = nolabel () } } 64
  if subgroups then put FEATURE_NAME_SUBGROUPS 4
  if let limits = desc.requiredlimits then put limits 152
  done start
  g.lostfuture = lost
  g.lostdevice = h.id
  g.devicegen = h.gen
  g.lostcame = false
  if wait g future (nowhere ()) == STATUS_SUCCESS then return Some Device { h.id }
  while !g.lostcame {
    if g.gone != 0 then gone g
    if !take g (nowhere ()) then idle g
  }
  None
}

fn release g ref Gpu, adapter Adapter = unregister g ObjAdapter adapter.id
