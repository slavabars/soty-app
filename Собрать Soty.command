#!/bin/bash
# Double-click in Finder to build Soty for macOS and iOS.
cd "$(dirname "$0")" || exit 1
exec ./scripts/build_apple.sh "$@"
