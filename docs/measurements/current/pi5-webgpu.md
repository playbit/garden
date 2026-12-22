# Pi 5 Dawn replay, time to visible Home at 1280 × 720

On Pi OS, compact GLES took 3,447 ms and experimental compact Vulkan
3,568 ms, with identical pixels. The following frame took 200 and 203 ms
respectively. Full Vulkan took 102.4 s to visible Home. Full GLES timed
out at 120 s.

- [Dec 22, Pi 5 Dawn backends](../pi5-webgpu.md)

With the updated compact GLES painter and local Home gateway, a
17-frame Pi OS replay reached visible Home at 1,568 ms. The median
subsequent interval was 106.66 ms. On Garden the first display readback
arrived about 7.3 s after kernel start with the netconsole hold removed.

- [Dec 22, Home and window movement on GLES](../pi5-gles-home.md)
