# Foamy Tray

Shows the whole active system tray in Omarchy Quattro, without a drawer or
pin/hide controls. App menus and nested submenus remain available.

![Foamy Tray with an app menu open](preview.png)

## Install

```sh
omarchy plugin add https://github.com/foamrider/foamy-tray.git --enable
```

Remove the stock tray widget (or any other tray) from the bar layout, so icons
don't show twice. Supports horizontal and vertical bars on Omarchy 4.5 and
4.6. Apps marked passive do not appear.

Widgets in `bar.layout.tray` stay visible beside the application icons,
without a drawer. They remain visible even when no applications have tray
icons, and dragging a bar widget reveals a drop target when the section is
empty. The bar's open-panel mark sits under the icon whose menu is open.

## Use

- Left-click runs the app's default action; right-click opens its menu;
  middle-click runs its secondary action; scrolling is passed to the app.
  For a menu-only tray item, left-click opens its menu too. An app that
  draws its own menu, such as a Windows app under Wine, uses a bounded lookup on Omarchy 4.6 to open its menu at the pointer.
  Foamy checks up to 64 tray registrations and requests at most 16 IDs at a
  time. The lookup uses the session bus and creates no temporary files. A newer tray action or closing the tray cancels a pending
  lookup. Repeated clicks for the same pending menu start one lookup.
  The lookup has a 10-second deadline. Omarchy 4.5 supports exported menus.
- Steam, Remmina and ChatGPT use theme-aware Omarchy font glyphs when no
  artwork is available. Left-click opens their menus. Cloudflare WARP also opens its menu on
  left-click. Spotify ignores the default action, so left-click brings its
  window back instead: it focuses the window, or, when Spotify is hidden to
  the tray, uses **Show Spotify** if it is on the first menu page. You can
  open later pages with a right-click. These apps are recognised by their tray item id or title (never
  by the tooltip, which apps change freely); other apps keep their default click behaviour.
- Symbolic icons follow the bar foreground. For Cloudflare WARP, the tray
  draws the connected or disconnected tray image from the installed WARP
  package. With software rendering, a small dark surface keeps the original
  white cloud and gray disconnected artwork readable on light bars. An
  urgent-colour dot marks a notification. If its packaged artwork
  is unavailable, the Cloudflare glyph shows a minus when disconnected.
- A configured `glyphs` override wins. Otherwise the tray displays the app’s
  installed theme icon or its in-memory artwork. When Quickshell supplies a
  deferred icon or a client filename, Foamy reads the app’s native
  `IconPixmap` on the session bus using Omarchy’s existing `python-dbus`
  package. This preserves colour and transparency when apps such as Discord
  and 1Password change their icons. A status change can select the app’s
  attention artwork. The last frame stays visible during refresh. All monitors
  share one bounded reader.
- Foamy never opens an app-supplied image path. For missing or invalid pixmaps
  it keeps the theme icon matching a deferred item’s ID, then its fallback
  glyph if available. An item with only a client filename keeps its clickable slot.

### Menus

Menus use the foamy card: a 1px border, corners at twice Hyprland's
`decoration:rounding` (zero keeps them square), and the menu grows to the
screen's height before it scrolls. Submenus open inside the card, with a
pinned back row. A page holds up to 64 entries. Use Previous or Next to reach
the rest. Menus can open eight levels deep. At that limit the card marks
deeper submenu entries and you can still use the other actions.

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

`tests/runtime.py` loads the real bar from each Omarchy shell selected by foamy-kit
offscreen, in temporary HOME and XDG directories, with the bar's window
swapped for an offscreen one. Eleven synthetic
apps on the harness's private D-Bus session provide tray items and
menus, so the desktop's own tray is never seen or touched, and no host script
runs. The test exercises all four bar positions, tray-section layout and
dragging, mouse actions, tooltips, glyph settings, keyboard navigation,
scrolling, and popup anchoring as apps and neighbouring widgets change.
A test helper can delay its private-bus call while
clicks, dismissal or widget removal replace it. The fixture also exercises
helper failure, timeout and a missing helper (Omarchy 4.5). Set `FOAMY_HOST_45` or `FOAMY_HOST_46`
to the matching release’s shell directory to test another installation.
It checks long and multiline text, trusted menu image data, theme icons,
WARP's four states, simultaneous native artwork across two widgets, Discord’s
changing pixels and glyph override, and fallback for invalid pixmaps.
An inotify watch detects opens of ordinary client PNGs by path or through
the client's icon directory. `--shots DIR` saves screenshots.

Test dependencies: Noto Sans (the offscreen Qt icon theme), `node`, `python`, `python-dbus`, `python-gobject`,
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
