<div align="center">

<img src=".github/aguacate.png" alt="Aguacate" width="160">

# Aguacate

**Native macOS infinite moodboard, diagram canvas, and PureRef-style visual space with hover GIF/video/Live Photo playback, live WebView embeds, stylus pressure drawing, per-project transparent backgrounds, and a built-in MCP server for AI agents.**

[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple)
![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
[![CI](https://github.com/infinition/Aguacate/actions/workflows/ci.yml/badge.svg)](https://github.com/infinition/Aguacate/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/infinition/Aguacate?label=Release)](https://github.com/infinition/Aguacate/releases)

[English](#english) | [Français](#francais)

</div>

---

<a name="english"></a>

## English

Aguacate gives you an infinite zoomable macOS workspace that acts either as a dedicated **Full-Screen Space** (swipe three fingers left/right like a native virtual desktop) or as a **borderless floating PureRef-style overlay** with adjustable background opacity down to 0%.

Built natively in Swift 6, AppKit, and CoreGraphics, it stays quiet when idle, plays GIFs, videos, and Live Photos smoothly on hover, renders Markdown, code blocks, arrows, shapes, frames, pressure-sensitive ink, and live web embeds, and includes a zero-dependency **MCP server** so LLM agents can read and draw directly on your boards.

<div align="center">
<img src="docs/screenshots/aguacate_board.png" alt="Aguacate infinite moodboard and diagram canvas" width="760">
</div>

<p align="center"><i>Infinite zoomable canvas with frames, Markdown notes, syntax-tinted code blocks, connected diagram arrows, pressure ink, web links, and a discreet floating tool dock.</i></p>

### Features

- **Native Full-Screen Space & PureRef Floating Mode**: toggle full-screen (`Ctrl+Cmd+F`) to turn Aguacate into a swipeable virtual desktop, or enable **Float** (`Normal`, `Always on Top`, `Always on Bottom`), master window opacity (`Opt+Cmd+/-`), click-through (`Cmd+T`), window lock, and persistent window position, size, and full-screen state across launches.
- **Per-project workspaces & configurable storage**: create, rename, switch, and delete projects stored locally, in iCloud Drive, or in any custom synced folder (e.g. Google Drive), each with its own solid color, custom wallpaper image, or transparent backdrop, opacity slider (`0%` to `100%`), and adaptive grid (`Dots`, `Lines`, or `None`).
- **Fluid 120 Hz infinite canvas & Blender/PureRef transforms**:
  - Trackpad two-finger pan, cursor-anchored pinch-to-zoom, middle-click / `Space + drag`, Procreate-style 2-finger Undo and 3-finger Redo taps, Reading/Zen mode (`Tab`), HUD auto-fade during navigation, and `Cmd+K` Command Palette.
  - 8-point resize and rotation handles, Blender-style modal transforms (`R` Rotate, `S` Scale, `G` Grab with numeric input and `X`/`Y` axis lock), and PureRef right-click layouts (Align, Distribute, Pack Optimal `Cmd+P`, Grid/Row/Column/Name/Order, Normalize Width/Height/Area).
  - Smart multi-drop grid placement and toggleable dynamic anti-overlap relayout.
- **Rich media, non-destructive Crop & Asset Backpack**:
  - Supports `PNG`, `JPG`, `HEIC`, `WebP`, `BMP`, `ICO`, `TIFF`, `SVG`, `GIF`, `MP4`, `MOV`, and automatically pairs `HEIC`/`JPG` + sibling `.MOV` files as **Live Photos**, playing strictly on hover (`0%` idle CPU).
  - Non-destructive interactive **Crop** (`K`) with 8 handles and rule-of-thirds overlay, horizontal/vertical flip (`Shift+H` / `Shift+V`), per-item or full-canvas grayscale (`Opt+Cmd+G`), native eyedropper (`I`), and slideshow focus (`Left`/`Right`).
  - **Asset Backpack** (`Cmd+Shift+B`): receive shared images, files, or URLs from Safari/Finder via macOS Services or `aguacate://` URLs into a staging pool ready to drag onto the canvas.
- **Web Links & One-Click Iframe Embeds**: paste any URL as a lightweight card and toggle it into a live interactive `WKWebView` with zoom-locked `pageZoom`, then switch back to a static card anytime to release WebKit memory.
- **Artistic Drawing, QuickShape, Polygons & Diagrams**:
  - 5 pressure-sensitive artistic brushes (`Monoline`, `Pencil`, `Marker`, `Ink`, `Airbrush`) with opacity, **Lazy Mouse** stabilizer, stroke-splitting **Eraser** (`E`), and **Paint Bucket** (`B`) fill tool.
  - **Procreate-style QuickShape**: hold still at the end of a stroke to snap into a clean Line, Circle, Ellipse, Triangle, Square, Rectangle, or Polygon.
  - **Polygon vertex editing & deformation**: grab any vertex of a drawn polygon to deform it, drag edge midpoints to insert new vertices, or use 8-point resize and rotation handles on drawn circles and sketches.
  - **Stylized organic strokes**: switch between `Clean`, `Sketch`, and `Rough` with a live **Effect Intensity** slider (`20%` to `300%`), solid/dashed borders with custom dash spacing, and independent fill, stroke, and text Hue color pickers.
  - **Smart 8-point & vertex magnetic arrows**: curved Bezier, straight, or elbow connectors that snap dynamically to item borders, corners, and drawn polygon vertices, with customizable start/end heads, independent label color/size, and curved path-following labels.
  - **Direct in-shape typing & unified card styling**: double-click or press `Enter` on any shape, polygon, or free text (`X`) to type directly inside it; Markdown, Code, Web, Frame, and Shape blocks share full border, fill, background image, dash, and sketch styling.
- **Unified Layers, Groups & Local Plugins**:
  - Unified Z-order across photos, cards, shapes, drawn polygons, and arrows via the animated Depth Slider, `Cmd+[`/`Cmd+]`, right-click Order menu, and Layers panel (`Cmd+Shift+L`), plus dynamic grouping (`Cmd+G`) and frame click-through.
  - Lightweight Excalidraw-style local plugin manifest system (`plugins/*/manifest.json`) accessible from the top-right Plugins menu, right-click menu, and Command Palette.
- **Built-in MCP Server (`--mcp`)**: zero-dependency JSON-RPC 2.0 server over `stdio` with spreadsheet-style grid coordinates (`A1`, `C4`), live sync to the open Aguacate window, and one-click config copy from the top-right **MCP** button.
- **Bilingual EN / FR**: complete externalized localization (`locales/en.json`, `locales/fr.json`) with unit-tested parity.

### MCP Integration

Run Aguacate in headless MCP mode from any MCP client (Claude Desktop, Antigravity, Cursor, etc.):

```json
{
  "mcpServers": {
    "aguacate": {
      "command": "/Applications/Aguacate.app/Contents/MacOS/Aguacate",
      "args": ["--mcp"]
    }
  }
}
```

### Installation (macOS 14+)

1. Download the latest `Aguacate-x.y.z-macos-arm64.dmg` (or `.zip`) from the [Releases](https://github.com/infinition/Aguacate/releases) page.
2. Drag `Aguacate.app` into `/Applications`.
3. Because open-source release builds are ad-hoc signed without a paid Apple Developer certificate, clear the macOS quarantine attribute once in Terminal:
   ```bash
   xattr -cr /Applications/Aguacate.app
   ```
4. Launch `Aguacate.app`.

### Build from source

Requires macOS 14+ and Xcode Command Line Tools (`swift` 6+).

```bash
git clone https://github.com/infinition/Aguacate.git
cd Aguacate
swift test
./scripts/build_app.sh --install
open /Applications/Aguacate.app
```

To package a distributable `.dmg`, `.zip`, and SHA-256 checksums:

```bash
./scripts/build_app.sh --dmg
```

### Architecture

- `Sources/AguacateCore/Models`: board projects, items, connections, pressure ink strokes, `CanvasMath`, and `AguacatePalette`.
- `Sources/AguacateCore/Storage`: `ProjectStore` (per-project `board.json` + `assets/` with `DistributedNotificationCenter` live reload).
- `Sources/AguacateCore/Media`: `MediaClassifier` (format detection + Live Photo pairing) and `MediaLoader` (ImageIO LOD thumbnails + LRU cache + GIF/video helpers).
- `Sources/AguacateCore/Canvas`: `BoardController` (state, undo/redo, clipboard, MCP sync) and `InfiniteCanvasView` (AppKit 120 Hz canvas, hover `AVPlayerLayer`, `WKWebView` pool, pressure pen).
- `Sources/AguacateCore/UI`: `AguacateWindowController` (Space fullscreen + transparent PureRef mode), `BoardHUDView`, and `AguacateMenuBarController`.
- `Sources/AguacateCore/MCP`: standalone JSON-RPC 2.0 stdio `AguacateMCPServer`.
- `Sources/AguacateCore/Localization` & `locales/`: externalized `en.json` and `fr.json` tables.

### Legal Notice

Aguacate is an independent open-source project licensed under the [MIT License](LICENSE). It is not affiliated with, endorsed by, or sponsored by Apple Inc. macOS is a trademark of Apple Inc.

---

<a name="francais"></a>

## Français

Aguacate offre un espace visuel infini et zoomable sur macOS utilisable au choix comme un **bureau virtuel plein écran natif (Space)** accessible par swipe 3 doigts, ou comme une **fenêtre flottante transparente façon PureRef** avec opacité réglable jusqu'à 0 %.

Écrit nativement en Swift 6, AppKit et CoreGraphics, il reste sobre au repos, joue les GIF, vidéos et Live Photos au survol, prend en charge Markdown, blocs de code, flèches, formes, cadres, dessin au stylet avec pression, embeds web interactifs, et intègre directement un **serveur MCP** pour que vos agents et LLM puissent lire et dessiner en direct sur vos tableaux.

### Fonctionnalités

- **Space Plein Écran natif et mode Flottant PureRef** : passez en plein écran (`Ctrl+Cmd+F`) pour disposer d'un bureau virtuel dédié par swipe 3 doigts, ou activez le mode **Flottant** (`Normal`, `Toujours au-dessus`, `Toujours en dessous`), l'opacité globale de fenêtre (`Opt+Cmd+/-`), le mode Click-Through (`Cmd+T`), le verrouillage et la mémorisation complète de la position, taille et état plein écran entre les sessions.
- **Multi-projets et stockage configurable** : créez, renommez, basculez et supprimez vos projets stockés en local, sur iCloud Drive ou dans tout dossier synchronisé (ex. Google Drive), chacun avec son fond (couleur unie, image ou transparent), son opacité (`0 %` à `100 %`) et sa grille (`Points`, `Lignes` ou `Aucune`).
- **Canvas infini 120 Hz et transformations Blender / PureRef** :
  - Déplacement 2 doigts, pinch-to-zoom centré sur le curseur, clic milieu ou `Espace + glisser`, tap 2 doigts Annuler / 3 doigts Rétablir façon Procreate, mode Lecture sans interface (`Tab`), fondu automatique des barres en navigation et palette de commandes (`Cmd+K`).
  - Poignées de redimensionnement 8 points et rotation, transformations modales façon Blender (`R` Rotation, `S` Échelle, `G` Déplacement avec saisie numérique et axe `X`/`Y`), et rangement clic droit PureRef (Aligner, Distribuer, Empaqueter `Cmd+P`, Grille/Ligne/Colonne/Nom/Ordre, Normaliser).
  - Placement automatique en grille lors d'un glisser-déposer multiple et réorganisation anti-chevauchement activable.
- **Médias, rognage non destructif et Sac à dos d'assets** :
  - Prise en charge `PNG`, `JPG`, `HEIC`, `WebP`, `BMP`, `ICO`, `TIFF`, `SVG`, `GIF`, `MP4`, `MOV` et appairage automatique en **Live Photos** avec lecture au survol uniquement (`0 %` CPU au repos).
  - **Rognage interactif non destructif** (`K`) avec 8 poignées et règle des tiers, miroir H/V (`Maj+H` / `Maj+V`), niveaux de gris par élément ou sur tout le tableau (`Opt+Cmd+G`), pipette native (`I`) et diaporama (`Flèche Gauche`/`Droite`).
  - **Sac à dos d'assets** (`Cmd+Maj+B`) : recevez des images, fichiers ou liens depuis Safari/Finder via les Services macOS ou `aguacate://` dans une réserve prête à glisser sur le tableau.
- **Liens Web et Iframe en un clic** : collez une URL en carte légère et basculez-la en `WKWebView` interactive synchronisée au zoom (`pageZoom`), puis revenez en carte statique pour libérer la RAM WebKit.
- **Dessin artistique, QuickShape, Polygones et Diagrammes** :
  - 5 brosses sensibles à la pression (`Monoline`, `Crayon`, `Feutre`, `Encre`, `Aérographe`) avec opacité, stabilisateur **Lazy Mouse**, **Gomme** (`E`) avec découpe de tracés et **Pot de peinture** (`B`).
  - **QuickShape au maintien (façon Procreate)** : maintenez immobile en fin de trait pour redresser automatiquement lignes, cercles, ellipses, triangles, carrés, rectangles et polygones.
  - **Sommets de polygones éditables** : saisissez chaque sommet pour déformer un polygone, tirez le milieu d'une arête pour insérer un sommet, ou redimensionnez/pivotez librement les cercles et dessins.
  - **Traits stylisés organiques** : styles `Net`, `Croquis` et `Brut` avec curseur **Intensité de l'effet** (`20 %` à `300 %`), pointillés à espacement réglable et sélecteur de couleur Hue indépendant pour fond, contour et texte.
  - **Flèches magnétiques 8 points et sommets** : courbes de Bézier, droites ou coudées aimantées dynamiquement aux bords, coins et sommets de polygones, avec embouts personnalisables et libellés suivant la courbe.
  - **Saisie directe dans les formes et style unifié** : double-cliquez ou appuyez sur `Entrée` sur une forme, un polygone ou un texte libre (`X`) pour écrire directement dedans ; les cartes Markdown, Code, Web, Cadres et Formes partagent tous les réglages de bordure, fond, image de fond, pointillés et croquis.
- **Calques unifiés, Groupes et Plugins locaux** :
  - Ordre de plan unifié pour photos, cartes, formes, polygones tracés et flèches via le curseur de plan animé, `Cmd+[`/`Cmd+]`, clic droit et panneau Calques (`Cmd+Maj+L`), plus groupement dynamique (`Cmd+G`) et clic à travers les cadres.
  - Système léger de plugins locaux (`plugins/*/manifest.json`) accessible depuis la barre, le clic droit et la palette de commandes.
- **Serveur MCP intégré (`--mcp`)** : serveur JSON-RPC 2.0 sur `stdio` avec coordonnées de grille (`A1`, `C4`) et synchronisation temps réel avec la fenêtre ouverte.
- **Bilingue FR / EN** : traductions externalisées dans `locales/fr.json` et `locales/en.json` vérifiées par test unitaire.

### Installation (macOS 14+)

1. Téléchargez `Aguacate-x.y.z-macos-arm64.dmg` (ou `.zip`) depuis la page [Releases](https://github.com/infinition/Aguacate/releases).
2. Glissez `Aguacate.app` dans `/Applications`.
3. L'application open source étant signée en ad-hoc sans certificat Apple Developer payant, retirez l'attribut de quarantaine macOS une seule fois dans le Terminal :
   ```bash
   xattr -cr /Applications/Aguacate.app
   ```
4. Lancez `Aguacate.app`.

### Compiler depuis les sources

```bash
git clone https://github.com/infinition/Aguacate.git
cd Aguacate
swift test
./scripts/build_app.sh --install
open /Applications/Aguacate.app
```

### Mention légale

Aguacate est un projet open source indépendant sous [licence MIT](LICENSE). Il n'est ni affilié, ni approuvé, ni sponsorisé par Apple Inc. macOS est une marque déposée d'Apple Inc.
