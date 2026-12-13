# Changelog

## Unreleased

## [0.1.0] - 2026-12-13

The first version to download.

- Sweeps everything an Airspy HF+ hears, 9 kHz to 31 MHz and 60 to 260 MHz, in about two minutes, and shows what it finds on a map.
- Plays FM, narrow FM, AM, sideband and Morse code live, and cleans up voices with a noise filter.
- Records conversations whenever nobody listens live. Recordings are deleted after some days unless saved to the library.
- Reads RDS, Morse code, FT8, FT4, APRS, ACARS, SSTV, VOR, ILS and DCF77, and recognises navy transmitters on very long waves. The README says which of these were checked on the air.
- Receives pictures from the Meteor-M weather satellites. So far only checked with generated signals.
- Keeps one processor core busy while it receives a satellite, because an idle Mac can make noise on that frequency.
- Forgets signals that don't come back, with their replay loops, so the disk doesn't fill up.
- No longer lists a false second signal beside a transmission that just started or ended.
- Reconnects by itself when the receiver drops off USB for a moment.

Anyone who built the app from source before: it now has its final bundle id, so it starts with an empty library. The old recordings are in `~/Library/Containers/local.bandatlas/Data/Library/Application Support/BandAtlas`.

[0.1.0]: https://github.com/lgibelli/SDRSpy/releases/tag/v0.1.0
