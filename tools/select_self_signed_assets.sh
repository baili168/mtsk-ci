#!/usr/bin/env bash
# Only operate on a disposable GitHub-hosted checkout, never a local asset catalog.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_OS:-}" == macOS && -d "${RUNNER_TEMP:-}" ]]
[[ "$(pwd -P)" == "$(cd "$GITHUB_WORKSPACE" && pwd -P)" ]]
catalog=mtsk/Assets.xcassets
[[ -d "$catalog/AppIcon.appiconset" && ! -L "$catalog" ]]
stash="$(mktemp -d "$RUNNER_TEMP/self-signed-assets.XXXXXXXX")"
for scale in 2 3; do
  cmp "$catalog/ReaderSepiaTexture.imageset/texture@${scale}x.png" \
      "$catalog/Reader/Themes/theme_bg7.imageset/theme_bg7@${scale}x.png"
done
# Only the alternate-icon picker (not available in SelfSigned) uses those previews.
mv "$catalog/AlternateAppIcons" "$catalog/ReaderSepiaTexture.imageset" "$stash/"
