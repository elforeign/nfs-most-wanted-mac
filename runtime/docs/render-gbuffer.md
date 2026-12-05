# Scene side buffers

`NFS_GBUFFER=on` enables the world and car side buffer in a race. When unset in Most Wanted, it follows the [local ray-traced shadows default](rt_scene.md#most-wanted-local-light-shadows). Car lamp reflections in Most Wanted and ray-traced sun shadows in Carbon also enable the side buffer. The switch is read at renderer initialization. The MW lamp-pool pass reads the exported view-space normal when the scene sample has one, falling back to the existing depth normal at uncovered pixels.

The renderer queues observed side-buffer pipelines on its load-time shader
worker threads when the side buffer and `NFS_PSO_PREWARM` are enabled. It remembers
additional descriptor combinations encountered during play for the next load.

The primary colour and depth pass writes a packed surface record per sample. Both formats store an octahedral view-space geometric normal, a roughness class and two signed motion components. The normal comes from the current triangle’s reciprocal clip-W gradient. The 8-byte format also contains RGB8 diffuse texture colour, sampled from the diffuse texture when present and neutral white otherwise. The starting roughness class is neutral for each participating shader family. Class zero denotes an uncovered or unsupported sample. Motion is previous minus current in native screen pixels, quantized to a quarter pixel in the 8-byte format, with a reserved invalid value for unavailable history or displacements outside the representable range. Rigid car motion uses the matrices actually submitted by consecutive draws of the same part. Static scenery uses camera reprojection. MSAA consumers select a sample by depth. The integer records are retained per sample.

Shader-deformed scenery without a corresponding rigid-part history uses the invalid-motion value. Depth-writing surfaces outside the participating families invalidate the recorded sample so the lamp pool can use its depth normal there.

Most Wanted defaults to both side-buffer optimizations. Overrides take effect after restart.

- Compact packing stores four bytes per sample and preserves the geometric normal and receiver class. Motion uses whole pixels from −63 to 63 on each axis, with out-of-range motion marked unavailable. Compact captures report white albedo for a valid sample. Set `NFS_GBUFFER_COMPACT=off` or `=0` for the 8-byte format, including diffuse colour in diagnostic captures.
- The renderer stops attaching the side buffer to later full-view draws once the post hook has run the lamp pass. The side buffer remains available for reads through the rest of the frame. Set `NFS_GBUFFER_DETACH_AFTER_POST=off` or `=0` to keep attaching it to eligible draws after the pass.

The street-lamp ray mask uses the normal and class, plus motion for temporal reprojection. The full-resolution resolve uses the normal and class. Car lamp reflections use the forward car shader's material inputs. The lamp-pool passes use the side-buffer car tag to keep their diffuse overlay off those receivers. The headlight ray maps use the world and vehicle acceleration structures.
