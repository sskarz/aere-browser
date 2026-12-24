#!/bin/zsh
# Builds Aere's program for Linux machines (linux/, docs/features/linux-host.md) for both processors, on a Mac.
#
#   tools/linux-host.sh <folder>     writes aere-x86_64.gz and aere-aarch64.gz there, and prints the entry for
#                                    `RemoteLinuxInstaller.released`
#
# It needs a toolchain from swift.org with its Static Linux SDK of the same version: Xcode's own can't build with that SDK.
# https://www.swift.org/documentation/articles/static-linux-getting-started.html. SWIFT names its `swift`.
#
# Upload them to a GitHub release `linux-<version>` marked as a pre-release, or GitHub calls it the latest Aere.
#
# To try a build without a release, in the Dev app:
#   defaults write com.sanskarthapa.Aere-Browser.dev aere.machines.linuxPrograms <folder>
set -euo pipefail
out=${1:?usage: tools/linux-host.sh <folder>}
swift=${SWIFT:-swift}
mkdir -p "$out"
out=$(cd "$out" && pwd)
root=$(cd "$(dirname "$0")/.." && pwd)
version=$(sed -n 's/.*static let version = "\([0-9]*\)".*/\1/p' "$root/Aere AgentKit/Remote/RemoteLinux.swift")
base="https://github.com/sskarz/aere-browser/releases/download/linux-$version"

entries=()
for processor in x86_64 aarch64; do
    "$swift" build --package-path "$root/linux" -c release --product aere --swift-sdk "$processor-swift-linux-musl" -Xlinker -s >&2
    built=$("$swift" build --package-path "$root/linux" -c release --product aere --swift-sdk "$processor-swift-linux-musl" --show-bin-path)/aere
    # No name and no time inside: the same program is the same file.
    gzip -9 -n -c "$built" > "$out/aere-$processor.gz"
    sum=$(shasum -a 256 "$out/aere-$processor.gz" | cut -d' ' -f1)
    bytes=$(stat -f %z "$out/aere-$processor.gz")
    entries+=("        \"$processor\": .init(url: URL(string: \"$base/aere-$processor.gz\")!, sha256: \"$sum\", bytes: $bytes),")
done
print "    private static let released = RemoteLinux.Programs(version: \"$version\", files: ["
print -l -- $entries
print "    ])"
