# Vishot

Menu-bar screenshot tool for macOS 14+ with vi-style keyboard selection.
No editor after capture unless you ask for it (`e`).

## Build & run

    ./build-app.sh && open build/Vishot.app

First capture asks for Screen Recording permission
(System Settings → Privacy & Security → Screen & System Audio Recording).

## Hotkeys

| Key | Action |
|---|---|
| ⌘⇧4 / hyper+4 | Area capture (vi overlay) |
| ⌘⇧3 / hyper+3 | Capture screen under mouse → default action |

## Overlay keys

| Key | Action |
|---|---|
| `h j k l` / arrows | move 20pt (pointer follows) |
| ⇧arrows | move 50pt |
| hold `s` + move | slow: 1 pixel |
| hold `f` + move | fast: 50pt |
| ⌥ + move | move 1 pixel |
| `5l` | counts |
| `0` `$` `gg` `G` | left / right / top / bottom edge |
| `c` | center |
| `v` / space | start / end selection (VISUAL) |
| `o` | jump to other corner |
| `a` | select whole screen |
| `y` | copy |
| `w` | save to folder |
| `e` | open in Preview (Markup editor) |
| ⏎ | default action (menu: copy / save / both) |
| `?` | toggle help |
| esc / `q` / right-click | cancel |

With no selection, `y` `w` `e` ⏎ act on the whole screen. Mouse drag works too
and runs the default action on release.

## Config

`~/.config/vishot/config.toml` (created on first launch, applied live, menu → Edit Config File…):

```toml
save_dir = "~/Pictures/Vishot"   # where captures are saved
always_save = true               # save every capture, whatever key finished it
after_capture = "copy"           # ⏎ / mouse / ⌘⇧3: "copy", "save" or "copyAndSave"
```

Menu changes are written back to this file.

## License

MIT, see [LICENSE](LICENSE).
