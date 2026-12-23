#!/bin/bash
# Fetches ONNX Runtime from Microsoft's official NuGet package, then makes
# the Xcode project. Safe to run again.
set -euo pipefail
cd "$(dirname "$0")"

version=1.24.2
dest=Vendor/OnnxRuntime
url="${ORT_NUPKG_URL:-https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/$version/microsoft.ml.onnxruntime.$version.nupkg}"

command -v xcodegen >/dev/null || { echo "XcodeGen is missing. Run: brew install xcodegen"; exit 1; }

if [ ! -f "$dest/onnxruntime.xcframework/Info.plist" ]; then
  tmp=$(mktemp -d)
  echo "Downloading ONNX Runtime $version from nuget.org. It's large, but it's only once."
  curl -fL --progress-bar -o "$tmp/ort.nupkg" "$url"
  unzip -q -j "$tmp/ort.nupkg" 'runtimes/ios/native/onnxruntime.xcframework.zip' -d "$tmp"
  unzip -q "$tmp/onnxruntime.xcframework.zip" -d "$tmp/out"
  found=$(find "$tmp/out" -type d -name onnxruntime.xcframework | head -1)
  if [ -z "$found" ] || [ ! -d "$found/ios-arm64" ]; then
    echo "The package didn't contain an iOS build. Its contents:"
    find "$tmp/out" -maxdepth 3
    exit 1
  fi
  cp -R "$found" "$dest/"
  echo "Installed $dest/onnxruntime.xcframework"
fi

xcodegen generate
echo "Done. Next: open Belt.xcodeproj"
