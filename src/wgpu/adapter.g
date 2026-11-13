-- wgpu.adapter: GPUAdapter's methods.

-- AdapterRequestDeviceTransfer and WGPUDeviceDescriptorTransfer: a
-- device with no feature and the default limits. None when Dawn makes
-- none. The device's loss, if it comes, is printed and set in the
-- connection (wgpu, answer).
fn requestdevice g ref Gpu, adapter Adapter -> opt Device = {
  room g 112;
  let start = len;
  let future = newfuture g;
  let id = newid g OBJ_DEVICE;
  let lost = newfuture g;
  put RequestDevice { cmd = CMD_ADAPTER_REQUEST_DEVICE, adapter = adapter.id, manager = Handle { INSTANCE, 0 }, future = future, device = Handle { id, 0 }, lost = lost } 48;
  put DeviceDescriptor { label = nolabel (), queue = Labelled { label = nolabel () } } 64;
  done start;
  g.lostfuture = lost;
  if wait g future "" != STATUS_SUCCESS then return None;
  Some Device { id };
};

fn release g ref Gpu, adapter Adapter = unregister g OBJ_ADAPTER adapter.id;
