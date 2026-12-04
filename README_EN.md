<p align="center"><img src="Resources/AppIcon.svg" width="120" alt="LaunchPack"></p>

# LaunchPack

[Русский](README.md) · [English](README_EN.md)

**A free, customizable native replacement for classic macOS Launchpad.**  
Current stable version: **0.2.23**.

## Features

- Full-screen app grid with folders, pages and blurred desktop wallpaper.
- Compact Spotlight-style window with folder tabs, pinned and recent apps.
- Manual app arrangement, optional empty cells and compact paging.
- Drag-and-drop, animated reordering and folder creation, with Command–Z undo.
- Search, hide and restore apps and folders.
- Custom grid and icon sizes, local settings and layout backups.
- Global Option–Space shortcut.
- Russian application interface. No ads, subscriptions, analytics or required internet connection.

## Installation

Prebuilt packages will be available under [Releases](https://github.com/YukArrt/LaunchPack/releases).

To build from source, use macOS 13 or later and Apple Command Line Tools. Tested on Apple Silicon; Intel and other configurations have not been separately tested.

```bash
git clone https://github.com/YukArrt/LaunchPack.git
cd LaunchPack
bash build.sh --install
```

Run `xcode-select --install` first if Command Line Tools are missing. The script builds for the current Mac architecture, applies an ad-hoc signature and installs to `~/Applications/LaunchPack.app`. Without `--install`, the app remains in `build/`. No Apple notarization.

## Controls

Option–Space: open or close. Esc: dismiss folder or launcher. Horizontal swipe: change page. Drag between icons to reorder; hover over an icon to create a folder. Command–Z: undo layout changes. Right-click for context actions. Use the gear button for settings.

## Release notes

0.2.23 fixes automatic dismissal of the windowed launcher when it loses focus. See [CHANGELOG](CHANGELOG.md). Please report issues and suggestions in [Issues](https://github.com/YukArrt/LaunchPack/issues).

**Created by YukArt.** An independent project, not affiliated with Apple.
