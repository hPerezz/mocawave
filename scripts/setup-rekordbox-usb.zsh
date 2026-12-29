#!/bin/zsh
# Optional standalone GPL tool. Never included in the app bundle.
set -euo pipefail
case $(uname -m) in
  arm64) arch=aarch64; sha=171cd7d09d5a591d751f68e0a1ef588ed8fbe5d51623100c8ae1b9a5065e076d ;;
  x86_64) arch=x86_64; sha=b084a2b7fcbc9627bb466c5908b3b8bc598770cae2215b69160dc2fd07821e6e ;;
  *) exit 1 ;;
esac
release=rbx-cli-1.13.0-$arch-apple-darwin
target="${MOCA_REKORDBOX_READER:-$HOME/Library/Application Support/Mocawave rekordbox}/bin"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cd "$tmp"
curl -fsSL --proto '=https' --proto-redir '=https' "https://github.com/tainakanchu/rbx-cli/releases/download/v1.13.0/$release.tar.gz" -o cli.tgz
echo "$sha  cli.tgz" | shasum -a 256 -c -
tar xzf cli.tgz "$release/rbx-cli"
mkdir -p "$target"
install -m 755 "$release/rbx-cli" "$target/rbx-cli"
"$target/rbx-cli" version
