#!/usr/bin/env bash
# Prints the Homebrew formula of one release of rigz.
#
#   bash scripts/render-formula.sh <version> <checksums file>
#
# The checksums file is the one of the release (rigz-<version>-checksums.txt): lines of
# "<sha256>  <file name>". The formula pins the hash of each archive, so a release that lacks
# one of the four archives gives no formula.
set -euo pipefail

if [[ $# -ne 2 || ! -f "$2" ]]; then
    echo "usage: bash scripts/render-formula.sh <version> <checksums file>" >&2
    exit 2
fi
version="$1"
sums="$2"
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]]; then
    echo "render-formula: not a version: $version" >&2
    exit 2
fi

sha_of() {
    local name="rigz-$version-$1.tar.gz" sha
    sha="$(awk -v n="$name" '$2 == n { print $1 }' "$sums")"
    if [[ ! "$sha" =~ ^[0-9a-f]{64}$ ]]; then
        echo "render-formula: no sha256 for $name in $sums" >&2
        exit 1
    fi
    printf '%s' "$sha"
}
darwin_arm64="$(sha_of darwin-arm64)"
darwin_amd64="$(sha_of darwin-amd64)"
linux_arm64="$(sha_of linux-arm64)"
linux_amd64="$(sha_of linux-amd64)"
base="https://github.com/igorlino/rigz/releases/download/v$version/rigz-$version"

cat <<FORMULA
class Rigz < Formula
  desc "Sets up and maintains a developer machine on macOS, Linux and WSL2"
  homepage "https://github.com/igorlino/rigz"
  version "$version"
  license "MIT"

  on_macos do
    on_arm do
      url "$base-darwin-arm64.tar.gz"
      sha256 "$darwin_arm64"
    end
    on_intel do
      url "$base-darwin-amd64.tar.gz"
      sha256 "$darwin_amd64"
    end
  end

  on_linux do
    on_arm do
      url "$base-linux-arm64.tar.gz"
      sha256 "$linux_arm64"
    end
    on_intel do
      url "$base-linux-amd64.tar.gz"
      sha256 "$linux_amd64"
    end
  end

  depends_on "bash"
  depends_on "igorlino/tap/justz"
  depends_on "jq"
  depends_on "just"

  def install
    bin.install "rigz"
  end

  def caveats
    <<~EOS
      Set up this machine:
        rigz setup -n    # what it would do
        rigz setup
      A machine of the old tool (tz):
        rigz migrate -n
    EOS
  end

  test do
    assert_match version.to_s, shell_output("#{bin}/rigz --version")
  end
end
FORMULA
