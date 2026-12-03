# Lyssna for iOS

Lyssna adds a lyrics stage to Spotify for iPhone and iPad. Open **Lyrics** from Now Playing or **Lyssna** from Spotify’s profile and settings pages.

- Follow word- or line-synced lyrics, tap to seek, and show translations, romanization, duet lines, backing vocals, and credits.
- Inter and Metropolis match the desktop fonts. Add a TTF or OTF from a direct HTTPS link under **Appearance › Type**, then choose it for lyrics or the interface. Imported fonts are stored on the device.
- The animator uses the desktop Lyssna, Legacy, and Bouncy presets. Tune scale, lift, glow, blur, and springs under **Animator presets**.
- Use the metronome in the lyrics stage to adjust timing for the current song while it plays.
- Switch between fullscreen, Cinema, a wide Now Playing sidebar, or floating captions. Tune artwork, typography, offsets, animation, and pinned credits. Pin Highlighter, Space Gravity, or Lyric pulse for quick access.
- Floating captions follow word timing and can show translations and romanization under the current line.
- Translate missing lines into the device language where Apple Translation is available. Lyric pulse follows lyric timestamps.
- Import TTML, XML, LRC, and Lyssna for Windows lyric JSON for one load, one session, or persistent use. Bulk load with manual track matching or transfer compatible preferences and saved lyrics with Lyssna for Desktop.
- Time lines, words, and syllables in TTML Creator. Edit cue boundaries, undo or redo edits, and resume timing from saved drafts. Open local audio for waveform and spectrogram views, review drafts, save for playback, or export TTML.
- Hide selected Home, Search, and Now Playing surfaces, including episode shelves, artist biographies, promos, and Spotify’s lyrics card. The track menu offers clean links, track details, queue, and audio routes.
- Set your device name under **Settings › Spotify Connect**. Enable **Share active AirPlay receiver** to include the receiver name and, with Local Network access, its model when available.

Spotify still handles playback, subscriptions, and account access.

Older Windows backups may identify songs by a hash of the track URI. Lyssna can link those entries to songs already in its library or Spotify’s current queue.

## Build

Requires Xcode with iOS and iOS Simulator SDKs. Run `make` to build the Simulator app and the arm64 device dylib. The deployment target is iOS 17. Native Liquid Glass is available from iOS 26.

```sh
make simulator
xcrun simctl install booted Build/LyssnaPreview.app
xcrun simctl launch booted org.lyssna.preview
```

Select one booted device or replace `booted` with a device ID if several are running. The preview uses original fixture lyrics and a playback clock. It supports iPhone, iPad, and an extra Cinema window when the Simulator supports multiple windows. The Spotify device IPA needs physical hardware. [Apple’s Simulator and device guide](https://developer.apple.com/documentation/Xcode/running-your-app-on-simulated-or-physical-devices)

Append `--play` to play the fixture. Use `--settings`, `--creator`, `--files`, `--track`, `--cinema`, `--floating`, or `--menu` to open a specific view.
Use `--timing`, `--loading`, or `--confirmation` to preview those states.
Use `--gravity` for floating words, `--snow` for seasonal snowfall, or `--time 57` to start near the last lyric.

Build a local package with Python 3.11 or later, Cyan, and your own decrypted Spotify IPA. Supported versions are **9.2.4 build 920402656** and **9.2.2 build 920202587**.

```sh
make ipa SPOTIFY_IPA="/path/to/Spotify.ipa"
```

The package is named `Lyssna-<version>-<spotify-version>.ipa`. Set `LYSSNA_IPA_OUTPUT` to send it to a different folder. The build replaces older Lyssna IPAs there after validating the new archive.

To update a prior Lyssna IPA for the same Spotify build, run `make ipa LYSSNA_BASE_IPA="/path/to/Lyssna.ipa"`.

Sign the IPA with your local sideloading setup. Lyssna keeps Spotify’s bundle identifier, uses its own installer version, and records the underlying Spotify version for compatibility. Install only where you are ready to replace the app with that identifier.

## Providers

Reorder the sources under **Lyssna settings › Sources**. Spotify lyrics become available when Spotify loads them. LRCLIB accepts song metadata and lrc.red requires an ISRC. Netease is opt-in and uses a third-party proxy. [LRCLIB API](https://lrclib.net/docs)

Lyssna and Spicy Lyrics use bundled publishable keys. You can override the Spicy Lyrics key under **Account and providers** with a publishable key that allows native requests. Lyssna sign-in and Creator submissions need a registered OAuth client with the `https://lyssna.org/connect/code` callback. Apple motion cover lookup needs the album UPC. [Spicy Lyrics keys](https://developers.spicylyrics.org/docs/keys)
