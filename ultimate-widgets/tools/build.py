#!/usr/bin/env python3
"""Generates plugin.toml, translations/en.json, lib/catalog.luau and README.md from
tools/widgets.py and tools/README.template.md. Run it after adding a widget or changing a setting."""
import json, pathlib, re, sys
ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
from widgets import META, WIDGETS, CATEGORIES, PROGRAMS, SIZES

def toml(v):
    if isinstance(v, bool): return "true" if v else "false"
    if isinstance(v, (int, float)): return str(v)
    if isinstance(v, list): return "[" + ", ".join(toml(x) for x in v) + "]"
    return json.dumps(v, ensure_ascii=False)

SHORT = dict(small="S", medium="M", large="L", xlarge="XL", free="Free")

def lua(v):
    return json.dumps(v, ensure_ascii=False)

COMMON = [dict(key="accent", type="color", label="Accent color", default="primary", desc="Main color. The default follows the theme."),
          dict(key="show_title", type="bool", label="Show title", default=True, desc="Show the icon and name at the top.")]

out, tr = [], {"w": {}}
for k, v in META.items(): out.append(f"{k} = {toml(v)}")
for w in WIDGETS:
    wid = w["id"]
    assert (ROOT / f"{wid}.luau").exists(), f"missing {wid}.luau"
    assert w["cat"] in CATEGORIES, w
    code = (ROOT / f"{wid}.luau").read_text()
    out += ["", "[[desktop_widget]]", f'id = "{wid}"', f'entry = "{wid}.luau"']
    settings = [c for c in COMMON if not (c["key"] == "show_title" and ("K.show(" not in code or w["sizes"]))] + w["settings"]
    if w["sizes"]:
        settings.insert(0, dict(key="size", type="select", label="Size", default=w["default"], options=[(z, SIZES[z]) for z in w["sizes"]],
                                desc="Free grows with the list." if "free" in w["sizes"] else None))
    t = tr["w"].setdefault(wid, {})
    for s in settings:
        s = dict(s); key = s.pop("key"); base = f"w.{wid}.{key}"
        out += ["", "[[desktop_widget.setting]]", f'key = "{key}"', f'type = "{s["type"]}"', f'label_key = "{base}.label"']
        node = t[key] = {"label": s["label"]}
        if s.get("desc"):
            node["description"] = s["desc"]; out.append(f'description_key = "{base}.description"')
        out.append(f'default = {toml(s["default"])}')
        for k in ("min", "max", "step", "secret"):
            if k in s: out.append(f"{k} = {toml(s[k])}")
        if "options" in s:
            node["o"] = {}
            out.append("options = [")
            for value, label in s["options"]:
                slug = re.sub(r"\W+", "_", value)
                node["o"][slug] = label
                out.append(f'    {{ value = {toml(value)}, label_key = "{base}.o.{slug}" }},')
            out.append("]")
# The bar button that opens the gallery.
out += ["", "[[widget]]", 'id = "gallery-button"', 'entry = "gallery-button.luau"']
tr["button"] = {}
for key, kind, default, label, desc in (("glyph", "glyph", "layout-dashboard", "Icon", "Icon shown in the bar."),
                                        ("label", "string", "", "Label", "Text next to the icon. Hidden on vertical bars.")):
    tr["button"][key] = {"label": label, "description": desc}
    out += ["", "[[widget.setting]]", f'key = "{key}"', f'type = "{kind}"', f'label_key = "button.{key}.label"', f'description_key = "button.{key}.description"', f"default = {toml(default)}"]
for p in ("prompt", "gallery"):
    out += ["", "[[panel]]", f'id = "{p}"', f'entry = "{p}.luau"']
    out += (["width = 420", 'height = "content"', "max_height = 520", 'keyboard_focus = "exclusive"'] if p == "prompt"
            else ["width = 760", "height = 640"]) + ['placement = "floating"', 'position = "center"']
(ROOT / "plugin.toml").write_text("\n".join(out) + "\n")
(ROOT / "translations/en.json").write_text(json.dumps(tr, indent=2, ensure_ascii=False) + "\n")

cat = ["--!nonstrict", "-- What the gallery shows. Written by tools/build.py from tools/widgets.py.", "return {", "    categories = {"]
cat += [f"        {{ id = {lua(k)}, name = {lua(n)}, glyph = {lua(g)} }}," for k, (n, g) in CATEGORIES.items()]
cat += ["    },", "    widgets = {"]
cat += [f'        {{ id = {lua(w["id"])}, name = {lua(w["name"])}, cat = {lua(w["cat"])}, glyph = {lua(w["glyph"])}, desc = {lua(w["desc"])}' + (f', sizes = {{ {", ".join(lua(z) for z in w["sizes"])} }}' if w["sizes"] else "") + " }," for w in WIDGETS]
(ROOT / "lib/catalog.luau").write_text("\n".join(cat + ["    },", "}"]) + "\n")

table = []
for k, (n, _) in CATEGORIES.items():
    table += [f"### {n}", "", "| Widget | ID | What it does | Sizes | Needs |", "| --- | --- | --- | --- | --- |"]
    table += [f'| {w["name"]} | `{w["id"]}` | {w["desc"]} | {" ".join(SHORT[z] for z in w["sizes"])} | {w["needs"]} |' for w in WIDGETS if w["cat"] == k] + [""]

def shown(value):
    if isinstance(value, list): return ", ".join(f"`{v}`" for v in value) or "none"
    return f"`{toml(value)}`" if isinstance(value, bool) else f"`{value}`" if value != "" else "empty"

settings = []
for w in WIDGETS:
    if w["sizes"]:
        settings.append(f'| {w["name"]} | `size` | `{w["default"]}` | {", ".join(SIZES[z] for z in w["sizes"])} |')
    for s in w["settings"]:
        text = s["label"] + (f': {", ".join(o[1] for o in s["options"])}' if "options" in s else "")
        settings.append(f'| {w["name"]} | `{s["key"]}` | {shown(s["default"])} | {text}{". " + s["desc"] if s.get("desc") else ""} |'.replace("..", "."))
sized = [w["name"] for w in WIDGETS if w["sizes"]]
fill = {"count": str(len(WIDGETS)), "ids": ", ".join(f'`{w["id"]}`' for w in WIDGETS), "widgets": "\n".join(table).strip(), "settings": "\n".join(settings),
        "sized": ", ".join(sized[:-1]) + " and " + sized[-1], "programs": "\n".join(f'| {", ".join(f"`{p}`" for p in names)} | {use} |' for names, use in PROGRAMS)}
text = (ROOT / "tools/README.template.md").read_text()
for k, v in fill.items(): text = text.replace("{{" + k + "}}", v)
(ROOT / "README.md").write_text(text)
print(len(WIDGETS), "widgets")

# Glyph check: every glyph-looking literal must exist in the shell's icon font.
font = pathlib.Path("/usr/share/noctalia/assets/fonts/tabler.json")
if font.exists():
    known = set(json.loads(font.read_text()))
    known |= {"close"}
    bad = [(w["id"], w["glyph"]) for w in WIDGETS if w["glyph"] not in known] + [(k, g) for k, (_, g) in CATEGORIES.items() if g not in known]
    pat = re.compile(r'(?:K\.(?:show|empty|glyph|icon)\(|glyph = |K\.ask1?\("[^"]*", )((?:[^,()"]*?)"([a-z0-9-]+)"(?: or "([a-z0-9-]+)")?)')
    for f in list(ROOT.glob("*.luau")) + list(ROOT.glob("lib/*.luau")):
        for m in pat.finditer(f.read_text()):
            for g in (m[2], m[3]):
                if g and g not in known: bad.append((f.name, g))
    print("unknown glyphs:", bad or "none")
