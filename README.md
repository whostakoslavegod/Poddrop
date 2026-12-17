# Poddrop

Drag music from Finder to your iPod, remove whole folders and fix missing artwork. Poddrop works with Apple's stock firmware and runs on macOS in English and Russian.

## Downloads

**Poddrop 2.0** is the current download for macOS 14 Sonoma or later. It supports compatible iPod classic libraries and read-only browsing on iPod touch.

**[Download for Apple silicon](https://github.com/whostakoslavegod/Poddrop/raw/refs/heads/main/docs/downloads/Poddrop-2.0-Apple-Silicon-macOS.zip)** / **[Download for Intel Mac](https://github.com/whostakoslavegod/Poddrop/raw/refs/heads/main/docs/downloads/Poddrop-2.0-Intel-macOS.zip)** / [Source code](Sources) / [Build instructions](#build-and-test) / [SHA-256](docs/downloads/SHA256SUMS.txt)

**Poddrop 2.2** is available [as source code](#build-and-test). The new device profiles, Last.fm and the Legacy preview described below are part of 2.2. Packaged downloads are pending.

![Albums on an iPod Classic with cover art, song counts and album sizes](docs/assets/albums.png)

<details>
  <summary>More screenshots from 2.0 – Folders, Artists, All Songs, Artwork, Cover Flow and Settings</summary>

### Browsing an iPod Classic

This iPod Classic holds 11,131 songs. Browse by folder or artist, search across all songs, or check the artwork stored on the player.

| Folders | Artists |
| --- | --- |
| [![Folders with song counts and sizes](docs/assets/folders.png)](docs/assets/folders.png) | [![Artists with album and song counts](docs/assets/artists.png)](docs/assets/artists.png) |
| **All Songs** | **Artwork** |
| [![All Songs with artwork, duration and file size](docs/assets/tracks.png)](docs/assets/tracks.png) | [![Artwork check with no issues found](docs/assets/artwork.png)](docs/assets/artwork.png) |

### Cover Flow optimization

![Cover Flow reports 999 consecutive thumbnail pairs out of 1,022 and recommends no changes](docs/assets/cover-flow.png)

### Import settings

<img src="docs/assets/settings.png" alt="FLAC conversion, language and backup settings" width="508">

</details>

## What's new in 2.2

- **Last.fm scrobbling.** Review your plays before sending them or export a listening log offline.
- **Older Macs.** Poddrop Legacy Preview 3 brings the same iPod library code and Last.fm tools to Intel Macs starting with Mojave.
- **More iPods.** Both editions now handle older iPod libraries, including iPod video, mini, nano and shuffle. See [device support](#device-support) for test coverage.
- **A cleaner sidebar.** Last.fm has its own tab. The controls at the bottom now fit on one row.

## Install 2.0 on your Mac

1. Open **Apple menu › About This Mac**. If the **Chip** field shows an Apple M-series chip, download the Apple silicon ZIP. If the **Processor** field lists Intel, download the Intel ZIP.
2. Quit any previous version with ⌘Q. Double-click the ZIP in Finder and drag **Poddrop.app** into **Applications**. No separate audio tools are needed to run it.
3. Open Poddrop. These builds are signed locally and have not been notarized by Apple. If macOS cannot verify the developer, confirm the source and verify the checksum before proceeding. Only for a copy you trust, use **System Settings › Privacy & Security › Open Anyway** after the first launch attempt. [Apple’s guide to opening downloaded apps](https://support.apple.com/en-us/102445)
4. Choose **Try without an iPod** to explore the demo, or connect the player by USB. If prompted, allow access to removable volumes.

To verify a ZIP in Downloads, run the matching command and compare the output to the [published hashes](docs/downloads/SHA256SUMS.txt).

```sh
shasum -a 256 ~/Downloads/Poddrop-2.0-Apple-Silicon-macOS.zip
shasum -a 256 ~/Downloads/Poddrop-2.0-Intel-macOS.zip
```

## Device support

The table covers Poddrop 2.2.

**Back up your iPod before testing.** Poddrop uses an existing library. It can open a player read-only if it can't verify the format or device information. Let Finder finish syncing and turn off automatic music sync before editing. Eject the iPod after changes finish.

| iPod | What works | Testing |
| --- | --- | --- |
| classic | Browse, add and remove music on compatible mounted volumes | 6th gen tested on hardware |
| nano 1–4 | Browse, add and remove with a valid iTunesDB | 3rd gen tested on hardware. Other models need confirmation |
| nano 5–7 | Editing requires a matching iTunesCDB, SQLite library and checksum | 5th gen tested on hardware. 6th and 7th gen need confirmation |
| video 5 and 5.5 | Experimental import and removal | Simulated libraries |
| Original iPod 1–4, photo and mini | Experimental import and removal | Hardware testing needed |
| shuffle 1–4 | Experimental editing with both iTunesDB and iTunesSD. No VoiceOver generation | Simulated libraries |
| touch | USB browsing only. No library edits or scrobbling | 4th gen tested for browsing |

Hardware reports include earlier versions of Poddrop. For 2.2, import and removal passed on 18 simulated device profiles in both editions. The Intel builds ran through Rosetta on Apple silicon. A real Mac running Mojave and playback on the additional iPods still need testing. [Legacy test guide](Legacy/Testing.txt)

For iPod touch, unlock the player, confirm trust if asked and connect one touch at a time. Poddrop uses the system MobileDevice framework in a separate read-only process. Availability depends on macOS, the firmware and access to iTunesCDB or iTunesDB. Wi-Fi connections are unsupported.

## Using Poddrop

- **Add music.** Drop a folder or individual tracks from Finder. Poddrop stores folder organization on this Mac and uses artist and album tags for existing music.
- **Convert FLAC.** In Settings, choose AAC or MP3 at 128, 192, 256 or 320 kbps, or Apple Lossless. AAC defaults to 256 kbps and MP3 to 320 kbps. Apple Lossless uses 16-bit stereo at 44.1 or 48 kHz. Higher-resolution sources are converted to these settings. Choices affect future FLAC imports. The originals stay on your Mac.
- **Browse.** Search folders, artists, albums and songs. Filter by size and sort by name or size. Click a selection control, ⌘-click to add a row, Shift-click a range or press ⌘A.
- **Remove and undo.** Local audio backups are on by default. Press ⌘Z to undo a supported change. If you turn off audio backups, removals require confirmation and cannot be undone. Previous backups are kept.
- **Repair artwork.** Check for missing or damaged thumbnails. Use an existing picture, supply one from your Mac or enable exact online matching. Cover Flow optimization reorders thumbnails to reduce disk seeking. Review split albums before grouping them.

## Last.fm

Open **Last.fm** before syncing the iPod with another app. Review the titles and times, select the plays and click **Scrobble**. Poddrop filters duplicates and only submits plays from the last 14 days. Some players keep just the latest timestamp for repeated plays of a song. Use **Export** to save a `.scrobbler.log` file without signing in.

In 2.2, click **Connect** and approve access in your browser. **Remember on this Mac** keeps the session in macOS Keychain. Poddrop never asks for your Last.fm password. Disconnect to remove the saved session.

**Building your own copy?** This repository excludes the Last.fm API key and shared secret. [Register your own Last.fm API application](https://www.last.fm/api/account/create) and enter its key and shared secret in the Last.fm tab to enable scrobbling. Keep them out of source control.

## Privacy

Scrobbling sends selected listening history directly to Last.fm. Audio conversion runs locally. Poddrop reads thumbnails from the player. Online artwork lookup is enabled by default and can be turned off in Settings. It can send artist and album names to MusicBrainz and Deezer and fetch images from Cover Art Archive and Deezer. Track lists are compared locally. Mac-side backups and folder maps live under `~/Library/Application Support/Poddrop`.

## Build and test

Install Apple’s Command Line Tools for Xcode with Swift 6.1 or later. Clone the repository and open its directory.

```sh
git clone https://github.com/whostakoslavegod/Poddrop.git
cd Poddrop
```

The [app sources](Sources), [Legacy app](Legacy), [tests](Tests), [build scripts](scripts), [localized resources](Resources) and [dependencies](Vendor) are included. The build verifies the bundled LAME source archive before compilation. The main app downloads a pinned release of Sparkle and verifies its checksum.

Run the command for your target Mac.

```sh
PODDROP_ARCH=arm64 zsh scripts/classic.sh
PODDROP_ARCH=x86_64 zsh scripts/classic.sh
zsh scripts/legacy.sh build
```

Each build creates a locally signed app and ZIP in `dist/`. The integration tests use FFmpeg to generate a tagged FLAC fixture. FFmpeg is a test dependency only. Run these commands on a Mac with a desktop session.

```sh
zsh scripts/test.sh
zsh scripts/classic.sh devices
zsh scripts/classic.sh scrobbling
zsh scripts/legacy.sh test
zsh scripts/classic.sh preview
.build/ClassicPreview -appLanguage en
.build/ClassicNavigationTests -appLanguage en
.build/ClassicPreview -appLanguage ru
.build/ClassicNavigationTests -appLanguage ru
```

The tests use temporary libraries. The x86_64 integration tests were run through Rosetta on Apple silicon.

Got a suggestion? Message [@whostakoslavegod](https://t.me/whostakoslavegod) on Telegram.

## Credits

Poddrop includes a modified MinpodKit by moerdowo under the MIT license. MP3 conversion uses the [LAME project](https://lame.sourceforge.io/) as a separate executable. See the [MinpodKit license](Vendor/Minpod-LICENSE) and [LAME licensing and build instructions](Vendor/LAME/README.md).

See also the [hashab notices](Vendor/HashAB/NOTICE) and [Sparkle](https://github.com/sparkle-project/Sparkle).

Poddrop is an independent project. Apple, iPod, Mac and macOS are trademarks of Apple Inc.
