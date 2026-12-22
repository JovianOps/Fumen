"""Makes the demo ready to open: builds the palace and copies the Fumen addon into the Godot project.

Usage: python demo/setup.py      (needs numpy)
"""
import hashlib
import shutil
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
ADDON = HERE / "godot" / "addons" / "fumen"

subprocess.run([sys.executable, HERE / "make_palace.py", HERE / "godot" / "palace"], check=True)
shutil.copytree(HERE.parent / "engines" / "godot" / "addons" / "fumen", ADDON, dirs_exist_ok=True)
# Godot does not reimport a shader when only a file it includes changed, so stamp each one with their contents.
SHADERS = ADDON / "shaders"
stamp = hashlib.md5(b"".join(f.read_bytes() for f in sorted(SHADERS.rglob("*.h")))).hexdigest()
for shader in SHADERS.glob("*.glsl"):
    shader.write_text(shader.read_text(encoding="utf-8") + f"\n// includes {stamp}\n", encoding="utf-8")
print("Ready. Open demo/godot in Godot 4.8 and press F5.")
