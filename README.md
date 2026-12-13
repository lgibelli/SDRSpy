# Band Atlas

A Mac app that maps everything your Airspy HF+ can receive, and lets you listen to any of it with one click.

![The map of signals, the list below it and the player at the bottom, running the built-in demo](docs/screenshot.png)

*The screenshot shows the built-in demo. Its stations are made up.*

## What it does

- **Sweeps the whole range** of the receiver, 60 kHz to 31 MHz and 60 to 260 MHz, in about two minutes, then keeps looking for new signals.
- **Sorts what it finds** by kind: radio stations, ham radio, FT8 and digital, aircraft, satellites, beacons.
- **Names what it can.** FM stations show their own name and the song text they send (RDS). Morse is turned into text, and navigation beacons are named by the identifier they key.
- **Plays any signal live** when you click it, with a waterfall of its surroundings. FM, narrow FM, AM, USB, LSB and CW.
- **Keeps the last minute** of the signals it visits as M4A files, which you can replay as a loop or share.
- **Reads wireless thermometers** at 433.92 MHz: temperature, humidity and signal strength. The Airspy HF+ stops at 260 MHz, so this needs a converter in front of it.
- **Stays on your Mac.** It uses no network; the sandbox only lets it talk to USB.

Names come from the band plan for Europe (ITU Region 1), so they say what a frequency is normally used for. They don't prove who is transmitting.

## What it doesn't do yet

FT8 and aircraft text messages are found and can be heard, but not decoded. The thermometer reader has been checked with generated signals only, not with a real sensor and converter. DAB blocks are shown on the map but can't be played, because they are wider than this receiver can hear at once.

## Requirements

- A Mac with Apple silicon and macOS 27
- An Airspy HF+ with an antenna. Without one, choose Receiver > Open Demo.

Only one program can use the receiver at a time, so close other radio apps first.

## Build

You need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen generate
open BandAtlas.xcodeproj
```

Every push is tested and built by GitHub Actions. The app it produces is not notarised, so macOS will warn before opening it.

## Thermometers it understands

Sensors of the Nexus, Rubicson, Prologue, GT-WT-02, inFactory, LaCrosse TX141 (also sold by TFA) and Bresser 3CH types, which are sold under many other names. For anything else it shows the timing and the bits it received, which is what you need to work out a new format. The decoders were written for this app and compared with [rtl_433](https://github.com/merbanan/rtl_433), which is the better choice if you need more formats.

## How it is put together

| Folder | Contents |
| --- | --- |
| `App` | The SwiftUI interface and audio output |
| `Core` | Sweeping, signal detection, demodulation, RDS, Morse, thermometers, recording, band plan |
| `USB` | The USB functions libairspyhf needs, written on Apple's IOKit |
| `Vendor/airspyhf` | libairspyhf 1.6.8, built for Apple silicon, with its header and licence |
| `Tests` | Tests that run without a receiver |

## Licence

Band Atlas is under the [Apache License 2.0](LICENSE). It includes [libairspyhf](https://github.com/airspy/airspyhf), which is under the BSD 3-Clause License; see [THIRD-PARTY.txt](THIRD-PARTY.txt).

Band Atlas is not affiliated with Airspy. What you may listen to, record or share depends on the law where you are.
