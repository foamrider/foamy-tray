# Foamy Tray

Shows the whole active system tray in Omarchy Quattro, without a drawer or
pin/hide controls. App menus and nested submenus remain available.

![Foamy Tray with an app menu open](preview.png)

## Install

```sh
omarchy plugin add https://github.com/foamrider/foamy-tray.git --enable
```

Remove the stock tray widget (or any other tray) from the bar layout, so icons
don't show twice. Supports horizontal and vertical bars on Omarchy 4.5. Apps
marked passive do not appear.

Widgets in `bar.layout.tray` stay visible beside the application icons,
without a drawer. They remain visible even when no applications have tray
icons, and dragging a bar widget reveals a drop target when the section is
empty. The bar's open-panel mark sits under the icon whose menu is open.

## Use

- Left-click runs the app's default action; right-click opens its menu
  (an app without a menu ignores it); middle-click runs its secondary
  action; scrolling is passed to the app.
- Steam, Remmina and ChatGPT are drawn with theme-aware Omarchy font glyphs
  and open their menus on left-click. Cloudflare WARP also opens its menu on
  left-click. Spotify ignores the default action, so left-click brings its
  window back instead: it focuses the window, or, when Spotify is hidden to
  the tray, uses its **Show Spotify** menu entry. These apps are recognised by their tray item id or title (never
  by the tooltip, which apps change freely); every other app keeps its own
  icon and click behaviour.
- Symbolic icons and WARP's white icons follow the bar foreground in light
  and dark themes. WARP keeps its connection-state shapes and shows its
  notifications as a dot in the theme's urgent colour.
- Tray icons are the app's in-memory images, icon names from your icon
  themes, or files the app names by their full path, as WARP does. Opening
  a FIFO or a device file that an app chose could stall the shell, so the
  shell opens such a file only when the file, the folders above it and
  what Qt might open beside it belong to root and only root may write
  them. A check in a separate process, which does not open the file, must
  find a regular file of at most 256 KiB that everyone may read, owned by
  root and not writable by its group or others, every folder above it up
  to `/` owned by root and not writable by its group or others, and no
  symbolic link on the way; the same holds for the `@2x` … `@9x` names
  that Qt also loads on a scaled screen, where they exist. Icons installed
  by a package, such as WARP's under `/usr/lib/warp`, pass. A file under
  your home or `/tmp` does not, nor does a path with a character other
  than letters, digits and `. _ + @ -`, a `.` or `..` part, more than 24
  parts or more than 1024 characters. Nothing under `/sys`, `/proc` or
  `/dev` passes either: those files belong to root but are kernel
  attributes and devices, and reading one can block or wake a device.
  Until the check answers, and for a
  file that fails it, the slot is empty but still takes clicks. So is the
  slot of an app that names its icon only in its own icon directory, and
  an app drawn as a glyph gets no check. Quickshell itself still opens
  such files for an app that sets an overlay icon. The `glyphs` setting
  can draw a glyph in any slot.

### Menus

Menus use the foamy card: a 1px border, corners at twice Hyprland's
`decoration:rounding` (zero keeps them square), and the menu grows to the
screen's height before it scrolls. Submenus open inside the card, with a
pinned back row.

| Key | Action |
|---|---|
| Up/Down or `k`/`j` | Move the cursor |
| Right or `l` | Open the submenu under the cursor |
| Left or `h` | Back to the parent menu |
| Enter or Space | Run the entry (or open its submenu) |
| Esc | Back one level; closes the menu at the top level |
| Tab / Shift-Tab | Open the next / previous app's menu |

Hovering with the pointer moves the same cursor, so one row is lit at a time.
A row the keys moved the cursor to has a thin accent border; moving the
pointer takes the cursor back without it.
Menu entry icons are the app's in-memory images or icon names from your icon
themes. An entry that names its icon by a file path, or only in the app's own
icon directory, shows no icon: opening a file the app chose could stall the
shell.
Keys reach the menu once Hyprland gives the card keyboard focus (the card
holds a Hyprland focus grab while open, like the stock tray menu). Right to
left languages mirror the menu.

## Settings

There is no settings panel. One optional key on the tray's entry in
`~/.config/omarchy/shell.json` replaces app icons with font glyphs:

```json
{ "id": "foamy.tray", "glyphs": { "spotify": "\uf1bc" } }
```

`glyphs` maps an app name to a glyph from the bar font (any Nerd Font
glyph). Names match the tray item's id or title the same way the built-in
special cases do (so `spotify` matches Spotify's `spotify-client`). The
glyph is drawn in the bar's foreground colour, so it follows light and dark
themes. It takes the place of a built-in glyph, and it changes only the
icon, not what a click does.

## Development

```sh
mise install              # the pinned linters and formatters (once)
tests/validate.sh         # linters, formatters, kit checks, then tests/suite.sh
tests/validate.sh --ci    # what CI runs: no Quickshell, no Omarchy host
tests/suite.sh [--fast]   # the tests alone; --fast skips the runtime test
node tests/tray-model.test.js
node tests/i18n.test.js
bash tests/kit-check.sh
python3 -I tests/runtime.py [--shots DIR] [--theme light]
omarchy plugin validate .
```

`tests/runtime.py` loads the host's real bar from the installed Omarchy 4.5
shell (`/usr/share/omarchy/shell`; set `FOAMY_HOST_45` to use another tree)
offscreen, in temporary HOME and XDG directories, with the bar's window
swapped for an offscreen one. Nine synthetic
apps on the harness's private D-Bus session provide tray items and
menus (five have none), so the desktop's own tray is never seen or touched, and no host script
runs. A stand-in for `stat` shows one folder of the run as owned by root,
as the test can't make files that root owns. It checks the 4.5 tray-section hooks in all four bar positions, the
mouse buttons and hover on an icon, the `glyphs` setting, the menu's
keyboard model, mouse clicks on its rows, a menu that stays open, with its
card and the bar's mark on its icon, while other apps come and go and
widgets beside or in the tray resize, a menu opened on another icon while
the closed card still fades out,
long menus that keep the cursor in view and reopen at the top, and app
data the tray must bound: an oversized tooltip, a multi-line menu label,
a label with markup, menu and tray icons that name FIFOs (by path and
through the app's icon directory) while in-memory tray icons are still
drawn, the icon file of an app drawn as a glyph (a FIFO, never opened
or checked), a tray icon named by its path (a PNG in a folder you own
stays empty; a PNG only root can change is drawn, with no load failure
in the log; a symbolic link, a folder, a file over 256 KiB, a PNG with a
FIFO at its `@2x` name and a file swapped for a FIFO after the app
stopped naming it stay empty; a check held while its file leaves and
comes back counts for nothing; one app that keeps naming new files does
not keep another app waiting; a check that times out, is killed by a
signal, prints too much or cannot start is logged and refused, and the
next file is still checked), WARP's
connection icon in place of its attention icon, a bar built while apps
name icon files, an app whose icon goes away while its menu is
open, and right-click on an app without a menu. `--shots DIR` saves screenshots.

Test dependencies: `node`, `python`, `python-dbus`, `python-gobject`,
`python-pillow` (screenshots only), `dbus` (`dbus-daemon`), `quickshell`,
and a [foamy-kit](https://github.com/foamrider/foamy-kit) checkout at
`~/GitHub/Personal/foamy-kit` (or `FOAMY_KIT`, 0.2.0 or later) for the offscreen harness. Its
`preview/render.py` renders the mock menus in `preview/Preview.qml`;
`preview.png` is the top right of `menu-cursor-screen.png` from
`tests/runtime.py --shots DIR`.

Shared parts (popup card, cursor, tokens, icons, translations) come from
foamy-kit as stamped copies in `kit/`. Don't edit them here: change foamy-kit
and run its `sync.sh`.

## Remove

```sh
omarchy plugin remove foamy.tray
```

Restore the stock tray through the bar settings if needed. Applications keep
running; removing this widget does not quit or uninstall them.

Omarchy manages the plugin entry in `shell.json`. Packages and data outside
the plugin directory are retained unless you remove them separately.

## License

Licensed under [MIT](LICENSE), with [Omarchy attribution](LICENSE-OMARCHY).
Shared foamy-kit parts are MIT; icons are Lucide (ISC, `kit/LICENSE-LUCIDE`).
Provided **as is**, without warranty or guaranteed support. Use at your own risk.

Application names, tooltips, and tray menus come from their applications;
those applications control their language. The tray's own text follows the
Omarchy language (English and Norwegian included).
