"""The phone draws what the menu bar draws: every kind, colour and icon of Sources/PanelModel.swift must exist on the page.
python3 mobile/test_panel.py path/to/JarvisSwitch"""
import json, pathlib, re, subprocess, sys
web = pathlib.Path(__file__).parent / "web"
js, css = (web / "app.js").read_text(), (web / "styles.css").read_text()
panel = json.loads(subprocess.run([sys.argv[1], "--panel-samples"], capture_output=True, check=True).stdout)
kinds = set(re.findall(r"^  (\w+): \(", js[js.index("const kinds"):js.index("function draw(")], re.M))
light, dark = css.split("@media (prefers-color-scheme: dark)", 1)
problems = [f"app.js cannot draw {k}" for k in set(panel["kinds"]) - kinds]
problems += [f"styles.css has no colour {t}" for t in panel["tints"] if f"--{t}:" not in light]
used = set()
def walk(x):
    if isinstance(x, dict):
        if isinstance(x.get("icon"), str): used.add(x["icon"])
        for v in x.values(): walk(v)
    elif isinstance(x, list):
        for v in x: walk(v)
walk(panel["samples"])
source = (web.parents[1] / "Sources/PanelModel.swift").read_text()
used |= {m for m in re.findall(r'icon: [^\n]*?"([a-z0-9.]+)"', source)}
problems += [f"panelIcons misses {i}" for i in used - set(panel["icons"])]
print("\n".join(problems) or f"phone and menu bar match: {len(panel['kinds'])} kinds, {len(panel['tints'])} colours, {len(panel['icons'])} icons")
sys.exit(bool(problems))
