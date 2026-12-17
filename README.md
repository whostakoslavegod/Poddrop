# Poddrop

Drag music from Finder to your iPod, remove whole folders and fix missing artwork. Poddrop works with Apple's stock firmware and runs on macOS in English and Russian.

## Download Poddrop 2.2.2

| Mac | Download |
| --- | --- |
| Apple silicon, macOS 14 Sonoma or later | [Poddrop for Apple silicon](https://github.com/whostakoslavegod/Poddrop/releases/download/v2.2.2/Poddrop-2.2.2-Apple-Silicon-macOS.zip) |
| Intel, macOS 14 Sonoma or later | [Poddrop for Intel](https://github.com/whostakoslavegod/Poddrop/releases/download/v2.2.2/Poddrop-2.2.2-Intel-macOS.zip) |
| Intel, macOS 10.14 Mojave through 13 Ventura | [Poddrop Legacy Preview 4](https://github.com/whostakoslavegod/Poddrop/releases/download/v2.2.1/Poddrop-Legacy-2.2.1-preview4-Intel.zip) |

[Release notes](https://github.com/whostakoslavegod/Poddrop/releases/tag/v2.2.2) / [SHA-256 checksums](https://github.com/whostakoslavegod/Poddrop/releases/download/v2.2.2/SHA256SUMS.txt) / [Legacy checksums](https://github.com/whostakoslavegod/Poddrop/releases/download/v2.2.1/SHA256SUMS.txt) / [Device support](#device-support) / [Build from source](#build-and-test)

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

## What's new in 2.2.2

You can resize the window even when the “What’s new” banner is open. If Poddrop saved a window taller than your screen, it now fits the window to the available height when you reopen it.

## What's new in 2.2.1

After an import, Poddrop reads the library back from your iPod and opens **All Songs → Recently Added**. The newest songs appear at the top. Blue dates mark the tracks you just copied. If every file was skipped, you stay in the current view.

You can also choose **Recently Added** from the Sort menu in All Songs. Tracks without a date appear last. This works in both Poddrop and Poddrop Legacy.

## What's new in 2.2

- **Last.fm scrobbling.** Review your plays before sending them or export a listening log offline.
- **Older Macs.** Poddrop Legacy Preview 3 brings the same iPod library code and Last.fm tools to Intel Macs starting with Mojave.
- **More iPods.** Both editions now handle older iPod libraries, including iPod video, mini, nano and shuffle. See [device support](#device-support) for test coverage.
- **A cleaner sidebar.** Last.fm has its own tab. The controls at the bottom now fit on one row.

## Install on your Mac

1. Open **Apple menu › About This Mac**. Check the chip or processor and the macOS version, then pick one ZIP above.
2. Quit Poddrop, unzip the download and drag **Poddrop.app** or **Poddrop Legacy.app** to **Applications**. If you're upgrading from 2.0, replace the old app manually.
3. These builds are signed locally and have not been notarized by Apple. Check the [SHA-256 checksums](https://github.com/whostakoslavegod/Poddrop/releases/download/v2.2.2/SHA256SUMS.txt) or [Legacy checksums](https://github.com/whostakoslavegod/Poddrop/releases/download/v2.2.1/SHA256SUMS.txt) before opening. If macOS warns you, follow [Apple's instructions](https://support.apple.com/en-us/102445) only if you trust the download.
4. Try the demo without a player, or connect an iPod by USB. Legacy also has **Run Self-Check**, which works offline with a temporary library.

To check a download, run the matching command in Terminal and compare the result with the published checksum.

```sh
shasum -a 256 ~/Downloads/Poddrop-2.2.2-Apple-Silicon-macOS.zip
shasum -a 256 ~/Downloads/Poddrop-2.2.2-Intel-macOS.zip
shasum -a 256 ~/Downloads/Poddrop-Legacy-2.2.1-preview4-Intel.zip
```

## Device support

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

**Using a release ZIP?** Click **Connect** and approve access on Last.fm in your browser. Go back to Poddrop to finish. You don't need an API key. The consent screen may show the original name of the registered Last.fm application. **Remember on this Mac** keeps the session in macOS Keychain. Poddrop never asks for your Last.fm password. Disconnect to remove the saved session.

**Building your own copy?** This repository excludes the Last.fm API key and shared secret. [Register your own Last.fm API application](https://www.last.fm/api/account/create) and enter its key and shared secret in the Last.fm tab to enable scrobbling. Keep them out of source control.

To host your own signing service, follow the [service setup guide](ScrobbleService/README.md). Set `PODDROP_SCROBBLING_ENDPOINT` to your own HTTPS URL ending in `/v1/lastfm` before building. Leave it unset for direct connections with your own credentials.

## Privacy

The official builds use the [Poddrop service](https://poddrop-scrobbles.i-1e2c.chatgpt.site/) to sign requests to Last.fm. It processes your authorization token, session key and the plays you choose to send, including titles, artists, albums, times and durations. The service does not save your session or listening history. It uses short-lived counters to limit requests. If you enter your own API credentials, Poddrop connects directly to Last.fm. Offline log export works without an account.

Audio conversion runs locally. Poddrop reads thumbnails from the player. Online artwork lookup is enabled by default and can be turned off in Settings. It can send artist and album names to MusicBrainz and Deezer and fetch images from Cover Art Archive and Deezer. Track lists are compared locally. Mac-side backups and folder maps live under `~/Library/Application Support/Poddrop`.

## Build and test

The latest downloads are **2.2.2** for macOS 14 and later and **2.2.1 Preview 4** for Legacy. The app code in the repository and GitHub’s automatic source archives is still **2.2**. Source updates are planned roughly every third release.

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
