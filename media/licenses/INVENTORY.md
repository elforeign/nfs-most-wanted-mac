# Setup third-party license inventory

Paths start at Setup.app’s `Contents/Resources`. A path after `!` is inside
the archive named before it. Python wheels installed into Setup retain their
distribution metadata and license files in `python/lib/python3.12/site-packages`.
The pinned downloads are recorded in `deps.lock.json`.

| Component | Version or contents | License | License text or notice in Setup |
| --- | --- | --- | --- |
| `ffmpeg` | 7.1.1 | LGPL-2.1-or-later with retained ISC, MIT, IJG and zlib terms for individual sources | `source.tar.gz!media/licenses/LGPL-2.1.txt`, `source.tar.gz!media/licenses/FFmpeg-notices.txt`, `third_party/dl/ffmpeg-7.1.1.tar.xz!ffmpeg-7.1.1/COPYING.LGPLv2.1` |
| `cpython` | 3.12.15+20261013 | Python-2.0 and CNRI-Python, plus incorporated software terms | `python/lib/python3.12/LICENSE.txt`, `source.tar.gz!media/licenses/Python-notices.txt` |
| `cpython-embedded-libraries` | OpenSSL 3.5.9, Expat 2.9.0, libffi 3.8.0, mpdecimal 4.0.0, SQLite 3.53.1, libuuid, XZ Utils liblzma 5.8.4, bzip2 1.0.8, HACL* SHA-3, Unicode 15.0 data | Apache-2.0, MIT, MIT, BSD-2-Clause, public domain, BSD-3-Clause, 0BSD, bzip2, MIT, Unicode-DFS-2016, respectively | `source.tar.gz!media/licenses/Python-notices.txt`, BZIP2 section of `python/lib/python3.12/site-packages/pillow-11.3.0.dist-info/licenses/LICENSE` |
| `tcl-tk` | Tcl and Tk 9.0.4 with Thread 3.0.6 and [incr Tcl] 4.3.8 | Tcl/Tk terms and [incr Tcl] terms | `source.tar.gz!media/licenses/Python-notices.txt` |
| `pip` | 26.2.1 | MIT | `python/lib/python3.12/site-packages/pip-26.2.1.dist-info/licenses/LICENSE.txt` |
| `ensurepip-pip` | 25.0.1 | MIT | `python/lib/python3.12/ensurepip/_bundled/pip-25.0.1-py3-none-any.whl!pip-25.0.1.dist-info/LICENSE.txt` |
| `pip-vendored` | CacheControl, distro, msgpack and requests; certifi CA bundle; distlib; idna and Pygments; packaging; platformdirs, pyproject-hooks, resolvelib, rich, pkg_resources from setuptools, tomli, tomli-w, truststore and urllib3; typing-extensions (ensurepip wheel only) | Apache-2.0; MPL-2.0; Python-2.0; BSD-3-Clause; Apache-2.0 OR BSD-2-Clause; MIT; PSF-2.0, respectively | Per-module files listed in pip’s METADATA, for example `python/lib/python3.12/site-packages/pip-26.2.1.dist-info/licenses/src/pip/_vendor/packaging/LICENSE`; `source.tar.gz!media/licenses/Typing-extensions.txt` |
| `capstone` | 5.0.9 | BSD-3-Clause with University of Illinois/NCSA terms for LLVM-derived code | `python/lib/python3.12/site-packages/capstone-5.0.9.dist-info/LICENSE.TXT`, `source.tar.gz!media/licenses/Capstone-LLVM.txt` |
| `numpy` | 2.0.2 | BSD-3-Clause with retained terms for incorporated code | `python/lib/python3.12/site-packages/numpy-2.0.2.dist-info/LICENSE.txt`, `source.tar.gz!media/licenses/NumPy-notices.txt` |
| `numpy-embedded-libraries` | OpenBLAS with LAPACK, Dragon4, libdivide, libgcc and libgfortran, libquadmath | BSD-3-Clause and BSD-3-Clause-Attribution, MIT, Zlib, GPL-3.0-with-GCC-exception, LGPL-2.1-or-later, respectively | `python/lib/python3.12/site-packages/numpy-2.0.2.dist-info/LICENSE.txt`, `source.tar.gz!media/licenses/NumPy-notices.txt` |
| `pillow` | 11.3.0 | MIT-CMU | `python/lib/python3.12/site-packages/pillow-11.3.0.dist-info/licenses/LICENSE` |
| `pillow-embedded-libraries` | libavif with AV1 and libyuv code; Brotli; FreeType; HarfBuzz and Little CMS; libjpeg-turbo; libpng; libtiff; libwebp and SharpYUV; liblzma 5.8.1; OpenJPEG; XCB and Xau; zlib-ng; Aileron Regular subset | BSD-2-Clause with bundled BSD and Apache terms; MIT; FreeType License; MIT; IJG, BSD-3-Clause and Zlib; Libpng-2.0; libtiff; BSD-3-Clause; 0BSD; BSD-2-Clause; MIT; Zlib; CC0-1.0, respectively | `python/lib/python3.12/site-packages/pillow-11.3.0.dist-info/licenses/LICENSE`, `source.tar.gz!media/licenses/Pillow-notices.txt`, liblzma section of `source.tar.gz!media/licenses/Python-notices.txt` |
| `xenosrecomp` | Shader translator sources | MIT | `source.tar.gz!tools_snapshot/xenosrecomp/LICENSE.md` |
| `rtptool` | Adapted RTPatch decoder | MIT | `source.tar.gz!NOTICE` |
| `nfs-most-wanted-mac` | Adapted Discord status and update check | MIT | `source.tar.gz!NOTICE` |
| `lzma-sdk` | Igor Pavlov’s decoder in distributions that enable the disc-image reader | Public domain | `source.tar.gz!NOTICE` |

The FFmpeg prebuilt set contains **avcodec, avdevice, avfilter, avformat,
avutil, swresample and swscale**. The effective release configuration, including
components selected by dependencies, enables the following.

- Decoders — AC-3, E-AC-3, TrueHD, MP3, PCM f32le and s16le, EA ADPCM (EA, R1, R2, R3, XAS), VC-1, VP6/VP6A/VP6F, WMA Pro, WMA v2, WMV3 and XMA1.
- Encoders — AC-3, E-AC-3, TrueHD, PCM s16le, PNG and raw video.
- Demuxers — AC-3, ASF, EA, E-AC-3, S/PDIF and WAV.
- Muxers — AC-3, ADTS, E-AC-3, image2, LATM, MPEG-TS, null, raw video, S/PDIF and WAV.
- Parsers — AC-3, MLP and VC-1. Bitstream filters — aac_adtstoasc, h264_mp4toannexb, hevc_mp4toannexb and vvc_mp4toannexb.
- Filters — aformat, anull, aresample, atrim, crop, format, hflip, null, pan, rotate, scale, transpose, trim and vflip.
- Protocols — file and pipe. The source recipe also builds ffmpeg and ffprobe. Setup’s prebuilt payload includes archives and headers.

The unchanged FFmpeg source archive carries the upstream LICENSE.md and
COPYING files for both the enabled components and the remaining source tree.

Setup links to Apple system libraries and frameworks, including the system zlib.
The three prebuilt host archives, Setup executable and payload metadata are
project material under `source.tar.gz!LICENSE`. The SADIE II notices in the
source payload cover a locally generated export. Setup carries the generator
and attribution, and the HRIR data comes from a local source.
