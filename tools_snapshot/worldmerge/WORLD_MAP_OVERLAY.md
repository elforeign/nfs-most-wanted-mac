# Combined world-map overlay

Combined Setup generates a Carbon-format world-map texture pack from the
player's installed PC versions of Most Wanted and Carbon. It preserves every
Carbon texture entry and converts only the metadata of the Most Wanted
`TRACK_MAP` entry, leaving its compressed image bytes unchanged.

The output is installed under both existing runtime overlay paths,
`TRACKS/L5RA/TrackMaps.bin` and `TRACKS/L2RA/TrackMaps.bin`. The existing
Combined preparation cache includes the new converter source, both files and
their SHA-256 hashes. No original or generated game assets are part of this
change.

## Route selection (experimental)

The default world remains the existing coastal route. For isolated development
installs, set `NFS_COMBINED_ROUTE=old-bridge` in the environment of the Setup
process to exercise the existing Old Bridge world generator. Unset it or use
`coast` for the standard route. The two shifts form distinct preparation cache
keys. Do not switch a live career between layouts without a backup: the
physical coordinates of Rockport differ.

The alternate route is not a claim that the bridge joins, streaming, roadside
props, or dashboard camera have been fixed. Runtime testing in both directions
is required. The map texture overlay addresses a missing texture resource,
not all world-map coordinate or rendering defects.

## Tests

- Run `python3 tools_snapshot/worldmerge/test_worldmap_pack.py` using the
  Setup Python environment. These tests use synthetic data only.
- With supported local PC folders, run
  `python3 -I -B tools_snapshot/worldmerge/worldmap_pack.py --mw MW_ROOT --carbon CARBON_ROOT --out OUTPUT_ROOT`
  where the output is outside the input folders and checkout.
- The converter validates the translated record, preserves the existing
  texture records, checks resource offset alignment, and checks that decoding
  the finished pack yields exactly the expected entries.
- Reproduced a previously tested local overlay, byte-for-byte, with 128
  texture entries on the supplied PC inputs. A complete clean Setup build
  and bidirectional gameplay test remain pending.
