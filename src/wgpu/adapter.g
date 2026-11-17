-- wgpu.adapter: GPUAdapter's methods.

-- AdapterRequestDeviceTransfer and WGPUDeviceDescriptorTransfer: a
-- device with no feature and the default limits. None when Dawn makes
-- none, once that device's loss, LOST_FAILED_CREATION, has come too,
-- which Dawn's server sends with the answer. Its errors and its loss
-- come on g.events (wgpu.Gpu). A connection has one device at a time:
-- another may be asked for once the loss of the one before has come.
fn requestdevice g ref Gpu, adapter Adapter -> opt Device = {
  if g.lostdevice != 0 && !g.lostcame then fail "requestdevice: a second device while the first is not lost";
  room 112;
  let start = len;
  let future = newfuture g;
  let h = newid g OBJ_DEVICE;
  let lost = newfuture g;
  put RequestDevice { cmd = CMD_ADAPTER_REQUEST_DEVICE, adapter = adapter.id, manager = Handle { INSTANCE, 0 }, future = future, device = h, lost = lost } 48;
  put DeviceDescriptor { label = nolabel (), queue = Labelled { label = nolabel () } } 64;
  done start;
  g.lostfuture = lost;
  g.lostdevice = h.id;
  g.lostcame = false;
  if wait g future (nowhere ()) == STATUS_SUCCESS then return Some Device { h.id };
  while !g.lostcame { if g.gone != 0 then gone g; if !take g (nowhere ()) then idle g; };
  None;
};

fn release g ref Gpu, adapter Adapter = unregister g OBJ_ADAPTER adapter.id;
