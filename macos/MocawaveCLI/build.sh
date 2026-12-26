#!/bin/zsh
# Builds the `mocawave` command-line tool. No Xcode project needed: it compiles the shared contract
# (macos/Mocawave/AgentAPI.swift) with macos/MocawaveCLI/*.swift.
#
#   macos/MocawaveCLI/build.sh [output path]      # default: $TMPDIR/mocawave-cli/mocawave
#   SWIFTC_FLAGS="..." macos/MocawaveCLI/build.sh  # extra swiftc flags (e.g. a toolchain workaround)
set -euo pipefail
ROOT=${0:A:h:h}
OUT=${1:-${TMPDIR:-/tmp}/mocawave-cli/mocawave}
mkdir -p ${OUT:h}
swiftc -O -swift-version 5 -target $(uname -m)-apple-macos12.0 -module-name mocawave ${=SWIFTC_FLAGS:-} \
  $ROOT/Mocawave/AgentAPI.swift $ROOT/MocawaveCLI/*.swift -o $OUT
echo $OUT
