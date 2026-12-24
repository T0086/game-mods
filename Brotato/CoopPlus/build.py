import os, json, zipfile

BASE = os.path.dirname(os.path.abspath(__file__))
MOD_DIR = os.path.join(BASE, "mods-unpacked", "Brotato-CoopPlus")
manifest = json.load(open(os.path.join(MOD_DIR, "manifest.json"), encoding="utf-8"))
ver = manifest["version_number"]
dist = os.path.join(BASE, "dist")
os.makedirs(dist, exist_ok=True)
zpath = os.path.join(dist, "Brotato-CoopPlus-v%s.zip" % ver)
if os.path.exists(zpath):
    os.remove(zpath)
with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as z:
    for root, _dirs, files in os.walk(MOD_DIR):
        for fn in files:
            p = os.path.join(root, fn)
            rel = os.path.relpath(p, BASE).replace("\\", "/")
            z.write(p, rel)
print("built", zpath, os.path.getsize(zpath))
