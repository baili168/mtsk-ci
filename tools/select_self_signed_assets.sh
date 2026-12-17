#!/usr/bin/env bash
# Only operate on a disposable GitHub-hosted checkout, never a local asset catalog.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_OS:-}" == macOS && -d "${RUNNER_TEMP:-}" ]]
[[ "$(pwd -P)" == "$(cd "$GITHUB_WORKSPACE" && pwd -P)" ]]
catalog=mtsk/Assets.xcassets
[[ -d "$catalog/AppIcon.appiconset" && ! -L "$catalog" ]]
stash="$(mktemp -d "$RUNNER_TEMP/self-signed-assets.XXXXXXXX")"
assets=(
  BlackHolePanoramaDay BlackHolePanoramaNight
  YelanCover1 YelanCover2 YelanCover3 YelanCover4
  ReaderPaperYelanDay ReaderPaperYelanLamp ReaderPaperYelanNight ReaderPaperYelanInk
)
for asset in "${assets[@]}"; do
  [[ -d "$catalog/$asset.imageset" && ! -L "$catalog/$asset.imageset" ]]
done
for scale in 2 3; do
  cmp "$catalog/ReaderSepiaTexture.imageset/texture@${scale}x.png" \
      "$catalog/Reader/Themes/theme_bg7.imageset/theme_bg7@${scale}x.png"
done
# Only the alternate-icon picker (not available in SelfSigned) uses those previews.
mv "$catalog/AlternateAppIcons" "$catalog/ReaderSepiaTexture.imageset" "$stash/"
# These images belong exclusively to the retired Black Hole / Yelan skins.
# Stage them out only in this disposable Actions checkout; retain source assets.
for asset in "${assets[@]}"; do
  mv "$catalog/$asset.imageset" "$stash/"
done
# Keep BlackHoleDiskDay.mp4 for the simulator's offline playback test fixture;
# the night variant is no longer referenced by any selectable theme.
night_movie=mtsk/Resources/BlackHole/BlackHoleDiskNight.mp4
if [[ -f "$night_movie" && ! -L "$night_movie" ]]; then
  mv "$night_movie" "$stash/"
fi
