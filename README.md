<div align="center">

<img src="docs/icon.png" width="128" alt="Crisp icon">

# Crisp (fork)

**A personal fork of [Crisp](https://github.com/didriksg/Crisp), the free menu bar app for every display control macOS hides.**

Sharp HiDPI scaling, DDC brightness, presets and virtual displays, plus brightness and mirroring changes of my own.

[![Platform](https://img.shields.io/badge/platform-macOS%2014%2B-blue)](#requirements)
[![License](https://img.shields.io/badge/license-MIT-3fb950)](LICENSE)
[![Upstream](https://img.shields.io/badge/upstream-didriksg%2FCrisp-2f81f7)](https://github.com/didriksg/Crisp)

</div>

---

> [!NOTE]
> This is not the official Crisp. The original app is by [Didrik Galteland](https://github.com/didriksg). Its releases, Homebrew cask and website ([crispmac.app](https://crispmac.app/)) all install upstream Crisp, not this fork. Problems with features this fork didn't change are best reported [upstream](https://github.com/didriksg/Crisp/issues).

Crisp is a lightweight, native macOS menu bar app for controlling external monitors, and a free, open-source alternative to BetterDisplay and Lunar. It adds what macOS leaves out: sharp HiDPI scaling on any monitor, real brightness and volume control over DDC, presets, display arrangement and virtual displays. This fork keeps all of that and changes the parts below.

## What's different in this fork

**Brightness**
- **Brightness in nits**: the panel's brightness bar and the on-screen brightness banner show the current brightness in nits. On the built-in display that's a live reading of what the panel gives, so it follows auto-brightness: on an XDR MacBook Pro with it on, 100% read 400 nits indoors and 1000 in direct sunlight. Other displays get an estimate from their rated peak. It's on by default; turn it off under Settings > Show Brightness in Nits.
- **Extra Brightness badge**: the brightness banner shows a small sun icon whenever you're above 100%.
- **Fewer brightness key presses**: ten from 0 to 100% instead of sixteen. Up to 25% they're macOS's own steps, for fine control when it's dim; above that, every other one. Option+Shift still moves in quarter steps. Volume keys are unchanged.
- **A 600-nit stop**: on the built-in with auto-brightness on, 100% is about 400 nits indoors, so 600 (what 100% gives with auto-brightness off) falls inside Extra Brightness. The brightness keys stop there, the banner shows a dot for it, and the slider has a notch that holds the thumb. In sunlight, or with auto-brightness off, 100% already gives 600 and the stop goes away.
- **Keeps auto-brightness sane**: macOS's *Automatically adjust brightness* learns from every brightness change, and the original app's smooth steps sent it about 25 changes per key press. Enough of them taught it to go nearly black in a normally lit room. The fork sends one change per press, faded by macOS the way its own keys are.
- **Extra Brightness works with auto-brightness off**: on XDR MacBooks, the default boost method adds no light while *Automatically adjust brightness* is off. The fork detects that and switches to a method that works either way. Advanced Settings tells you when auto-brightness is off.
- **Clearer two-display setups**:
  - Extra Brightness on the built-in shows as paused, not missing, while the built-in mirrors a monitor.
  - On an external monitor, the toggle warns that switching HDR blacks the screen out for a moment.
  - The combined brightness slider is off by default and stays hidden while *Sync External Brightness* already moves the displays together.

**Mirroring**
- **Mirror rows**: each display can copy another physical display, or show which displays are copying it.
- **Safer while mirroring**: when the built-in mirrors a monitor, Crisp no longer applies the built-in's resolution or Hide Notch Area changes. Before this fix, those changes landed on the monitor and could leave it at the wrong size and refresh rate. *Main Display* on a mirrored screen now ends mirroring first, then makes that screen the main one.

**Panel**
- Toggle rows with short explanations, Control Center–sized sliders, and a chevron under each display that opens its options.
- A button at the top right that opens every display's section, Settings and Tools at once (dropdowns inside stay closed) when everything is folded, or folds everything, dropdowns included, while anything is open.
- Image Adjustment starts out locked each time the menu opens, so a stray click can't change it. Click the lock at the end of its button row to make changes.
- An optional resolution slider under each display's brightness bar (Settings > Show Resolution Slider).
- A short welcome tour on first launch.

**App signing, without an Apple developer account**
- macOS forgets the brightness keys' Accessibility permission whenever an ad-hoc signed app is rebuilt. The fork can create a self-signed "Crisp Code Signing" certificate in your login keychain, from the welcome tour or Advanced Settings > App Signing, and sign each build with it. macOS then keeps the permission across updates. The script is [`scripts/crisp-signing.sh`](scripts/crisp-signing.sh). It needs no Apple ID, and the key never leaves your Mac.

**Removed**
- **Keep Awake** (and its managed-Mac setting).
- **The Sparkle auto-updater**: this fork never checks for or downloads updates. To update, download the latest release, or pull and rebuild.

Version numbers restart at 1.0.0 and don't follow upstream's.

## Install

Download [`Crisp.dmg`](https://github.com/aminealichaouche/crisp/releases/latest/download/Crisp.dmg) from the [latest release](https://github.com/aminealichaouche/crisp/releases/latest) and drag Crisp to Applications. GitHub Actions builds it from this repo whenever the version changes.

Releases aren't notarized: this fork has no Apple Developer account. So the first time you open Crisp, macOS blocks it. Choose **Open Anyway** in System Settings > Privacy & Security, and it opens normally after that.

Or build it yourself (needs Xcode, which the build uses for the Shortcuts actions):

```sh
git clone https://github.com/aminealichaouche/crisp.git
cd crisp
make install    # builds build/Crisp.app, copies it into /Applications, launches it
```

Some things to know:
- It uses upstream's bundle ID (`com.crisp.app`), so it **replaces an installed Crisp and keeps its settings**. Don't run both.
- For brightness keys, click **Set Up App Signing** in the welcome tour (or Advanced Settings > App Signing), then allow Crisp in System Settings > Privacy & Security > Accessibility. App Signing signs your copy with a certificate made on your Mac, so macOS remembers the permission. Click it again after installing a downloaded update. Once it's set up, copies you build yourself are signed automatically.

## Features

Everything from upstream Crisp, except Keep Awake:

- **Sharp, Retina-quality scaling on any display**: HiDPI resolutions that make external monitors crisp instead of blurry or tiny, set up automatically for 1440p and larger, always at the panel's full refresh rate
- **Smooth scaling**: set how large everything looks in small steps, far beyond the few sizes macOS offers
- **Brightness everywhere**: the real backlight of external monitors over DDC, plus software dimming where DDC isn't supported and below the hardware minimum. Brightness keys follow the pointer, all displays or a chosen few, or use shortcuts of your own
- **Extra Brightness**: push XDR MacBook panels and HDR monitors past 100% into their HDR headroom. It draws more power, and HDR video can look overblown while it's on
- **Volume**: monitor speaker volume over DDC, with a slider per display and the volume keys mapped to the monitor when it's your audio output
- **Presets**: save resolution, brightness, arrangement, image adjustment, HDR and which displays are on, then apply them with one click, from Shortcuts, or from `crispctl`
- **Shortcuts actions**: presets, brightness, HDR, Extra Brightness, image adjustment, input switching, and disconnecting or reconnecting displays
- **Display arrangement**: a drag-to-arrange canvas, main display switching, and a pointer that crosses edges where displays of different sizes don't line up
- **Disconnect displays**: turn physical displays off and on, remembered across sleep and reboot (Apple Silicon)
- **Input switching** over DDC, plus **system toggles** for Dark Mode, Night Shift and True Tone
- **Color**: ICC profile switching, XDR reference presets, HDR on/off per display, and image adjustment (gamma, contrast, gain, invert colors)
- **Virtual displays**: create HiDPI virtual screens
- **Extras**: a combined brightness slider, auto brightness that follows the built-in display, a toggle for macOS's own auto-brightness, notch hiding and launch at login

## Requirements

- macOS 14 (Sonoma) or later. On macOS 26 and later the panel uses the native Liquid Glass backdrop
- Xcode, to build it

## Permissions

- **Administrator password**: asked once per monitor, and only when you turn on smooth scaling. Smooth scaling installs a display override file into `/Library/Displays/Contents/Resources/Overrides`, which macOS protects. Regular HiDPI scaling and everything else need no password.
- **Accessibility** (System Settings > Privacy & Security > Accessibility): only needed for Brightness Keys, which send the keyboard brightness keys to other displays. Without it, the keys just control the built-in display as usual. With App Signing set up, the permission survives rebuilds.

## Languages

Crisp is translated into English, 简体中文 and 繁體中文. Text added by this fork is English only for now.

## Automation

Crisp includes `crispctl`, a command-line tool for the same controls. The Command Line Tool switch in Settings links it into `/usr/local/bin`; it also lives at `Crisp.app/Contents/MacOS/crispctl`. Crisp must be running.

```sh
crispctl display list                  # JSON, with each display's id and uuid
crispctl brightness set <display> 40
crispctl display toggle <display>      # for a KVM desk or a button
crispctl preset apply Night
```

`crispctl help` lists every command. `crispctl skill install claude` (or `codex`) adds a skill so an AI agent can drive it.

## Building

```sh
make app        # build/Crisp.app, without installing it
make install    # build, copy into /Applications, launch
make test       # unit tests
./dev.sh        # fast edit-compile-run loop for an installed copy
```

To work in Xcode, run `brew install xcodegen && xcodegen generate`, then open `Crisp.xcodeproj`. For details, see [docs/BUILDING.md](docs/BUILDING.md).

## Credits

- **[Crisp](https://github.com/didriksg/Crisp)** by Didrik Galteland. This fork is based on it, and nearly all the code is his. If the app is useful to you, consider supporting the original author: [GitHub Sponsors](https://github.com/sponsors/didriksg), [Ko-fi](https://ko-fi.com/didriksg).
- **[FreeDisplay](https://github.com/huberdf/FreeDisplay)**, which Crisp itself began as a fork of.

## License

[MIT](LICENSE), the same as upstream. The original copyright notice is kept as is. Portions derived from FreeDisplay remain available under its MIT terms, reproduced in [ACKNOWLEDGMENTS.md](ACKNOWLEDGMENTS.md).
