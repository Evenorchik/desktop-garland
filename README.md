# Desktop Garland 🎄

Christmas lights along the edges of every monitor, on Windows, Linux and macOS. They hang on top of your windows, and clicks go straight through them.

![Swags of coloured lights over a desktop, with the control box open](docs/hero.webp)

## Hang it up

### Windows 10 / 11

Open **CMD** (or PowerShell) and paste:

```bat
curl.exe -L -o garland.zip https://github.com/Evenorchik/desktop-garland/releases/latest/download/garland-windows.zip
tar -xf garland.zip
garland\garland.cmd
```

Nothing is installed: Windows already has everything the script needs. No terminal? [Download the zip](https://github.com/Evenorchik/desktop-garland/releases/latest/download/garland-windows.zip), unpack it and double-click `garland.cmd`. Windows may ask you to confirm, because the file came from the internet.

### Linux

```sh
curl -fsSL https://raw.githubusercontent.com/Evenorchik/desktop-garland/main/install.sh | sh
```

You need Python 3.9+ and a desktop with transparency (GNOME, KDE, Cinnamon and Xfce have it). If a system library is missing, the script tells you which package to install.

### macOS

```sh
curl -fsSL https://raw.githubusercontent.com/Evenorchik/desktop-garland/main/install.sh | sh
```

You need Python 3.9+. If your Mac has none, run `xcode-select --install` first.

The macOS version is new and has not been tried on a real Mac yet. If something looks wrong, please [open an issue](https://github.com/Evenorchik/desktop-garland/issues).

On Linux and macOS the first run downloads Qt (about 80 MB) into `~/.local/share/garland`. After that the command is `garland`, or `~/.local/bin/garland` if that folder is not in your `PATH`.

### From source, any system

```sh
git clone https://github.com/Evenorchik/desktop-garland
cd desktop-garland
```

Then run `windows\garland.cmd` on Windows, or `unix/garland` on Linux and macOS.

## Four styles

| Classic | Swags |
|:---:|:---:|
| ![Classic](docs/classic.webp) | ![Swags](docs/swags.webp) |
| **Icicles** | **Frame** |
| ![Icicles](docs/icicles.webp) | ![Frame](docs/frame.webp) |

## The control box

<img align="right" width="330" src="docs/panel.png" alt="The control box: a black garland controller with a plug and a wall socket">

Click the bulb icon in the tray (on a Mac, in the menu bar), or just run `garland` again.

- **The round button** steps through the 8 light programs.
- **The plug** comes out of the socket when you click it, and the lights fade out.
- **Colours:** 7 sets, plus one of your own under the `+`.
- **Speed, Brightness, Bulb size** work for the whole garland.
- **Density, Length, Spread** set the shape. Each style remembers its own.
- **The switch** at the bottom starts the garland when you log in.

The box speaks English, Ukrainian and Russian and follows the language of your system.

<br clear="right">

## Command line

The words are the same on every system. On Windows write `garland\garland.cmd` instead of `garland`.

```sh
garland                                    # hang it up; if it is up, open the control box
garland stop                               # take it down
garland status                             # is it up?
garland --style icicles --colors warm      # works at the start and while it is up
garland --mode twinkle --length 70 --density 40
garland --colors "#ff2d95"
```

| Option | Values |
|---|---|
| `--style` | `classic` `swags` `icicles` `frame` |
| `--mode` | `all` `wave` `chase` `blend` `flash` `fade` `twinkle` `steady` |
| `--colors` | `multi` `warm` `cool` `redgreen` `red` `blue` `pink` or `#RRGGBB` |
| `--speed` `--brightness` `--size` | `0` to `100` |
| `--density` `--length` `--spread` | `0` to `100`, remembered for each style |
| `--lang` | `auto` `en` `ru` `uk` |

## Good to know

- Over a full-screen video or game the garland hides. On Linux under Wayland it notices only full-screen X11 apps.
- GNOME shows tray icons only with the AppIndicator extension. Without it, run `garland` again to open the control box.
- The garland itself never goes online. Only the download commands and the first run on Linux and macOS do.

## Remove it

Turn off the autostart switch in the control box first, if you used it. Then:

- **Windows:** `garland\garland.cmd stop`, then delete the `garland` folder and `%LOCALAPPDATA%\Garland`.
- **Linux:** `garland stop; rm -rf ~/.local/share/garland ~/.local/bin/garland ~/.config/garland`
- **macOS:** `garland stop; rm -rf ~/.local/share/garland ~/.local/bin/garland ~/Library/Application\ Support/Garland`

## How it is made

| | Code | Built with |
|---|---|---|
| Windows | [`windows/garland.ps1`](windows/garland.ps1) | PowerShell 5.1 and C#, both part of Windows |
| Linux, macOS | [`unix/garland.py`](unix/garland.py) | Python and Qt (PySide6) |

Each version is one readable file with no binaries. If it does not start, the reason is in `garland.log`: in `%LOCALAPPDATA%\Garland` on Windows, `~/.config/garland` on Linux, `~/Library/Application Support/Garland` on macOS. Please attach it when you [open an issue](https://github.com/Evenorchik/desktop-garland/issues).

[MIT license](LICENSE)
