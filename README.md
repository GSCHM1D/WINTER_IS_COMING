# ❄︎ WinterIsComing ❄︎

A little snowfall for your desktop, on Mac, Windows and Linux ☃️

Snow drifts down and settles on your windows, the Dock and the taskbar. Roll it into snowballs, stack them into a snowman, and hang some fairy lights while you're at it.

<!-- ![demo](docs/demo.gif) -->

## 🎁 Download

| | |
|---|---|
| **Mac** | [WinterIsComing-mac-v1.1.zip](https://github.com/yike-shi/WINTER_IS_COMING/releases/tag/v1.1) · unzip, move it to Applications, open it |
| **Windows** (beta) | [WinterIsComing-windows-v0.1-beta.zip](https://github.com/yike-shi/WINTER_IS_COMING/releases/tag/windows-v0.1) · unzip, open `WinterIsComing.exe` |
| **Linux** (beta) | runs from the code, see [Linux version](#-linux-version-beta) below |

On the release page, grab the zip with the app's name (not the "Source code" ones).

**The first time you open it**, your computer may stop it, because the app isn't signed with a paid developer account yet:

- **Mac**: click **Done**, then go to **System Settings → Privacy & Security** and click **Open Anyway**. Just once, and you're all set.
- **Windows**: click **More info → Run anyway**.

Don't worry, the app never connects to the internet, and all of its code is right here 💙

## ✨ What you can do

- **Watch it snow**: flakes drift down in three soft layers and pile up on your windows
- **Drag a window**: the snow on top slides right off
- **Roll a snowball**: move your mouse sideways over the snow, no clicking needed
- **Push it**: roll one snowball into another and give it a nudge
- **Carry it**: hold the left mouse button on a snowball and take it anywhere
- **Build a snowman**: stack three snowballs, and he gets a carrot nose and a red scarf ⛄
- **Keep your snowy scene**: covering a window hides its snow and decorations without deleting them. They reappear when the window is uncovered; hidden surfaces receive no fresh snow.
- **Snowfall Off**: choose **Snow Amount → Off** to stop live snowfall while snowballs, children, Santa, lights and ice keep working. Existing snow stays. **Pause Snow** still pauses the whole scene.
- **Lower rendering load**: the overlay uses 30 fps for normal animation and 15 fps when quiet, raising the rate for direct dragging/rolling. Unchanged window geometry, snow masks and light coverage are reused instead of rebuilt every frame. Rendering still stops during screen sleep and locking.
- **Children playing (Mac)**: enable **Kinder 🧒** in the ❄︎ menu. Children appear on snowy window tops, scoop and pack snowballs, and throw them along gravity-driven arcs, including across windows. About one in five throws aims to hit: the child tumbles over, gets up and wipes snow off their face. Misses burst into snow heaps. Everyone pauses to watch Santa. A landed gift has a 50% chance of attracting the nearest child on that same window; they run over, open it and continue playing from there. Empty windows never attract a child from another window.
- **Icicles (Mac)**: choose **Icicles 🧊 → Off / Light / Medium / Heavy** in the ❄︎ menu. Wet, translucent patches gradually grow into glassy icicles in small groups beneath the snow along the top of windows, hanging into the window. Click to shatter them; fragments collect on the lower window rim and gradually turn into snow that falls onto the next window top, the Dock or the ground. This is independent of the snowfall setting, and snow on the rounded window corners stays in place. **Clear Snow** also removes ice and fragments.
- **Rounded window corners (Mac)**: snow follows the rounded edges of your windows and stays settled along the curves.
- **Santa flights (Mac)**: enable **Santa 🎅** in the ❄︎ menu. Santa and three animated reindeer fly from left to right in front of your windows, with swaying reins and a gently rising and falling sleigh. Flights arrive at random intervals, at least ten seconds apart; 80% fly in the upper screen half. All four gift colors can be selected at random. One or two spinning presents fall from each sleigh and settle on window tops or the ground. Existing snow covers up to their lower fifth on landing; fresh snowfall gradually buries them. Switch Santa off to stop flights; **Clear Snow** also clears presents.
- **Christmas trees (Mac)**: add one from the ❄︎ menu to a free spot on the highest window. Drag to move it and double-click to toggle its lights. Actual flake impacts build connected snow pillows across all front branch tiers and edges, with random local differences in thickness; ground snow also covers the base of standing trees; loaded branch sides droop independently and shed snow onto the surface below; a fall of two tree heights onto the ground topples them, and fresh snowfall builds real ground snow that covers their flattened branches from below. Buried trees stay intact beneath the snow. If there is no free spot on the highest window, no tree is added. **Clear Snow** also removes trees.
- **Hang fairy lights**: turn them on from the menu and watch them swing into place

Everything else lives in the ❄︎ menu: in the menu bar on Mac, in the system tray on Windows (click **^** if you don't see it). Pause, change how much snow falls, clear it, or peek at how to play again.

On Mac, for snow on the Dock too, allow **WinterIsComing** in System Settings → Privacy & Security → Accessibility.

## 🛠️ Build it yourself

**Mac** (needs `swiftc`; run `xcode-select --install` if you don't have it)

```sh
git clone https://github.com/yike-shi/WINTER_IS_COMING.git
cd WINTER_IS_COMING
zsh build.sh            # run it
zsh make_app.sh 1.0     # or package it as an .app
```

**Windows** (needs the [.NET 8 SDK](https://dotnet.microsoft.com/download))

```sh
cd WINTER_IS_COMING/windows
dotnet run -c Release
```

## 🐧 Linux version (beta)

Snow falls on your desktop and piles up on your windows and along the bottom of the screen, and dragging a window still sends it sliding off. Snowballs, snowmen and fairy lights aren't here yet.

It works best on **X11**. On Wayland the snow still falls, but it can't see your windows, so it won't pile up on them.

**1. Install what it needs**

```sh
# Ubuntu / Debian
sudo apt install python3 python3-gi python3-gi-cairo gir1.2-gtk-3.0 python3-xlib

# Fedora
sudo dnf install python3 python3-gobject python3-cairo gtk3 python3-xlib

# Arch
sudo pacman -S python gtk3 python-gobject python-cairo python-xlib
```

**2. Run it** from the project folder

```sh
python3 linux/winter_snow/main.py --snow medium
```

There's no tray icon on Linux. Instead, a small control window lets you pause, change the amount of snow, clear it or quit, and so do the keys `p`, `1` `2` `3`, `c` and `q`.

Something looks off? `python3 linux/winter_snow/main.py --diagnose` checks your setup without opening a window.

The Linux version was made by [@YuvrajVerma09arch](https://github.com/YuvrajVerma09arch) in [#12](https://github.com/yike-shi/WINTER_IS_COMING/pull/12). Thank you for bringing the snow to Linux 🐧💙

## 🎨 Make it yours

Every setting lives at the top of `WinterIsComing.swift` and `windows/Program.cs`: how much snow falls, how fast, how big a snowball can grow. Change a number and run it again.

## 💙 License

[MIT](LICENSE) · Made with 💙 and a little help from Claude
