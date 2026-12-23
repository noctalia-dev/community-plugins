# Clckwrd

A desktop widget that shows the time in words, such as "It is precisely twenty to nine.",
using the [`clckwrd`](https://github.com/VuiMuich/clckwrd) command line tool.

## Plugin

| Field | Value |
| --- | --- |
| ID | `vuimuich/clckwrd` |
| Entries | Desktop widget: `clock` |

## Requirements

Install `clckwrd` on `PATH`, either with Cargo:

```sh
git clone https://github.com/VuiMuich/clckwrd
cd clckwrd
cargo install --path .
mkdir -p ~/.config/clckwrd/templates
cp time-in-words-templates/*.ron ~/.config/clckwrd/templates/
```

or with Nix:

```sh
nix profile install github:VuiMuich/clckwrd
```

The Nix package installs its templates to `share/clckwrd/templates`. To use them, set
**Template directory** to that folder (for `nix profile`:
`~/.nix-profile/share/clckwrd/templates`).

## Usage

1. Open the desktop widget editor:

   ```sh
   noctalia msg desktop-widgets-toggle-edit
   ```

2. Add the **Clckwrd** widget, then position and resize it.
3. In the widget settings, pick a template with the file button, or type its name
   (for example `de_1`).

Each widget has its own template and appearance, so you can show several languages at once.

## Settings

### Plugin

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `command` | `string` | `clckwrd` | Command to run. Use a full path if `clckwrd` is not on `PATH`. |
| `template_dir` | `folder` | empty | Folder searched for template names. Empty means `$XDG_CONFIG_HOME/clckwrd/templates`. |

### Widget

| Setting | Type | Default | Description |
| --- | --- | --- | --- |
| `template` | `file` | empty | A `.ron` file, or the name of one in the template folder. Empty means the built-in English template. |
| `font_size` | `int` | `32` | Font size. |
| `color` | `color` | `on_surface` | Text color. |
| `typeface` | `string` | empty | Installed font family, as listed by `fc-list : family`. Empty means the shell font. |
| `font_weight` | `select` | `normal` | `thin`, `normal`, `bold` or `heavy`. |

## Notes

- Each widget keeps one `clckwrd` process running and shows every line it prints.
- The process starts one second after the widget is created, so that typing in the
  settings does not launch it on every keystroke.
- A template that cannot be found is logged, and the built-in template is used instead.
- The file picker does not open in the template folder by default.