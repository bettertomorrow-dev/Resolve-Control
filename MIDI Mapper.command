#!/bin/zsh
set -eu
if [[ "${1:-}" == "--self-test" && -n "${2:-}" ]]; then
  set -- "$1" "${2:A}"
fi
cd -- "${0:A:h}"
app="$PWD/.scratch/MIDI Mapper.app"
exe="$app/Contents/MacOS/ResolveControl"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
rm -f -- "$app/Contents/MacOS/MIDIMapper"
if [[ ! -x "$exe" || MIDIMapper.swift -nt "$exe" || MappingEditor.swift -nt "$exe" || MappingBridge.swift -nt "$exe" || "$0" -nt "$exe" ]]; then
  /usr/bin/swiftc -swift-version 5 MIDIMapper.swift MappingEditor.swift MappingBridge.swift -o "$exe"
fi
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>ResolveControl</string>
<key>CFBundleIdentifier</key><string>io.github.bettertomorrow-dev.resolve-control</string>
<key>CFBundleName</key><string>Resolve Control</string>
<key>CFBundleDisplayName</key><string>Resolve Control</string>
<key>CFBundleIconFile</key><string>ResolveControl.icns</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
if revision=$(git rev-parse --verify HEAD 2>/dev/null); then
  /usr/bin/plutil -insert ResolveControlRevision -string "$revision" "$app/Contents/Info.plist"
fi
cp resources/ResolveControl.icns "$app/Contents/Resources/ResolveControl.icns"
if ! /usr/bin/codesign --verify "$app" 2>/dev/null; then
  /usr/bin/codesign --force --sign - "$app"
fi
if [[ "${1:-}" == "--self-test" ]]; then
  "$exe" "$@"
else
  override=false
  for argument in "$@"; do
    if [[ "$argument" == "--mappings-directory" ]]; then override=true; break; fi
  done
  if [[ "$override" == false ]]; then
    set -- --mappings-directory "$HOME/Library/Application Support/Resolve Control Prototype/mappings" "$@"
  fi
  /usr/bin/open "$app" --args "$@"
fi
