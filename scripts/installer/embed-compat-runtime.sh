#!/bin/bash
set -euo pipefail
contents="$1/Contents"
arch="$2"
runtime="$(xcode-select -p)/Toolchains/XcodeDefault.xctoolchain/usr/lib/swift-5.5/macosx/libswift_Concurrency.dylib"
xcrun lipo "$runtime" -thin "$arch" -output "$contents/Frameworks/libswift_Concurrency.dylib"
# Prefer system Swift, then our back-deployment library, never the build machine.
for binary in "$contents/MacOS/MacOSX" "$contents/Helpers/FileActionsWorker"; do
    paths="$(otool -l "$binary" | awk '/cmd LC_RPATH/{r=1;next} r && $1=="path"{print $2;r=0}')"
    while IFS= read -r path; do
        case "$path" in
            /*/Toolchains/*.xctoolchain/usr/lib/swift*/macosx) install_name_tool -delete_rpath "$path" "$binary" ;;
        esac
    done <<< "$paths"
    if ! grep -Fxq '@executable_path/../Frameworks' <<< "$paths"; then
        install_name_tool -add_rpath '@executable_path/../Frameworks' "$binary"
    fi
done
