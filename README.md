<img width="140" src="images/icon.png" alt="Geosmin for iOS App Icon" align="left"/>

<div>
<h3>Geosmin for iOS</h3>
<p>A standalone offline audiophile music player for iPhone, and a companion to <a href="https://github.com/superxor/Geosmin">Geosmin for macOS</a>. Play your library straight through the iPhone speaker, headphones, or Bluetooth — including DSD, DXD, stereo SACD ISO, and high-res PCM — with optional external USB-C DAC support when you plug one in.</p>
<p>Named after <a href="https://en.wikipedia.org/wiki/Geosmin">geosmin</a>, the compound behind the smell of rain on soil.</p>
</div>

<br/><br/>

<div align="center">
<a href="https://superxor.github.io/Geosmin-iOS/"><img src="https://img.shields.io/badge/website-GitHub%20Pages-2f8cff?style=flat-square" alt="Website"/></a>
<a href="https://github.com/superxor/Geosmin-iOS/"><img src="https://img.shields.io/badge/platform-iOS%2018+-blue.svg?label=Platform&style=flat-square&logo=apple" alt="Platform"/></a>
<a href="https://github.com/superxor/Geosmin"><img src="https://img.shields.io/badge/companion-Geosmin%20for%20macOS-9e9e9e?style=flat-square" alt="Geosmin for macOS"/></a>
<a href="https://github.com/superxor/Geosmin-iOS/blob/main/LICENSE"><img src="https://img.shields.io/badge/license-PolyForm%20Noncommercial%201.0.0-ffa726?style=flat-square" alt="License"/></a>

<br/>
<br/>

<img src="images/dac-playback.png" width="320" alt="Geosmin for iOS playing a 24-bit / 192 kHz FLAC through a Kiwi Ears Allegro Mini USB-C DAC"/><br/>
<sub>Playing a 24-bit / 192 kHz FLAC with an optional Kiwi Ears Allegro Mini USB-C DAC attached.</sub>

</div>

---

> **Not on the App Store yet**: I'm still waiting for Apple to confirm my developer account, so I can't publish the app there. The source is public in the meantime — build and run it on your own device with Xcode. See the [project page](https://superxor.github.io/Geosmin-iOS/) for more screenshots and hardware details.

## Standalone iPhone player

Geosmin works on its own with no extra hardware required. Import your music into the iPhone's local library and play through the **built-in speaker, wired headphones, or Bluetooth** — including formats iOS normally won't touch like **DSD** (`.dsf`, `.dff`), **DXD** (WavPack `.wv`), and **stereo SACD ISO** (raw DSD and DST), decoded on-device to 48 kHz PCM automatically.

## Optional external USB-C DAC support

When you want to step up to an external USB-C dongle or desktop DAC, just plug it in. Geosmin detects the DAC automatically, negotiates the file's native sample rate with iOS, and streams 32-bit integer PCM straight to RemoteIO up to **32-bit / 768 kHz PCM** when the DAC opens that rate. Unplug the DAC and it goes straight back to normal phone playback.

- **DAC Capabilities view**: Probes the attached DAC across PCM (96, 192, 384, and 32-bit 768 kHz) and DSD carrier rates (up to DSD256) and marks only the rates the hardware actually opens.
- **Hardware rate gating**: Refuses files whose required rate the connected DAC cannot open (such as DSD256 on a 384 kHz dongle) and shows a clear message naming the unsupported format.
- **Tested hardware**: Kiwi Ears Allegro Mini (portable USB-C dongle) and Topping DX5 II (desktop USB DAC).

Why DSD256 is the ceiling for DoP: DoP packs 16 DSD bits per 24-bit PCM sample, so DSD256 (11.2896 MHz) runs inside a 705.6 kHz PCM stream. DSD512 (22.5792 MHz) would require 1.4112 MHz PCM, which exceeds Core Audio's 768 kHz limit on both macOS and iOS.

## Features

- **High-resolution formats**: FLAC, ALAC / M4A, WAV, AIFF, CAF, MP3, WavPack DXD (`.wv` / `.wvc`), DSD (`.dsf`, `.dff`), and stereo SACD ISO (`.iso`, both raw DSD and DST-compressed).
- **Gapless playback**: Sample-accurate gapless transitions on both the iPhone speaker/headphones and USB-C DACs, keeping continuous resampler state across same-rate tracks and contiguous CUE sheets.
- **CUE sheets**: Splits single-file and multi-file album images into individual tracks from `INDEX` timestamps while hiding the backing audio image from the library.
- **Offline library & browsing**: Files import into `Files → On My iPhone → Geosmin → Library` with local metadata and artwork caching. Browse from the swipe-out sidebar by Discover, Tracks, Artists, Albums, Album Artists, Composers, Genres, Decades, and Years.
- **Search & duplicate hiding**: Instant search on every library view, plus an option to hide duplicate songs while keeping the highest-quality file.
- **Playlists & smart playlists**: Create regular playlists or rule-based smart playlists (filter by title, artist, album, album artist, genre, composer, format, or year with match-all or match-any logic).
- **Internet radio**: Streams HTTP/HTTPS radio stations, pre-populated with popular stations from Radio Browser, plus custom station entry.
- **Track details & management**: Inspect full tags, format, sample rate, bit depth, duration, and file/CUE paths from any track's `•••` menu, or remove copied tracks from the library.
- **Album art & lock screen**: Reads embedded artwork (FLAC, DSF, MP3, M4A), local sidecar images, and Cover Art Archive covers with on-device caching, plus Lock Screen and Control Center controls.

## Supported formats

| Format | Extensions | Speaker / headphones | Optional USB-C DAC |
| --- | --- | --- | --- |
| FLAC | `.flac` | 48 kHz PCM | 32-bit integer PCM at native rate up to 768 kHz |
| WavPack / DXD | `.wv` `.wvc` | 48 kHz PCM | Native PCM up to 32-bit / 768 kHz |
| DSD | `.dsf` `.dff` | Decoded to 48 kHz PCM | Carrier-verified up to DSD256 (705.6 kHz) |
| SACD ISO | `.iso` | Stereo area decoded to 48 kHz PCM | Stereo area (raw DSD and DST) |
| ALAC / AAC | `.m4a` `.alac` `.aac` | 48 kHz PCM | Native rate PCM |
| WAV / AIFF / CAF | `.wav` `.aif` `.aiff` `.caf` | 48 kHz PCM | Native rate PCM |
| MP3 | `.mp3` | 48 kHz PCM | Native rate PCM |
| CUE sheets | `.cue` | Gapless track splitting | Gapless track splitting |

## Build from source

Requires Xcode 16+ and iOS 18+. Open `Geosmin.xcodeproj`, set your Apple ID team under *Signing & Capabilities*, connect an iPhone, and run — the local `Audio` package (`GeosminAudio`) builds automatically with the project.

## Companion app

Looking for macOS with Core Audio exclusive hog mode and native DoP? See [Geosmin for macOS](https://github.com/superxor/Geosmin).

## Free for personal use

Geosmin for iOS is free for personal, noncommercial use, licensed under the [PolyForm Noncommercial License 1.0.0](LICENSE) — the same license as [Geosmin for macOS](https://github.com/superxor/Geosmin). The source is public to read, modify, and share; commercial use requires a separate license. There is no analytics collection, no telemetry, and no ads. Your music library stays on your iPhone.
