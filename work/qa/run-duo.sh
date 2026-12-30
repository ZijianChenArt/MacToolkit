#!/bin/bash
# The live test uses a real display stream but never writes screen contents.
set -euo pipefail
case "${1:---check}" in
    --check|--run|--backdrop) ;;
    *) echo "Usage: run-duo.sh [--check|--run|--backdrop]" >&2; exit 64 ;;
esac
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d "${TMPDIR:-/tmp}/duo-check.XXXXXXXX")
trap 'rm -rf -- "$tmp"' EXIT
if [[ "${1:-}" == --backdrop ]]; then
    swiftc -parse-as-library -swift-version 5 -O Sources/Duo/{DuoLock,DuoShader,DuoRenderer}.swift \
        work/qa/DuoBackdropTests.swift -o "$tmp/Backdrop"
    "$tmp/Backdrop"
    exit
fi
# Test real window occlusion and Metal presentation without showing any
# content. Clear the drawable after rendering, before presenting it.
cat Sources/Duo/{DuoController,DuoHinge,DuoLock,DuoSession,DuoShader,DuoRenderer,DuoMotion}.swift |
    sed -e 's/window.alphaValue = motion.opacity \* fade/applyTestVisibility(fade)/' \
        -e 's/frost?.update(tilt: tilt, blur: blur)/&; frost?.isHidden = true/' \
        -e 's/commandBuffer.commit()/clearTestFrame(descriptor, commandBuffer); commandBuffer.commit()/' > "$tmp/Probe.swift"
grep -Fq 'frost?.isHidden = true' "$tmp/Probe.swift"
grep -Fq 'applyTestVisibility(fade)' "$tmp/Probe.swift"
grep -Fq 'clearTestFrame(descriptor, commandBuffer)' "$tmp/Probe.swift"
cat work/qa/DuoTests.swift >> "$tmp/Probe.swift"
swiftc -parse-as-library -swift-version 5 -O "$tmp/Probe.swift" -o "$tmp/Probe"
"$tmp/Probe" "${1:---check}" -duo.threshold 90 -duo.blur 0.65
