# LAME 3.100 for Poddrop

Poddrop uses the [LAME MP3 encoder](https://lame.sourceforge.io/) as a separate command-line program. The encoder is the work of the LAME developers. Poddrop calls the program to convert PCM audio to MP3. The application does not link to libmp3lame.

The archive `lame-3.100.tar.gz` contains the complete, unmodified [upstream source release](https://sourceforge.net/projects/lame/files/lame/3.100/lame-3.100.tar.gz/download). The original license text is in `COPYING` and the developers’ distribution notes are in `LICENSE`. Both files were copied from that archive. The encoder is distributed under the GNU Library General Public License, version 2 or later, without warranty.

The archive's SHA-256 digest matches the [Homebrew formula for 3.100](https://github.com/Homebrew/homebrew-core/blob/f68a7afb7c9ffc5fa5f16ab63fa3d03fc7c63843/Formula/l/lame.rb).

```text
ddfe36cab873794038ae2c1210557ad34857a4b6bdc515785d1da9e175b1da1e  lame-3.100.tar.gz
```

## Building the CLI

From the Poddrop source directory on macOS with Apple Command Line Tools installed, run either or both commands.

```sh
zsh scripts/lame.sh arm64
zsh scripts/lame.sh x86_64
```

The results are `.build/lame-arm64/lame` and `.build/lame-x86_64/lame`. The builds target macOS 14 and use the internal PCM file reader, static libmp3lame and system libraries. The optional decoder is disabled. Neither command installs software or downloads packages.

To rebuild directly from the archive without Poddrop, extract it in a fresh directory, choose the target architecture in `cpu`, and run the following in zsh.

```zsh
tar -xzf lame-3.100.tar.gz
cd lame-3.100
cpu=arm64  # or x86_64
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
build_cpu=$(uname -m)
export MACOSX_DEPLOYMENT_TARGET=14.0 CC=/usr/bin/clang
export CFLAGS="-target $cpu-apple-macosx14.0 -O2 -std=gnu11"
export LDFLAGS="-target $cpu-apple-macosx14.0"
./configure --build="${build_cpu/arm64/aarch64}-apple-darwin23" \
    --host="${cpu/arm64/aarch64}-apple-darwin23" \
    --disable-decoder --disable-shared --enable-static --disable-dynamic-frontends \
    --disable-dependency-tracking --disable-debug --disable-nasm --disable-gtktest \
    --disable-rpath --without-libiconv-prefix --with-fileio=lame
make -j4 -C libmp3lame
make -j4 -C frontend lame
xcrun otool -L frontend/lame
```

The standalone executable is `frontend/lame`. Source edits can be made in the extracted directory before running the build commands.
