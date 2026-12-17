#!/bin/zsh
set -eu
source "${0:A:h}/core.sh"
source scripts/devices.sh
build_mp3_encoder "$out/lame"
optional=()
if [[ -f Tests/RemovalTests.swift ]]; then optional=(-D REMOVAL Tests/{RemovalTests,OptionsTests,ArtTests,ImportCoversTests,LayoutTests,GroupingTests}.swift); fi
"${compiler[@]}" "${catalog_sources[@]}" Sources/{FLACOptions,Import,AlbumGrouping,ArtworkAudit,CoverMatching,CoverSearch,Repair}.swift Tests/{Run,Fixture,FLACImportTests}.swift "${optional[@]}" -o "$out/Run"
if [[ ${1:-run} != build ]]; then "$out/Run" -appLanguage ru; fi
