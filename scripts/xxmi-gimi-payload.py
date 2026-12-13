#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
"""Stage the Genshin Impact (GIMI) payload directory for xxmi-package.py.

Copies the tagged GIMI-Package `GIMI/` tree (`Core/`, `ShaderFixes/`,
`d3dx.ini`) and the shared XXMI core `d3d11.dll` and `d3dcompiler_47.dll` into
an empty output directory, then applies MacGacha's one D3DMetal compatibility
edit:

TexFx's diffuse pixel-shader patch declares and writes an extra render-target
output (`o6`). Character shaders draw to `o0`-`o5`; on Windows an `o6` write
without a bound target is dropped, but under D3DMetal the game crashes the
moment the world first renders. The edit comments out the `o6` declaration and
its six writes. Every other TexFx feature (glow, bloom, outline colours, hue
shifts, uncensor modes, transparency discards) is unchanged; only the
red-channel front/back transparency pass that wrote `o6` is lost.

`Core/auto_update.xcmd` (an XXMI Launcher update script) is not staged. The
result is verified against compat/xxmi/gimi-source-pins.json by the packager.
"""

from __future__ import annotations

import argparse
import re
import shutil
import sys
from pathlib import Path

DIFFUSE_REGEX = Path("Core/GIMI/Libraries/TexFx/hic_sunt_dracones/DiffusePixelShaderRegex.ini")
O6_LINE = re.compile(r"(?m)^(\s*)(dcl_output o6\.xyzw.*|mov o6\..*)$")
O6_EDIT_COUNT = 7
NOTE = "; MacGacha (D3DMetal): no o6 output, removed "


class StageError(RuntimeError):
    pass


def disable_texfx_o6(path: Path) -> None:
    text = path.read_text(encoding="utf-8-sig")
    edited, count = O6_LINE.subn(lambda m: m.group(1) + NOTE + m.group(2), text)
    if count != O6_EDIT_COUNT:
        raise StageError(f"expected {O6_EDIT_COUNT} TexFx o6 lines in {path}, found {count}")
    path.write_text(edited, encoding="utf-8", newline="")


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
    disable_texfx_o6(output / DIFFUSE_REGEX)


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
