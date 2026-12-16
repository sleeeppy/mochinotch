#!/bin/sh
# GitHub 릴리즈를 올린 뒤 돌린다. Homebrew tap과 winget에 새 버전을 알린다.
# 릴리즈에 올라간 파일의 SHA-256을 GitHub에서 읽으니, 로컬 빌드 파일은 없어도 된다.
#
#   ./scripts/publish-packages.sh mac 1.1.4           mac-v1.1.4 태그로 Homebrew tap만 올린다
#   ./scripts/publish-packages.sh win 1.2.0           win-v1.2.0 태그로 winget PR만 보낸다
#   ./scripts/publish-packages.sh 1.2.0               통합 v1.2.0 태그로 둘 다 올린다
#   ./scripts/publish-packages.sh mac 1.1.4 --dry-run 파일만 만들고 아무 데도 올리지 않는다
#
# 필요한 것: gh(로그인), git, komac(brew install komac)
set -e

target="both"
raw="${1:-}"
shift 1 2>/dev/null || true

case "$raw" in
  mac|macos)
    target="mac"
    version="${1:-}"
    shift 1 2>/dev/null || true
    tag="mac-v$version"
    ;;
  win|windows)
    target="win"
    version="${1:-}"
    shift 1 2>/dev/null || true
    tag="win-v$version"
    ;;
  mac-v*)
    target="mac"
    tag="$raw"
    version="${raw#mac-v}"
    ;;
  win-v*)
    target="win"
    tag="$raw"
    version="${raw#win-v}"
    ;;
  v*)
    tag="$raw"
    version="${raw#v}"
    ;;
  *)
    version="$raw"
    tag="v$version"
    ;;
esac

dry=""
[ "${1:-}" = "--dry-run" ] && dry=1

case "$version" in
  [0-9]*.[0-9]*.[0-9]*) ;;
  *)
    echo "usage: $0 [mac|win] <version> [--dry-run]" >&2
    exit 1
    ;;
esac

root="$(cd "$(dirname "$0")/.." && pwd)"
repo="sleeeppy/mochinotch"
tap="sleeeppy/homebrew-tap"
package="sleeeppy.Mochinotch"
dmg="Mochinotch-$version.dmg"
setup="Mochinotch-win-x64-setup.exe"
base="https://github.com/$repo/releases/download/$tag"

digest() {
  gh api "repos/$repo/releases/tags/$tag" \
    -q ".assets[] | select(.name == \"$1\") | .digest" | sed 's/^sha256://'
}

released="$(gh api "repos/$repo/releases/tags/$tag" -q '.published_at[0:10]')"
out="$root/build/packages/$tag"
rm -rf "$out"
mkdir -p "$out"

# ---------- Homebrew (macOS) ----------
if [ "$target" = "mac" ] || [ "$target" = "both" ]; then
  dmg_sha="$(digest "$dmg")"
  if [ -z "$dmg_sha" ]; then
    echo "$tag 릴리즈에서 $dmg를 찾지 못했어요" >&2
    exit 1
  fi
  tag_prefix="${tag%"$version"}"
  mkdir -p "$out/homebrew"
  cat > "$out/homebrew/mochinotch.rb" <<EOF
cask "mochinotch" do
  version "$version"
  sha256 "$dmg_sha"

  url "https://github.com/$repo/releases/download/${tag_prefix}#{version}/Mochinotch-#{version}.dmg"
  name "Mochinotch"
  desc "Notch alerts for when AI coding agents need you or finish a task"
  homepage "https://github.com/$repo"

  livecheck do
    url :url
    strategy :github_releases
    regex(/^(?:mac-)?v?(\d+(?:\.\d+)+)$/i)
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "Mochinotch.app"

  postflight_steps do
    run "/usr/bin/xattr",
        args:           ["-dr", "com.apple.quarantine", "{{appdir}}/Mochinotch.app"],
        writable_paths: ["{{appdir}}/Mochinotch.app"]
  end

  uninstall quit: "dev.sleeeppy.mochinotch"

  zap trash: [
    "~/Library/Application Support/Mochinotch",
    "~/Library/Logs/Mochinotch",
    "~/Library/Preferences/dev.sleeeppy.mochinotch.plist",
  ]
end
EOF
  echo "$out/homebrew/mochinotch.rb"
fi

# ---------- winget (Windows) ----------
if [ "$target" = "win" ] || [ "$target" = "both" ]; then
  setup_sha="$(digest "$setup")"
  if [ -z "$setup_sha" ]; then
    echo "$tag 릴리즈에서 $setup을 찾지 못했어요" >&2
    exit 1
  fi
  manifests="$out/winget/manifests/s/sleeeppy/Mochinotch/$version"
  mkdir -p "$manifests"
  schema="1.10.0"
  setup_upper="$(printf '%s' "$setup_sha" | tr '[:lower:]' '[:upper:]')"

  cat > "$manifests/$package.yaml" <<EOF
# yaml-language-server: \$schema=https://aka.ms/winget-manifest.version.$schema.schema.json

PackageIdentifier: $package
PackageVersion: $version
DefaultLocale: en-US
ManifestType: version
ManifestVersion: $schema
EOF

  cat > "$manifests/$package.installer.yaml" <<EOF
# yaml-language-server: \$schema=https://aka.ms/winget-manifest.installer.$schema.schema.json

PackageIdentifier: $package
PackageVersion: $version
InstallerType: nullsoft
Scope: user
InstallModes:
- interactive
- silent
UpgradeBehavior: install
Dependencies:
  PackageDependencies:
  - PackageIdentifier: Microsoft.DotNet.Runtime.10
ProductCode: Mochinotch
ReleaseDate: $released
AppsAndFeaturesEntries:
- DisplayName: Mochinotch
  Publisher: sleeeppy
  ProductCode: Mochinotch
InstallationMetadata:
  DefaultInstallLocation: '%LocalAppData%\Programs\Mochinotch'
Installers:
- Architecture: x64
  InstallerUrl: $base/$setup
  InstallerSha256: $setup_upper
ManifestType: installer
ManifestVersion: $schema
EOF

  cat > "$manifests/$package.locale.en-US.yaml" <<EOF
# yaml-language-server: \$schema=https://aka.ms/winget-manifest.defaultLocale.$schema.schema.json

PackageIdentifier: $package
PackageVersion: $version
PackageLocale: en-US
Publisher: sleeeppy
PublisherUrl: https://github.com/sleeeppy
PublisherSupportUrl: https://github.com/$repo/issues
Author: sleeeppy
PackageName: Mochinotch
PackageUrl: https://github.com/$repo
License: GPL-3.0
LicenseUrl: https://github.com/$repo/blob/main/LICENSE
ShortDescription: Shows when your AI coding agents need you or finish a task, at the top of the screen.
Description: Mochinotch shows a small alert at the top of the screen when Claude Code, Cursor, Codex, Kiro or Antigravity is waiting for you or has finished a task.
Moniker: mochinotch
Tags:
- ai
- claude
- codex
- cursor
- notifications
ReleaseNotesUrl: https://github.com/$repo/releases/tag/$tag
ManifestType: defaultLocale
ManifestVersion: $schema
EOF

  cat > "$manifests/$package.locale.ko-KR.yaml" <<EOF
# yaml-language-server: \$schema=https://aka.ms/winget-manifest.locale.$schema.schema.json

PackageIdentifier: $package
PackageVersion: $version
PackageLocale: ko-KR
ShortDescription: AI 코딩 에이전트가 확인을 기다리거나 작업을 끝내면 화면 위쪽에 알려 줘요.
ManifestType: locale
ManifestVersion: $schema
EOF
  echo "$manifests"
fi

if [ -n "$dry" ]; then
  echo "--dry-run: 아무 데도 올리지 않았어요"
  exit 0
fi

# ---------- 올리기 ----------
if [ "$target" = "mac" ] || [ "$target" = "both" ]; then
  work="$(mktemp -d /tmp/mochinotch-tap.XXXXXX)"
  trap 'rm -rf "$work"' EXIT
  if ! gh repo view "$tap" >/dev/null 2>&1; then
    gh repo create "$tap" --public --description "Homebrew tap for Mochinotch" >/dev/null
  fi
  gh repo clone "$tap" "$work/tap" -- --quiet 2>/dev/null || git init -q "$work/tap"
  mkdir -p "$work/tap/Casks"
  cp "$out/homebrew/mochinotch.rb" "$work/tap/Casks/mochinotch.rb"
  if [ ! -f "$work/tap/README.md" ]; then
    cat > "$work/tap/README.md" <<'EOF'
# sleeeppy/tap

```sh
brew tap sleeeppy/tap && brew trust --cask sleeeppy/tap/mochinotch && brew install --cask sleeeppy/tap/mochinotch
```
EOF
  fi
  (
    cd "$work/tap"
    git add -A
    if git diff --cached --quiet; then
      echo "Homebrew tap은 이미 ${tag}이에요"
    else
      git commit -q -m "mochinotch $tag"
      git branch -M main
      git remote get-url origin >/dev/null 2>&1 || git remote add origin "https://github.com/$tap.git"
      git push -q origin main
      echo "Homebrew tap을 ${tag}으로 올렸어요"
    fi
  )
fi

if [ "$target" = "win" ] || [ "$target" = "both" ]; then
  me="$(gh api user -q .login)"
  gh repo view "$me/winget-pkgs" >/dev/null 2>&1 || gh repo fork microsoft/winget-pkgs --clone=false >/dev/null
  GITHUB_TOKEN="$(gh auth token)" komac submit --yes "$manifests"
fi
