# SADIE II D2 KEMAR subset

Copyright 2018, University of York. The AudioLab, Department of Electronic
Engineering, University of York recorded and developed SADIE II. Gavin Cyril
Kearney and AudioLab are credited as creators, and Callum Armstrong and Lewis
Thresh as data collectors. This derived subset uses the anechoic HRIRs measured
at 1.2 m for D2 KEMAR. It is distributed under the Apache License, Version 2.0.
Keep this notice and the accompanying full Apache 2.0 license with the subset.
[Dataset and attribution](https://zenodo.org/records/10886409) ·
[Apache License, Version 2.0](https://www.apache.org/licenses/LICENSE-2.0)

The input is SADIE II Database release **2-1** (DOI `10.5281/zenodo.10886409`),
`D2_HRIR_SOFA/D2_48K_24bit_256tap_FIR_SOFA.sofa` from `D2_HRIR_SOFA.zip`.
The archive MD5 is `f555491d1b6b1a108bb4d26b63ad84a4`. The SOFA SHA-256
is `bb4f3d4126e686f438c4dcd8c11541e62393c0d90db1da6f17d1dd13d01c8ef7`.

Generate the subset locally with Python and NumPy from the checkout root.

```sh
python3 -I runtime/g4_sadie.py PATH_TO_D2_SOFA .metal-cache/sadie-d2
```

The generator retains 794 measurements, at 5° azimuth spacing on the 11
15° latitude rings and one measurement at each pole. It converts SOFA's
left-positive azimuth to game right-positive azimuth and triangulates the unit
sphere with 1,584 faces. It preserves SOFA receiver order (left, right).
The source and packaged HRIRs both use 48 kHz. SOFA's explicit delay is zero.
The generator subtracts 32 samples of common acquisition delay, estimates
fractional arrivals using a 4.5 kHz low-pass and parabolic peak fit, then advances
each original full-band FIR to align the arrivals at tap 48. It keeps the first
224 aligned taps, including the measured late tail, and stores taps and per-ear
delays as float32. The retained windows start 50.47 to 84.82 samples into the
source responses. The stored delays span 18.47 to 52.82 samples, leaving enough
causal history for the replay's fractional delay. The stored audio has no added
EQ or per-direction gain.
The reference subset SHA-256 is
`fca31718cf27417fa56832bc95fa694b025af1d12d03c00d1564bf7a20ad443d`.
