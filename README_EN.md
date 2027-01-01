<p align="center"><img src="Resources/AppIcon.svg" width="120" alt="LaunchPack"></p>

# LaunchPack

[Русский](README.md) · [English](README_EN.md)

[![Download DMG](https://img.shields.io/badge/Download-LaunchPack%200.2.26-3478f6?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/YukArrt/LaunchPack/releases/download/v0.2.26/LaunchPack-0.2.26.dmg)

**[Download DMG directly](https://github.com/YukArrt/LaunchPack/releases/download/v0.2.26/LaunchPack-0.2.26.dmg)** · Apple Silicon · about 1 MB

**A free, customizable native replacement for classic macOS Launchpad.**  
Current stable version: **0.2.26**.

## Features

- Full-screen app grid with folders, pages and blurred desktop wallpaper.
- Compact Spotlight-style window with folder tabs, pinned and recent apps.
- Manual ordering of folder tabs and apps in compact mode, with smooth animated insertion, persistent ordering and Command–Z undo. Full-screen app arrangement remains independent.
- Smooth automatic scrolling when dragging apps near the top or bottom edge of the compact grid; speed increases as the pointer approaches the edge.
- Manual app arrangement, optional empty cells and compact paging.
- Drag-and-drop, animated reordering and folder creation, with Command–Z undo.
- Search, hide and restore apps and folders.
- Custom grid and icon sizes, local settings and layout backups.
- Global Option–Space shortcut.
- Russian and English interface, automatic system language detection and manual switching without restarting. No ads, subscriptions, analytics or required internet connection.

## Installation

Download [LaunchPack-0.2.26.dmg](https://github.com/YukArrt/LaunchPack/releases/download/v0.2.26/LaunchPack-0.2.26.dmg), open the disk image and drag LaunchPack into Applications. The prebuilt package targets Apple Silicon and is not notarized by Apple. On first launch, macOS may require approval in Privacy & Security.

To build from source, use macOS 13 or later and Apple Command Line Tools. Tested on Apple Silicon; Intel and other configurations have not been separately tested.

```bash
git clone https://github.com/YukArrt/LaunchPack.git
cd LaunchPack
bash build.sh --install
```

Run `xcode-select --install` first if Command Line Tools are missing. The script builds for the current Mac architecture, applies an ad-hoc signature and installs to `~/Applications/LaunchPack.app`. Without `--install`, the app remains in `build/`. No Apple notarization.

## Controls

Option–Space: open or close. Esc: dismiss folder or launcher. Horizontal swipe: change page. Drag between icons to reorder; hover over an icon to create a folder. Hold a dragged app near the top or bottom edge of the compact grid to scroll through offscreen rows. Drag a folder tab along the tab row to reorder it in compact mode. Command–Z: undo layout changes. Right-click for context actions. Use the gear button for settings.

## Release notes

0.2.26 adds smooth automatic scrolling with variable speed while reordering apps across the entire compact grid. 0.2.25 adds smooth drag-to-reorder for folder tabs and apps in compact mode. Neighbouring items make room during dragging; a normal click opens the folder. Russian and English localization introduced in 0.2.24 remains available. Previous stable releases [0.2.25](https://github.com/YukArrt/LaunchPack/releases/tag/v0.2.25), [0.2.24](https://github.com/YukArrt/LaunchPack/releases/tag/v0.2.24) and [0.2.23](https://github.com/YukArrt/LaunchPack/releases/tag/v0.2.23) remain available. See [CHANGELOG](CHANGELOG.md). Please report issues and suggestions in [Issues](https://github.com/YukArrt/LaunchPack/issues).

**Created by YukArt.** An independent project, not affiliated with Apple.
