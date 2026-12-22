-- Both callers bind the packed outline as a linear RGBA8 texture named image.
-- Analytical two-axis coverage after Eric Lengyel, GPU-Centered Font Rendering
-- Directly from Glyph Outlines (JCGT 2017) and the Slug reference shader.
-- The G preparer splits at extrema, so endpoint signs decide ray eligibility.
-- The WGSL is src/std/outline/gpu.wgsl.
const COVERAGE str = blob "8r6XPJTqzTFnBfC8XuK8u91D6D2b8dm9o9tRf6iQhoWC"

-- WebGPU core requires 8192. On the Pi's compatibility device the
-- complete outline, corner and shadow paths stall V3D shader compilation.
fn compact g ref wgpu.Gpu -> bool = g.adapterlimits.maxtexturedimension2d < 8192

fn module g ref wgpu.Gpu, device wgpu.Device, stages str -> wgpu.ShaderModule = {
  var code = buffer byte
  let mode = if compact g then "const COMPACT_COVERAGE = true;\n" else "const COMPACT_COVERAGE = false;\n"
  for c in mode { push code c }
  for c in COVERAGE { push code c }
  for c in stages { push code c }
  wgpu.device.createshadermodule g device code[0..code.len]
}
