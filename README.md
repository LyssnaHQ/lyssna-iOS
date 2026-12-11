<div align="center">

<img src="Assets/LyssnaIcon.png" width="108" height="108" alt="Lyssna app icon">

# Lyssna for iOS

**Word-synced lyrics, a TTML editor, and a quieter Now Playing for Spotify.**

For iPhone and iPad · iOS 17 and later

[Explore features](#features) · [Run the Simulator preview](#simulator-preview) · [Build an IPA](#iphone-and-ipad) · [Report an issue](https://github.com/LyssnaHQ/lyssna-iOS/issues)

<img src="Docs/Screenshots/iphone-lyrics.webp" width="220" alt="Lyssna’s fullscreen lyrics on iPhone, with timed words and contributor credits">
&nbsp;
<img src="Docs/Screenshots/ipad-gravity.webp" width="358" alt="Space Gravity on iPad, with floating lyrics beside artwork and playback controls">

*Simulator previews featuring Afterlight by June Current, a demo track.*

</div>

## Features

- **Follow every word.** Read word- and line-synced lyrics in Now Playing, fullscreen, Cinema, the iPad sidebar, or floating captions. Tap a line to seek. Read translations, romanization, and credits alongside duets and backing vocals.
- **Make the stage yours.** Pin effects, animator presets, and font or word-filter controls. Show translations and romanization inline or in place of the original lyrics. Tune artwork, motion, typography, and per-song timing. Supported tracks can show Spotify Canvas or Apple Music motion covers.
- **Create and review a sync.** Time lines, words, and syllables in TTML Creator. Use a local audio file or record app audio where ReplayKit permits it. Review with a waveform or spectrogram, save drafts, and export TTML. Signed-in contributors can submit syncs and follow feedback from their Lyssna account.
- **Bring your own lyrics.** Import TTML, XML, LRC, and compatible Lyssna for Windows JSON. Keep a file for one load, one session, or future playback. Bulk import files and transfer compatible settings and saved lyrics from desktop builds.
- **Clear the clutter.** Hide selected promos, episode shelves, and Now Playing cards. Copy clean links, track IDs, or embed code from Spotify share sheets. Customize your Spotify Connect device name or add its picker to the lyrics stage.
- **Read Wrapped recaps.** Open a Lyssna Wrapped JSON file to view stories, tracks, artist cards, and quizzes in Settings.

Open **Lyrics** from Now Playing. Open **Lyssna** from Spotify’s profile or settings pages to manage effects, sources, and declutter options. Spotify handles playback, accounts, and subscriptions.

## Build on a Mac

Use Xcode with the iOS 26 SDK or newer. The deployment target is iOS 17. Lyssna uses native Liquid Glass on iOS 26 and later, with a material fallback on earlier versions.

Install the Rust stable toolchain with rustup for the shared romanization engine. Add the target for your build with `rustup target add aarch64-apple-ios` for device, `rustup target add aarch64-apple-ios-sim` for Apple silicon Simulator, or `rustup target add x86_64-apple-ios` for Intel Simulator.

The first build downloads checksum-pinned LAME, libogg, and libvorbis source archives for Creator audio export. The build links them into the replaceable `LyssnaAudioCodecs.dylib` and includes their license notices in the app.

### Simulator preview

Boot an iPhone or iPad Simulator in Xcode, then run:

```sh
make simulator
xcrun simctl install booted Build/LyssnaPreview.app
xcrun simctl launch booted org.lyssna.preview
```

The preview uses demo lyrics and a simulated playback clock. Pass `--play`, `--gravity`, `--snow`, or `--time 57` to explore the stage. Pass `--creator`, `--settings`, `--files`, or `--cinema` to open a specific view. Use the device ID in place of `booted` when more than one Simulator is running. [Apple’s Simulator guide](https://developer.apple.com/documentation/Xcode/running-your-app-on-simulated-or-physical-devices)

### iPhone and iPad

Build with Python 3.11 or later, Cyan, and your own decrypted Spotify IPA. Supported Spotify builds are **9.2.4 (920402656)** and **9.2.2 (920202587)**.

```sh
make ipa SPOTIFY_IPA="/path/to/Spotify.ipa"
```

The build saves `Lyssna-<version>-<spotify-version>.ipa` in `Build/`. Set `LYSSNA_IPA_OUTPUT` to choose another folder. The build replaces older Lyssna IPAs in that folder after validating the new package.

To update a prior Lyssna IPA for the same Spotify build:

```sh
make ipa LYSSNA_BASE_IPA="/path/to/Lyssna.ipa"
```

Sign and install the resulting IPA with your sideloading setup. The IPA targets physical devices and keeps Spotify’s bundle identifier.

## Lyric sources

Automatic selection starts with Lyssna community lyrics. Apple Music word sync takes priority over Spicy Lyrics community syncs. When Lyssna’s Apple Music lookup gives no result, Spicy Lyrics can supply an Apple Music fallback. Unison supplies community syncs with curator credits. Reorder providers, compare eligible Lyssna and Apple Music versions, and choose whether to allow uncurated or model-timed lyrics under **Lyssna settings › Sources**.

Spotify lyrics become available when Spotify loads them. LRCLIB accepts song metadata, lrc.red looks up recordings by ISRC, and the opt-in Netease source uses a third-party proxy. [LRCLIB API](https://lrclib.net/docs)

Lyssna and Spicy Lyrics use bundled publishable keys. Set a different key under **Account and providers**. Lyssna sign-in and Creator submissions require a registered OAuth client with the `https://lyssna.org/connect/code` callback. [Spicy Lyrics key documentation](https://developers.spicylyrics.org/docs/keys)

## Credits

Lyssna for iOS adapts work from [Lyssna Lyrics](https://github.com/LyssnaHQ/lyssna-lyrics), [Lyssna iOS Legacy](https://github.com/LyssnaHQ/lyssna-iOS-legacy), and [Spicy Lyrics](https://github.com/iPixelGalaxy/spicy-lyrics). The spring solver comes from Fraktality’s [spr](https://github.com/Fraktality/spr). See the [bundled notices and licenses](Assets/LyssnaResources), including those for Inter and Metropolis.
