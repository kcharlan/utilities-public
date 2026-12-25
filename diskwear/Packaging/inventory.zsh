#!/bin/zsh
set -euo pipefail
pair=${1:A}
app="$pair/Disk Wear.app"
exe="$app/Contents/MacOS/DiskWearApp"
cli="$pair/diskwear"
codesign --verify --strict "$app"
codesign --verify --strict "$cli"
for file in "$pair"/**/*(DN); do
  if [[ -L "$file" ]]; then echo "Unexpected release link." >&2; exit 1; fi
  case "$file" in
    "$cli"|"$app"|"$app/Contents"|"$app/Contents/Info.plist"|"$app/Contents/MacOS"|"$exe"|\
    "$app/Contents/Resources"|"$app/Contents/Resources/AppIcon.icns"|\
    "$app/Contents/_CodeSignature"|"$app/Contents/_CodeSignature/CodeResources") ;;
    *) echo "Unexpected release content: ${file:t}" >&2; exit 1 ;;
  esac
done
[[ -x "$cli" && -x "$exe" && -s "$app/Contents/Resources/AppIcon.icns" ]] || exit 1
for file in "$cli" "$exe"; do
  if LC_ALL=C grep -aEq 'LegacyTransfer|AlfredSource|DISKWEAR_TEST_|--inspect-window|workbook.xml' "$file"; then
    echo "Transfer or debug content found in product." >&2; exit 1
  fi
done
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
[[ "$("$cli" --version)" == "$version" ]] || exit 1
"$cli" --help | grep -q 'diskwear open'
if [[ ${2:-} != synthetic ]]; then
  scratch=$(mktemp -d "${TMPDIR%/}/diskwear-pair.XXXXXX")
  trap 'rm -rf -- "$scratch"' EXIT
  ln -s "$cli" "$scratch/diskwear"
  for entry in "$cli" "$scratch/diskwear"; do
    actual=$("$entry" open --help | tail -1)
    found=${actual#Signed application executable: }
    if [[ "$actual" == "$found" || "${found:A}" != "$exe" ]]; then
      echo "Failed signed pair lookup from $entry. Expected $exe, got $actual" >&2
      exit 1
    fi
  done
fi
echo "Verified Disk Wear $version signed inventory."
