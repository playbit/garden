-- Both callers bind the packed outline as a linear RGBA8 texture named image.
-- Analytical two-axis coverage after Eric Lengyel, GPU-Centered Font Rendering
-- Directly from Glyph Outlines (JCGT 2017) and the Slug reference shader.
-- The G preparer splits at extrema, so endpoint signs decide ray eligibility.
resource COVERAGE "std/outline/gpu.wgsl" = v1 "5ef2b0971c39e5b4e27df1e1034511f84405f41fbb58c9e1aadadec3922c8575" 7587

fn module g ref wgpu.Gpu, device wgpu.Device, stages str -> wgpu.ShaderModule = {
  var code = buffer byte
  for c in COVERAGE { push code c }
  for c in stages { push code c }
  wgpu.device.createshadermodule g device code[0..code.len]
}
