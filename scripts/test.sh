#!/bin/zsh
set -eu
source "${0:A:h}/core.sh"
build_mp3_encoder "$out/lame"
optional=()
if [[ -f Tests/RemovalTests.swift ]]; then optional=(-D REMOVAL Tests/{RemovalTests,OptionsTests,ArtTests,ImportCoversTests,LayoutTests,GroupingTests}.swift); fi
"${compiler[@]}" Sources/{Language,FLACOptions,Import,PlayCounts,Library,AlbumGrouping,CoverOrder,CoverLayout,LayoutTransaction,ArtworkTransaction,ArtworkAudit,CoverMatching,CoverSearch,Repair}.swift Tests/{Run,Fixture,FLACImportTests}.swift "${optional[@]}" -o "$out/Run"
if [[ ${1:-run} != build ]]; then "$out/Run" -appLanguage ru; fi
