# Poddrop

[Website and installation guide](https://whostakoslavegod.github.io/Poddrop/)

Move music from Finder to an iPod Classic, browse your library and repair Cover Flow artwork on macOS. Poddrop can also browse an iPod touch connected over USB.

**[Download for Apple silicon](docs/downloads/Poddrop-2.0-Apple-Silicon-macOS.zip?raw=1)** · **[Download for Intel Mac](docs/downloads/Poddrop-2.0-Intel-macOS.zip?raw=1)** · [SHA-256 checksums](docs/downloads/SHA256SUMS.txt)

Version 2.0 supports macOS 14 Sonoma or later. The app includes English and Russian. Switch languages in **Settings** (⌘,).

![Albums on an iPod Classic in Poddrop’s demo library](docs/assets/albums.png)

## Install on your Mac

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

| Player | What you can do |
| --- | --- |
| iPod Classic on Apple firmware | Browse and edit a supported hash58 library on a mounted drive. Poddrop checks the existing database and device ID before writing. |
| iPod touch | Browse a compatible library over a trusted USB connection. Tested on the fourth generation. Use [Finder for syncing](https://support.apple.com/en-us/102471) and press ⌘R after sync. |
| Other iPods | Model recognition alone does not guarantee editing support. Check the read-only notice before making changes. |

The Classic needs an existing `iPod_Control/iTunes/iTunesDB` database. Let Finder finish syncing, then turn off automatic music sync before making changes. Keep an independent backup of your music. Wait for writes to finish and eject before unplugging.

For iPod touch, unlock the player, confirm trust if asked and connect one touch at a time. Poddrop uses the system MobileDevice framework in a separate read-only process. Availability depends on macOS, the firmware and access to iTunesCDB or iTunesDB. Wi-Fi connections are unsupported.

## Using Poddrop

- **Add music.** Drop a folder or individual tracks from Finder. Poddrop stores folder organization on this Mac and uses artist and album tags for existing music.
- **Convert FLAC.** In Settings, choose AAC or MP3 at 128, 192, 256 or 320 kbps, or Apple Lossless. AAC defaults to 256 kbps and MP3 to 320 kbps. Apple Lossless uses 16-bit stereo at 44.1 or 48 kHz. Higher-resolution sources are converted to these settings. Choices affect future FLAC imports. The originals stay on your Mac.
- **Browse.** Search folders, artists, albums and songs. Filter by size and sort by name or size. Click a selection control, ⌘-click to add a row, Shift-click a range or press ⌘A.
- **Remove and undo.** Local audio backups are on by default. Press ⌘Z to undo a supported change. If you turn off audio backups, removals require confirmation and cannot be undone. Previous backups are kept.
- **Repair artwork.** Check for missing or damaged thumbnails. Use an existing picture, supply one from your Mac or enable exact online matching. Cover Flow optimization reorders thumbnails to reduce disk seeking. Review split albums before grouping them.

![FLAC conversion and backup settings](docs/assets/settings.png)

## Privacy

Audio conversion runs locally. Poddrop reads thumbnails from the player. Online artwork lookup is enabled by default and can be turned off in Settings. It can send artist and album names to MusicBrainz and Deezer and fetch images from Cover Art Archive and Deezer. Track lists are compared locally. Mac-side backups and folder maps live under `~/Library/Application Support/Poddrop`.

## Build and test

Install Apple’s Command Line Tools for Xcode with a Swift 6.1 or newer compiler. In the project directory, run the command for your target. The LAME source archive is included and verified before compilation.

```sh
PODDROP_ARCH=arm64 zsh scripts/classic.sh
PODDROP_ARCH=x86_64 zsh scripts/classic.sh
```

Each build creates a locally signed app and ZIP in `dist/`. The integration tests use FFmpeg to generate a tagged FLAC fixture. FFmpeg is a test dependency only. Run these commands on a Mac with a desktop session.

```sh
zsh scripts/test.sh
zsh scripts/classic.sh preview
.build/ClassicPreview -appLanguage en
.build/ClassicNavigationTests -appLanguage en
.build/ClassicPreview -appLanguage ru
.build/ClassicNavigationTests -appLanguage ru
```

The tests use temporary libraries. The x86_64 integration tests were run through Rosetta on Apple silicon. The screenshots use demo data.

## Credits

Poddrop includes a modified [MinpodKit](Vendor/MinpodKit) by moerdowo under the [MIT license](Vendor/Minpod-LICENSE). MP3 conversion uses the [LAME project](https://lame.sourceforge.io/) as a separate executable. See the [LAME source, license and build instructions](Vendor/LAME/README.md).

Poddrop is an independent project. Apple, iPod, Mac and macOS are trademarks of Apple Inc.
