# lucide-roblox-direct

Standalone Roblox Lucide icon loader generated in [`source.lua`](source.lua).

## Usage

See an example integration [here](https://github.com/notpoiu/cobalt/blob/main/Src/Utils/UI/Icons.luau).

### Icon Font

When `getcustomasset` is available, `source.lua` loads the Lucide font and exposes `GetFontAsset` (an alias of `GetAsset` that includes `FontFace` and `Text`):

```lua
local icon = Lucide.GetFontAsset("moon")
label.FontFace = icon.FontFace
label.Text = icon.Text
label.TextSize = 24
```

- Unknown icon names return `nil`.
- Environments without `getcustomasset` do not expose `GetFontAsset`; `GetAsset` still returns spritesheet metadata.
- `Text` is the icon name itself (shaped into the glyph via OpenType ligatures), not a private-use Unicode character. Assign both `FontFace` and `Text` to the label.

### Caching & Verification

- Each build caches its spritesheets and font directly under `lucide-icons/` and tracks the build hash in `lucide-icons/version.txt` so updates overwrite stale files.
- When `listfiles` and `delfolder` are available, legacy per-hash folders under `lucide-icons/` are removed (copies managed separately by an executor inside Roblox's content folder are unaffected).
- Downloads with an unexpected file header raise an error and are not cached.
- CI pins asset URLs to the asset commit, preserves existing glyph codepoints across updates, and verifies every icon ligature with HarfBuzz before committing.

## Building

### Prerequisites

- [Rokit](https://github.com/rojo-rbx/rokit) (installs `lune` and `tarmac` from `rokit.toml`)
- [Node.js](https://nodejs.org/) 24
- [Python](https://www.python.org/downloads/) 3
- [librsvg](https://gitlab.gnome.org/GNOME/librsvg) (`rsvg-convert` on `PATH`; on Windows, prebuilt standalone binaries are available from [unpins/rsvg-convert](https://github.com/unpins/rsvg-convert))
- [ImageMagick](https://imagemagick.org/) (`magick` on `PATH`)
- [HarfBuzz](https://github.com/harfbuzz/harfbuzz/releases) (`hb-shape` on `PATH`, required for `npm test`)

Install toolchain and package dependencies:

```bash
rokit install
npm ci
pip install -r requirements.txt
```

### Environment Variables

Copy `.example.env` to `.env` and set your Roblox credentials:

```env
ROBLOX_CREATOR_ID=your_creator_id_here
ROBLOX_API_TOKEN=your_api_token_here
```

- `ROBLOX_API_TOKEN` needs read & write permissions for Open Cloud assets and manage permissions for legacy assets.
- Set `DRY_RUN=1` (or omit `ROBLOX_API_TOKEN`) to skip uploading spritesheets to Roblox during local builds.

### Commands

```bash
# Full build (loads .env and runs lune run scripts/main.luau)
sh scripts/update.sh

# Dry-run build without uploading to Roblox (Bash)
DRY_RUN=1 lune run scripts/main.luau

# Verify generated font, HarfBuzz ligatures, and source.lua loader
npm test

# Rebuild only the font (requires build/lucide/icons to exist)
npm run build:font
```
