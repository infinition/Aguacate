<div align="center">

<img src=".github/axolotl.png" alt="Axolotl" width="160">

# Axolotl

**Native macOS infinite moodboard, diagram canvas, and PureRef-style visual space with hover GIF/video/Live Photo playback, live WebView embeds, stylus pressure drawing, per-project transparent backgrounds, and a built-in MCP server for AI agents.**

[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
[![CI](https://github.com/infinition/axolotl/actions/workflows/ci.yml/badge.svg)](https://github.com/infinition/axolotl/actions/workflows/ci.yml)
[![Release](https://github.com/infinition/axolotl/releases/latest)](https://github.com/infinition/axolotl/releases)

[English](#english) | [Français](#francais)

</div>

---

<a name="english"></a>

## English

Axolotl gives you an infinite zoomable macOS workspace that acts either as a dedicated **Full-Screen Space** (swipe three fingers left/right like a native virtual desktop) or as a **borderless floating PureRef-style overlay** with adjustable background opacity down to 0%.

Built natively in Swift 6, AppKit, and CoreGraphics, it stays quiet when idle, plays GIFs, videos, and Live Photos smoothly on hover, renders Markdown, code blocks, arrows, shapes, frames, pressure-sensitive ink, and live web embeds, and includes a zero-dependency **MCP server** so LLM agents can read and draw directly on your boards.

<div align="center">
<img src="docs/screenshots/axolotl_board.png" alt="Axolotl infinite moodboard and diagram canvas" width="760">
</div>

<p align="center"><i>Infinite zoomable canvas with frames, Markdown notes, syntax-tinted code blocks, connected diagram arrows, pressure ink, web links, and a discreet floating tool dock.</i></p>

### Features

- **Native Full-Screen Space & PureRef Floating Mode**: toggle full-screen (`Ctrl+Cmd+F`) to turn Axolotl into a swipeable virtual desktop, or enable **Float** with 0% background opacity to keep references pinned transparently above your work.
- **Per-project workspaces**: switch, create, and organize multiple projects, each with its own solid color, custom wallpaper image, or transparent backdrop, opacity slider (`0%` to `100%`), and adaptive grid (`Dots`, `Lines`, or `None`).
- **Fluid 120 Hz infinite canvas**: trackpad two-finger pan, cursor-anchored pinch-to-zoom, middle-click / `Space + drag`, multi-select marquee, corner resize handles, full Undo/Redo (`Cmd+Z` / `Shift+Cmd+Z`), universal Drag & Drop, and full `Cmd+C` / `Cmd+V` (items, clipboard screenshots, URLs, files, and text).
- **Rich media with hover playback (inspired by LiveFrame)**:
  - Supports `PNG`, `JPG`, `HEIC`, `WebP`, `BMP`, `ICO`, `TIFF`, `SVG`, `GIF`, `MP4`, `MOV`, and automatically pairs `HEIC`/`JPG` + sibling `.MOV` files as **Live Photos**.
  - Displays downsampled LOD thumbnails at rest (`0%` CPU) and attaches a single `AVPlayerLayer` or GIF frame stream strictly on hover.
- **Web Links & One-Click Iframe Embeds**: paste any URL as a lightweight card and toggle it into a live interactive `WKWebView` right on the canvas (then switch back to a static card anytime to release WebKit memory).
- **Diagrams, Notes, Code & Stylus**:
  - Editable **Markdown** cards and monospace **Code** blocks with syntax tinting and 1-click Copy.
  - Group **Frames**, **Shapes** (`roundedRect`, `rectangle`, `ellipse`, `diamond`, `pill`), and auto-routed **Arrows** connecting item borders.
  - Pressure-sensitive freehand **Pen / Stylus** (`NSEvent.pressure`) and a discreet floating color & stroke palette.
  - Extensible `model3D` item architecture prepared for future `SceneKit` / `USDZ` / Sketchfab 3D integration.
- **Built-in MCP Server (`--mcp`)**: zero-dependency JSON-RPC 2.0 server over `stdio` with live sync to the open Axolotl window (`list_projects`, `create_project`, `get_board`, `add_item`, `update_item`, `delete_item`, `connect_items`, `clear_board`). Copy the ready-to-use JSON snippet straight from the top-right **MCP** button.
- **Bilingual EN / FR**: complete externalized localization (`locales/en.json`, `locales/fr.json`) with unit-tested parity.

### MCP Integration

Run Axolotl in headless MCP mode from any MCP client (Claude Desktop, Antigravity, Cursor, etc.):

```json
{
  "mcpServers": {
    "axolotl": {
      "command": "/Applications/Axolotl.app/Contents/MacOS/Axolotl",
      "args": ["--mcp"]
    }
  }
}
```

### Installation (macOS 14+)

1. Download the latest `Axolotl-x.y.z-macos-arm64.dmg` (or `.zip`) from the [Releases](https://github.com/infinition/axolotl/releases) page.
2. Drag `Axolotl.app` into `/Applications`.
3. Because open-source release builds are ad-hoc signed without a paid Apple Developer certificate, clear the macOS quarantine attribute once in Terminal:
   ```bash
   xattr -cr /Applications/Axolotl.app
   ```
4. Launch `Axolotl.app`.

### Build from source

Requires macOS 14+ and Xcode Command Line Tools (`swift` 6+).

```bash
git clone https://github.com/infinition/axolotl.git
cd axolotl
swift test
./scripts/build_app.sh --install
open /Applications/Axolotl.app
```

To package a distributable `.dmg`, `.zip`, and SHA-256 checksums:

```bash
./scripts/build_app.sh --dmg
```

### Architecture

- `Sources/AxolotlCore/Models`: board projects, items, connections, pressure ink strokes, `CanvasMath`, and `AxolotlPalette`.
- `Sources/AxolotlCore/Storage`: `ProjectStore` (per-project `board.json` + `assets/` with `DistributedNotificationCenter` live reload).
- `Sources/AxolotlCore/Media`: `MediaClassifier` (format detection + Live Photo pairing) and `MediaLoader` (ImageIO LOD thumbnails + LRU cache + GIF/video helpers).
- `Sources/AxolotlCore/Canvas`: `BoardController` (state, undo/redo, clipboard, MCP sync) and `InfiniteCanvasView` (AppKit 120 Hz canvas, hover `AVPlayerLayer`, `WKWebView` pool, pressure pen).
- `Sources/AxolotlCore/UI`: `AxolotlWindowController` (Space fullscreen + transparent PureRef mode), `BoardHUDView`, and `AxolotlMenuBarController`.
- `Sources/AxolotlCore/MCP`: standalone JSON-RPC 2.0 stdio `AxolotlMCPServer`.
- `Sources/AxolotlCore/Localization` & `locales/`: externalized `en.json` and `fr.json` tables.

### Legal Notice

Axolotl is an independent open-source project licensed under the [MIT License](LICENSE). It is not affiliated with, endorsed by, or sponsored by Apple Inc. macOS is a trademark of Apple Inc.

---

<a name="francais"></a>

## Français

Axolotl offre un espace visuel infini et zoomable sur macOS utilisable au choix comme un **bureau virtuel plein écran natif (Space)** accessible par swipe 3 doigts, ou comme une **fenêtre flottante transparente façon PureRef** avec opacité réglable jusqu'à 0 %.

Écrit nativement en Swift 6, AppKit et CoreGraphics, il reste sobre au repos, joue les GIF, vidéos et Live Photos au survol, prend en charge Markdown, blocs de code, flèches, formes, cadres, dessin au stylet avec pression, embeds web interactifs, et intègre directement un **serveur MCP** pour que vos agents et LLM puissent lire et dessiner en direct sur vos tableaux.

### Fonctionnalités

- **Space Plein Écran natif et mode Flottant PureRef** : passez en plein écran (`Ctrl+Cmd+F`) pour disposer d'un bureau virtuel dédié par swipe 3 doigts, ou activez **Flottant** avec opacité à 0 % pour garder vos références par-dessus vos applications.
- **Multi-projets personnalisables** : chaque projet dispose de son propre dossier local, de son fond (couleur unie, image de fond ou transparent), de son opacité (`0 %` à `100 %`) et de sa grille (`Points`, `Lignes` ou `Aucune`).
- **Canvas infini fluide 120 Hz** : déplacement 2 doigts au trackpad, pinch-to-zoom centré sur le curseur, clic milieu ou `Espace + glisser`, sélection multiple, poignées de redimensionnement, Annuler/Rétablir (`Cmd+Z` / `Maj+Cmd+Z`), glisser-déposer universel et `Cmd+C`/`Cmd+V` complet (éléments, captures d'écran, URLs, fichiers, texte).
- **Médias avec lecture au survol (inspiré de LiveFrame)** :
  - Prise en charge `PNG`, `JPG`, `HEIC`, `WebP`, `BMP`, `ICO`, `TIFF`, `SVG`, `GIF`, `MP4`, `MOV`, et appairage automatique `HEIC`/`JPG` + `.MOV` en **Live Photos**.
  - Vignettes adaptatives (LOD) au repos (`0 %` CPU) et lecture fluide (`AVPlayerLayer` / GIF) uniquement au survol.
- **Liens Web et Iframe en un clic** : collez une URL en carte légère et basculez-la en `WKWebView` interactive directement sur le canvas (puis revenez en carte statique pour libérer la RAM WebKit).
- **Diagrammes, Notes, Code et Stylet** :
  - Cartes **Markdown** éditables et blocs de **Code** monospace avec coloration syntaxique légère et copie en un clic.
  - **Cadres** de regroupement, **Formes** et **Flèches** connectées dynamiquement aux bords des blocs.
  - **Stylo / Stylet sensible à la pression** (`NSEvent.pressure`) et palette discrète de couleurs et d'épaisseurs.
  - Modèle `model3D` déjà prévu pour une future intégration de viewer 3D (`SceneKit` / `USDZ` / Sketchfab).
- **Serveur MCP intégré (`--mcp`)** : serveur JSON-RPC 2.0 sur `stdio` sans dépendance externe, synchronisé en temps réel avec la fenêtre Axolotl ouverte (`list_projects`, `create_project`, `get_board`, `add_item`, `update_item`, `delete_item`, `connect_items`, `clear_board`).
- **Bilingue FR / EN** : traductions externalisées dans `locales/fr.json` et `locales/en.json` vérifiées par test unitaire.

### Installation (macOS 14+)

1. Téléchargez `Axolotl-x.y.z-macos-arm64.dmg` (ou `.zip`) depuis la page [Releases](https://github.com/infinition/axolotl/releases).
2. Glissez `Axolotl.app` dans `/Applications`.
3. L'application open source étant signée en ad-hoc sans certificat Apple Developer payant, retirez l'attribut de quarantaine macOS une seule fois dans le Terminal :
   ```bash
   xattr -cr /Applications/Axolotl.app
   ```
4. Lancez `Axolotl.app`.

### Compiler depuis les sources

```bash
git clone https://github.com/infinition/axolotl.git
cd axolotl
swift test
./scripts/build_app.sh --install
open /Applications/Axolotl.app
```

### Mention légale

Axolotl est un projet open source indépendant sous [licence MIT](LICENSE). Il n'est ni affilié, ni approuvé, ni sponsorisé par Apple Inc. macOS est une marque déposée d'Apple Inc.
