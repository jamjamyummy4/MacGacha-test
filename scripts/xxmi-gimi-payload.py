#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
"""Stage the Genshin Impact (GIMI) payload directory for xxmi-package.py.

Copies the tagged GIMI-Package `GIMI/` tree (`Core/`, `ShaderFixes/`,
`d3dx.ini`) and the shared XXMI core `d3d11.dll` and `d3dcompiler_47.dll` into
an empty output directory, then applies MacGacha's one D3DMetal compatibility
edit:

TexFx's diffuse pixel-shader patch declares and writes a seventh render-target
output (`o6`) for its red-channel (partial) transparency pass. The same shader
also runs in the game's normal pass, where only `o0`-`o5` are bound; on Windows
the `o6` write is dropped there, but under D3DMetal the game crashes the moment
the world first renders. The edit keeps the feature without `o6`: the shader
collects the four `o6` values in a temporary register and, only during TexFx's
own transparency pass, writes them to `o2` (declared by every matched shader
and unused by TexFx's composite there). TransparencyDriver.ini binds the `o6`
copy (`ResourceFakeo6.F`/`.B`) to `o2` for that pass instead of the `o2` copy,
so the composite reads the same data as before. The game's normal pass never
writes `o2` differently.

`Core/auto_update.xcmd` (an XXMI Launcher update script) is not staged. The
result is verified against compat/xxmi/gimi-source-pins.json by the packager.
"""

from __future__ import annotations

import argparse
import re
import shutil
import sys
from pathlib import Path

TEXFX = Path("Core/GIMI/Libraries/TexFx/hic_sunt_dracones")
DIFFUSE_REGEX = TEXFX / "DiffusePixelShaderRegex.ini"
TRANSPARENCY_DRIVER = TEXFX / "TransparencyDriver.ini"
NOTE = "; MacGacha (D3DMetal): o6 is carried in a temp and written to o2, see xxmi-gimi-payload.py"
INIT_O6 = "mov ${fakeo6}.xyzw, l(0.000000, 0.000000, 0.000000, 0.000000)\\n"
WRITE_O6 = (
    "; MacGacha (D3DMetal): only in TexFx's transparency pass (x70 < -1), o2 carries o6\n"
    "ld_indexable(texture1d)(float,float,float,float) ${ini70}.xyzw, l(70,0), t120.xyzw\\n\n"
    "lt ${msg}.y, ${ini70}.x, l(-1.000000)\\n\n"
    "if_nz ${msg}.y\\n\n"
    "    mov o2.xyzw, ${fakeo6}.xyzw\\n\n"
    "endif\\n\n"
)


class StageError(RuntimeError):
    pass


def _replace(text: str, old: str, new: str, count: int, what: str) -> str:
    found = text.count(old)
    if found != count:
        raise StageError(f"expected {count} {what}, found {found}")
    return text.replace(old, new)


def reroute_texfx_o6(payload: Path) -> None:
    path = payload / DIFFUSE_REGEX
    text = path.read_text(encoding="utf-8-sig")
    text = _replace(text, "\ntemps = msg ini69 ini70 tex69 dim storage r0 r1 r2 texcoord\n",
        "\ntemps = msg ini69 ini70 tex69 dim storage r0 r1 r2 texcoord fakeo6\n", 1, "TexFx temps line")
    text = _replace(text, "\ndcl_output o6.xyzw\n", "\n" + NOTE + "\n; dcl_output o6.xyzw\n", 1,
        "TexFx o6 declaration")
    text = _replace(text, "\n; EXPERIMENTAL\n", "\n; EXPERIMENTAL\n" + INIT_O6 + "\n", 1,
        "TexFx experimental block")
    writes = re.compile(r"(?m)^(\s*)mov o6\.([xyzw]), ")
    text, count = writes.subn(lambda m: f"{m.group(1)}mov ${{fakeo6}}.{m.group(2)}, ", text)
    if count != 6:
        raise StageError(f"expected 6 TexFx o6 writes, found {count}")
    head, sep, tail = text.rpartition("\nret\n")
    if not sep or "ShaderRegexDiffuseTransparency.Pattern.Replace" not in head:
        raise StageError("TexFx replacement does not end with ret")
    text = head + "\n" + WRITE_O6 + "ret\n" + tail
    if re.search(r"(?m)^[^;\n]*\bo6\.", text):
        raise StageError("TexFx diffuse regex still writes o6")
    path.write_text(text, encoding="utf-8", newline="")

    path = payload / TRANSPARENCY_DRIVER
    text = path.read_text(encoding="utf-8-sig")
    for side in ("F", "B"):
        text = _replace(text, f"\no2 = ref ResourceFakeo2.{side}\n", f"\no2 = ref ResourceFakeo6.{side}\n", 1,
            f"TexFx o2 binding ({side})")
        text = _replace(text, f"\no6 = ref ResourceFakeo6.{side}\n",
            f"\n{NOTE}\n; o6 = ref ResourceFakeo6.{side}\n", 1, f"TexFx o6 binding ({side})")
    path.write_text(text, encoding="utf-8", newline="")


def stage(gimi_dir: Path, core_dir: Path, output: Path) -> None:
    for name in ("Core", "ShaderFixes", "d3dx.ini"):
        if not (gimi_dir / name).exists():
            raise StageError(f"GIMI source is missing {name}: {gimi_dir}")
    for name in ("d3d11.dll", "d3dcompiler_47.dll"):
        if not (core_dir / name).is_file():
            raise StageError(f"shared core is missing {name}: {core_dir}")
    if output.exists() and any(output.iterdir()):
        raise StageError(f"output directory is not empty: {output}")
    output.mkdir(parents=True, exist_ok=True)
    shutil.copytree(gimi_dir / "Core", output / "Core", symlinks=False)
    shutil.copytree(gimi_dir / "ShaderFixes", output / "ShaderFixes", symlinks=False)
    shutil.copy2(gimi_dir / "d3dx.ini", output / "d3dx.ini")
    (output / "Core" / "auto_update.xcmd").unlink(missing_ok=True)
    for name in ("d3d11.dll", "d3dcompiler_47.dll"):
        shutil.copy2(core_dir / name, output / name)
    reroute_texfx_o6(output)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--gimi-dir", type=Path, required=True,
                        help="the GIMI/ folder of the GIMI-Package v8.9.4 tag")
    parser.add_argument("--core-dir", type=Path, required=True,
                        help="folder holding the shared core d3d11.dll and d3dcompiler_47.dll")
    parser.add_argument("--output", type=Path, required=True, help="new, empty payload directory")
    args = parser.parse_args()
    try:
        stage(args.gimi_dir, args.core_dir, args.output)
    except (StageError, OSError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1
    print(f"staged GIMI payload: {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
