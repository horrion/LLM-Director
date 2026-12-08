#!/bin/bash
# Selects the newest Xcode installed on the runner. The project uses the Xcode 27
# project format (project.xcproj), so builds fail on older Xcode versions.
set -euo pipefail
latest=$(ls -d /Applications/Xcode*.app 2>/dev/null | sort -V | tail -1)
if [[ -z "$latest" ]]; then echo "No Xcode found" >&2; exit 1; fi
sudo xcode-select -s "$latest/Contents/Developer"
xcodebuild -version
major=$(xcodebuild -version | awk 'NR==1{split($2,v,"."); print v[1]}')
if (( major < 27 )); then
  echo "::error::This project needs Xcode 27 or newer; the runner's newest is $(xcodebuild -version | head -1)." >&2
  exit 1
fi
