# Earlier DRM scanout

The retired atomic KMS modeset and page-flip implementation is in
`bf5e724fedf97dd28645eec507165df37f097a51:sv/display_drm.c` in the original
Garden history. PR 190 removed the DRM backend. The current Mac path uses
a host WebGPU surface and a separate in-memory Display. Pi hardware scanout
remains open. [Removal](https://playbit.garden/historical/pr190.md) · [Graphics directions](../m7.md#11-after-m7)
