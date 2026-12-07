<img width="140" src="images/icon.png" alt="Geosmin for iOS App Icon" align="left"/>

<div>
<h3>Geosmin for iOS</h3>
<p>An offline iOS music player and companion to <a href="https://github.com/superxor/Geosmin">Geosmin for macOS</a>, built for external USB-C DACs alongside high-resolution playback of DSD, DXD, stereo SACD ISO, and 32-bit PCM.</p>
<p>Named after <a href="https://en.wikipedia.org/wiki/Geosmin">geosmin</a>, the compound behind the smell of rain on soil.</p>
</div>

<br/><br/>

<div align="center">
<a href="https://superxor.github.io/Geosmin-iOS/"><img src="https://img.shields.io/badge/website-GitHub%20Pages-2f8cff?style=flat-square" alt="Website"/></a>
<a href="https://github.com/superxor/Geosmin-iOS/"><img src="https://img.shields.io/badge/platform-iOS%2018+-blue.svg?label=Platform&style=flat-square&logo=apple" alt="Platform"/></a>
<a href="https://github.com/superxor/Geosmin"><img src="https://img.shields.io/badge/companion-Geosmin%20for%20macOS-9e9e9e?style=flat-square" alt="Geosmin for macOS"/></a>

<br/>
<br/>

<img src="images/dac-playback.png" width="320" alt="Geosmin for iOS playing a 24-bit / 192 kHz FLAC through a Kiwi Ears Allegro Mini USB-C DAC"/><br/>
<sub>Playing a 24-bit / 192 kHz FLAC via a Kiwi Ears Allegro Mini USB-C DAC.</sub>

</div>

---

> Source code and builds will be published here once the iOS app settles down. See the [project page](https://superxor.github.io/Geosmin-iOS/) for more screenshots and hardware details.

## External USB-C DAC support

Plug in a USB-C DAC (portable dongle or desktop DAC) and Geosmin detects it, negotiates the file's sample rate with iOS, and streams 32-bit integer PCM straight to RemoteIO up to **32-bit / 768 kHz PCM** when the attached DAC opens that rate.

- **DAC Capabilities view**: Probes the attached DAC across PCM (96, 192, 384, and 32-bit 768 kHz) and DSD carrier rates (DSD64 through DSD512) and marks only the rates the hardware actually opens.
- **Hardware rate gating**: Refuses files whose required rate the connected DAC cannot open (such as DSD256 on a 384 kHz dongle) and shows a clear message naming the unsupported format.
- **Tested hardware**: Kiwi Ears Allegro Mini (portable USB-C dongle) and Topping DX5 II (desktop USB DAC).

## Speaker & mobile playback

When no DAC is attached, Geosmin still plays the exact same library — including **DSD**, **DXD (WavPack)**, and **stereo SACD ISO** — by decoding and resampling cleanly to 48 kHz PCM for the iPhone speaker, wired headphones, or Bluetooth.

## Features

- **High-resolution formats**: FLAC, ALAC / M4A, WAV, AIFF, CAF, MP3, WavPack DXD (`.wv` / `.wvc`), DSD (`.dsf`, `.dff`), and stereo SACD ISO (`.iso`, both raw DSD and DST-compressed).
- **Gapless playback**: Sample-accurate gapless transitions on both the iPhone speaker and USB-C DACs, keeping continuous resampler state across same-rate speaker tracks and contiguous CUE tracks.
- **CUE sheets**: Splits single-file and multi-file album images into individual tracks from `INDEX` timestamps while hiding the backing audio image from the library.
- **Offline library & browsing**: Files import into `Files → On My iPhone → Geosmin → Library` with local metadata and artwork caching. Browse from the swipe-out sidebar by Discover, Tracks, Artists, Albums, Album Artists, Composers, Genres, Decades, and Years.
- **Search & duplicate hiding**: Instant search on every library view, plus an option to hide duplicate songs while keeping the highest-quality file.
- **Playlists & smart playlists**: Create regular playlists or rule-based smart playlists (filter by title, artist, album, album artist, genre, composer, format, or year with match-all or match-any logic).
- **Internet radio**: Streams HTTP/HTTPS radio stations, pre-populated with popular stations from Radio Browser, plus custom station entry.
- **Track details & management**: Inspect full tags, format, sample rate, bit depth, duration, and file/CUE paths from any track's `•••` menu, or remove copied tracks from the library.
- **Album art & lock screen**: Reads embedded artwork (FLAC, DSF, MP3, M4A), local sidecar images, and Cover Art Archive covers with on-device caching, plus Lock Screen and Control Center controls.

## Supported formats

| Format | Extensions | Notes |
| --- | --- | --- |
| FLAC | `.flac` | Lossless PCM up to 32-bit / 768 kHz on supported DACs |
| WavPack / DXD | `.wv` `.wvc` | Lossless PCM (including 32-bit / 384 kHz DXD) and WavPack DSD |
| DSD | `.dsf` `.dff` | DSD64 through DSD512 (gated by attached DAC support; converted to PCM on speaker) |
| SACD ISO | `.iso` | Stereo area (raw DSD and DST-compressed) |
| ALAC / AAC | `.m4a` `.alac` `.aac` | Lossless / lossy |
| WAV / AIFF / CAF | `.wav` `.aif` `.aiff` `.caf` | Uncompressed PCM |
| MP3 | `.mp3` | Lossy |
| CUE sheets | `.cue` | Splits album images into gapless tracks |

## Companion app

Looking for macOS with Core Audio exclusive hog mode and native DoP? See [Geosmin for macOS](https://github.com/superxor/Geosmin).
