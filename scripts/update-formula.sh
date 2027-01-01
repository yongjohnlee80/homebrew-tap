#!/bin/sh
# Render Formula/<name>.rb for a release of <name>.
#
#   scripts/update-formula.sh autodb             # the newest release
#   scripts/update-formula.sh autodoc v0.1.0     # a specific tag
#   scripts/update-formula.sh autocode autocode/v0.1.0
#
# It exits with 3, and writes nothing, when the project has no release yet.
#
# It reads only public release assets: each archive's published .sha256 file.
# Nothing is built or re-hashed here, so the formula pins exactly what the
# release workflow published.
set -eu

API="${GITHUB_API_URL:-https://api.github.com}"
WEB="${GITHUB_SERVER_URL:-https://github.com}"

name="${1:-}"
repo="$name"     # the repository under yongjohnlee80 that releases it
prefix=""        # what stands before v0.1.0 in its tags
needs=""         # the formula it depends on
caveats=""
home=""          # its page, when that isn't the repository's
case "$name" in
  autodb)
    class=Autodb
    desc="Security-first SQL editor and PostgreSQL-wire gate for production databases" ;;
  autodoc)
    class=Autodoc
    desc="Index, search and edit a tree of Markdown notes from a TUI or an RPC API" ;;
  autocode)
    # released from autodoc's repository, where the latest release is always autodoc's
    class=Autocode
    repo=autodoc
    prefix="autocode/"
    needs=autodoc
    home="/tree/main/autocode"
    desc="Editor for a project folder, with notes and terminals that keep running"
    caveats="AutoCode runs on AutoDoc, which this formula installs as well. If you already
      had AutoDoc from its own installer, you now have two: AutoCode runs the
      first one on your PATH, and the other may still be serving in the background.
      Keep one of them, or name the one to use in \$AUTOCODE_AUTODOC." ;;
  *) echo "usage: $0 <autodb|autodoc|autocode> [tag]" >&2; exit 2 ;;
esac
REPO="yongjohnlee80/$repo"
cd "$(dirname "$0")/.."

# api asks GitHub for a path of the repository: with the workflow's own token when there
# is one, as an address asking without one is soon refused.
api() {
  if [ -n "${GITHUB_TOKEN:-}" ]; then
    curl -fsSL -H "Authorization: Bearer $GITHUB_TOKEN" "$API/repos/$REPO/$1"
  else
    curl -fsSL "$API/repos/$REPO/$1"
  fi
}

# newest_prefixed prints the highest stable version released under $prefix, and nothing when
# the whole list holds none. A page that can't be read is an error, never "none".
newest_prefixed() {
  page=1
  while :; do
    list="$(api "releases?per_page=100&page=$page")" || return 1
    count="$(printf '%s' "$list" | jq -e 'if type == "array" then length else error("not a list") end')" || return 1
    [ "$count" -gt 0 ] || return 0
    found="$(printf '%s' "$list" | jq -r --arg p "${prefix}v" '
      [.[] | select((.draft or .prerelease) | not) | .tag_name
        | select(startswith($p)) | ltrimstr($p) | select(test("^[0-9]+\\.[0-9]+\\.[0-9]+$"))]
      | max_by(split(".") | map(tonumber)) // empty')" || return 1
    [ -z "$found" ] || { printf '%sv%s' "$prefix" "$found"; return 0; }
    page=$((page + 1))
  done
}

full="${2:-}"    # the tag as it is in the repository
if [ -z "$full" ] && [ -n "$prefix" ]; then
  full="$(newest_prefixed)" || { echo "error: $REPO's releases can't be read" >&2; exit 1; }
  [ -n "$full" ] || { echo "$name has no release yet" >&2; exit 3; }
elif [ -z "$full" ]; then
  latest="$(api releases/latest)" || { echo "error: $REPO's latest release can't be read" >&2; exit 1; }
  full="$(printf '%s' "$latest" | jq -r '.tag_name')"
fi
case "$full" in
  "$prefix"*) tag="${full#"$prefix"}" ;;
  *) echo "error: $name's tags begin with $prefix: '$full'" >&2; exit 1 ;;
esac
case "$tag" in
  v[0-9]*.[0-9]*.[0-9]*) ;;
  *) echo "error: not a release tag: '$tag'" >&2; exit 1 ;;
esac
version="${tag#v}"

# at_least is whether the tag's version is MAJOR.MINOR.PATCH ($1 $2 $3) or later.
at_least() {
  set -- "$1" "$2" "$3" $(printf '%s' "$version" \
    | sed -n 's/^\([0-9][0-9]*\)\.\([0-9][0-9]*\)\.\([0-9][0-9]*\).*/\1 \2 \3/p')
  [ "$#" -eq 6 ] || { echo "error: no MAJOR.MINOR.PATCH in '$tag'" >&2; exit 1; }
  [ "$4" -ne "$1" ] && { [ "$4" -gt "$1" ]; return; }
  [ "$5" -ne "$2" ] && { [ "$5" -gt "$2" ]; return; }
  [ "$6" -ge "$3" ]
}

# linux_suffix names the Linux archive the formula installs: the terminal build,
# which is static and needs nothing else. autodoc's is "-tui" from v0.3.4, when
# its unsuffixed Linux archive became the GUI build (cgo, linked against the
# window system's libraries); autodoc's older releases and autodb's are
# unsuffixed. autocode's has been "-tui" from its first. The archive's binary carries the same suffix.
linux_suffix=""
if [ "$name" = autodoc ] && at_least 0 3 4; then
  linux_suffix="-tui"
elif [ "$name" = autocode ]; then
  linux_suffix="-tui"
fi

sha() {
  asset="$name-$tag-$1.tar.gz"
  line="$(curl -fsSL "$WEB/$REPO/releases/download/$full/$asset.sha256")"
  sum="${line%% *}"
  case "$sum" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f]*) ;;
    *) echo "error: no checksum for $asset" >&2; exit 1 ;;
  esac
  [ "${#sum}" -eq 64 ] || { echo "error: bad checksum for $asset: $sum" >&2; exit 1; }
  printf '%s' "$sum"
}

darwin_arm64="$(sha darwin-arm64)"
darwin_amd64="$(sha darwin-amd64)"
linux_arm64="$(sha "linux-arm64$linux_suffix")"
linux_amd64="$(sha "linux-amd64$linux_suffix")"

# The install step: the archive's binary, named as the archive is. Unchanged for an
# unsuffixed Linux archive, so autodb's and older autodoc's formulae render as before.
install='    os = OS.mac? ? "darwin" : "linux"
    arch = Hardware::CPU.arm? ? "arm64" : "amd64"
'
if [ -n "$linux_suffix" ]; then
  install="$install"'    suffix = OS.mac? ? "" : "'"$linux_suffix"'"
    bin.install "'"$name"'-v#{version}-#{os}-#{arch}#{suffix}" => "'"$name"'"
'
else
  install="$install"'    bin.install "'"$name"'-v#{version}-#{os}-#{arch}" => "'"$name"'"
'
fi

# Homebrew reads a version out of the address: out of "download/v0.1.0/", or else the archive's name, where it
# takes the 64 of darwin-arm64 and darwin-amd64 for one. A tag with a prefix has no "download/v", so the
# version is stated beside macOS's addresses. It is not for Linux: Homebrew reads it right there, and its
# audit refuses one that is stated in vain.
mac_version=""
[ -z "$prefix" ] || mac_version="
      version \"$version\""

# What only some formulae have; each ends with its own empty line.
depends=""
[ -z "$needs" ] || depends="
  depends_on \"$needs\"
"
notes=""
[ -z "$caveats" ] || notes="
  def caveats
    <<~EOS
      $caveats
    EOS
  end
"

cat > "Formula/$name.rb" <<RUBY
# typed: false
# frozen_string_literal: true

# Generated by scripts/update-formula.sh from the $full release. Do not edit by hand.
class $class < Formula
  desc "$desc"
  homepage "https://github.com/$REPO$home"
  license "Apache-2.0"
$depends
  on_macos do
    on_arm do
      url "https://github.com/$REPO/releases/download/$full/$name-$tag-darwin-arm64.tar.gz"$mac_version
      sha256 "$darwin_arm64"
    end
    on_intel do
      url "https://github.com/$REPO/releases/download/$full/$name-$tag-darwin-amd64.tar.gz"$mac_version
      sha256 "$darwin_amd64"
    end
  end

  on_linux do
    on_arm do
      url "https://github.com/$REPO/releases/download/$full/$name-$tag-linux-arm64$linux_suffix.tar.gz"
      sha256 "$linux_arm64"
    end
    on_intel do
      url "https://github.com/$REPO/releases/download/$full/$name-$tag-linux-amd64$linux_suffix.tar.gz"
      sha256 "$linux_amd64"
    end
  end

  def install
$install  end
$notes
  test do
    assert_match "$name v#{version}", shell_output("#{bin}/$name --version")
  end
end
RUBY

echo "Formula/$name.rb -> $full"
