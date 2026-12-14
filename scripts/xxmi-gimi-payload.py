#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
"""Stage the Genshin Impact (GIMI) payload directory for xxmi-package.py.

Copies the tagged GIMI-Package `GIMI/` tree (`Core/`, `ShaderFixes/`,
`d3dx.ini`) and the shared XXMI core `d3d11.dll` and `d3dcompiler_47.dll` into
an empty output directory, then applies MacGacha's compatibility edits.

1. D3DMetal:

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

2. DXMT: GIMI's ShaderRegex replacements write some source operands with two
or three swizzle letters (`${reg}.xw`, `-${ini}.yyy`). The Microsoft compiler
always prints four, and 3DMigoto's assembler encodes a shorter one as a
mask-mode operand, which DXMT's shader converter cannot decode: the game aborts
at world load. Each is rewritten to the four letters it means: repeated letters
broadcast (`.yyy` to `.yyyy`); otherwise each lane reads itself (`.xw` under a
`.xyw` destination to `.xyxw`), the reading the surrounding code intends.
A condition (`if_nz ${dim}.xy`) keeps its first letter. TexFx's `${clr}`
capture is always a three-letter mask (`r3.xyz`, copied from a sample's
destination) and is used as a source under a `.xyz` destination, so it gets a
fourth letter the destination never reads (`${clr}x`).

3. DXMT: TexFx tests whether a mod bound its mask (`ps-t69`) or custom outline
colour (`ps-t70`) with `resinfo`, which reads 0 for an empty slot on Windows
and D3DMetal. DXMT leaves an empty slot's texture handle at 0, and a query on
that handle returns another texture's size, so the shader samples an unrelated
texture: Genshin's outline colour turns dark blue for the second a character
fades in. `CommandListSetFlags` now also records which of the two slots holds
a texture (x69 bits 0x40 and 0x80, unused by TexFx), and the shaders test those
bits instead. The outline pattern empties both slots before it draws, so it
records them after emptying them. A texture bound on Windows always has a
nonzero size, so the result there is unchanged.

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


TEXFX_MAIN = Path("Core/GIMI/Libraries/TexFx/Main.ini")
OUTLINE_REGEX = TEXFX / "OutlinePixelShaderRegex.ini"
SLOT_NOTE = "; MacGacha (DXMT): x69 0x40/0x80 say whether ps-t69/ps-t70 hold a texture, see xxmi-gimi-payload.py"
SET_FLAGS = ("x69 = !($texfx_on % 2) + ($seizure % 2)*2 + ((($outline_mode + $outline_mode_supercide) > 0) % 2)*8"
             " + ($uncensor % 3)*16\n")
SLOT_FLAGS = (
    SLOT_NOTE + "\n"
    "if ps-t69 !== null\n"
    "    x69 = x69 + 64\n"
    "endif\n"
    "if ps-t70 !== null\n"
    "    x69 = x69 + 128\n"
    "endif\n"
)
OUTLINE_SLOTS = "run = CommandListSetFlags\nps-t69 = null\nps-t70 = null\n"
_SLOT_QUERY = re.compile(
    r"(?m)^([ \t]*)resinfo_indexable\(texture2d\)\(float,float,float,float\) \$\{dim\}\.[xyzw]{4}, l\(0\), "
    r"t(69|70)\.[xyzw]{4}\\n\n([ \t]*)if_nz \$\{dim\}\.[xyzw]{1,4}\\n\n")


def gate_texfx_slot_reads(payload: Path) -> None:
    path = payload / TEXFX_MAIN
    text = path.read_text(encoding="utf-8-sig")
    text = _replace(text, "\n" + SET_FLAGS, "\n" + SET_FLAGS + SLOT_FLAGS, 1, "TexFx flags line")
    path.write_text(text, encoding="utf-8", newline="")

    def gate(match: re.Match[str]) -> str:
        bit = "0x40" if match.group(2) == "69" else "0x80"
        return (f"{match.group(1)}{SLOT_NOTE}\n"
                f"{match.group(1)}and ${{dim}}.x, ${{msg}}.x, l({bit})\\n\n"
                f"{match.group(3)}if_nz ${{dim}}.x\\n\n")

    for name, expected in ((DIFFUSE_REGEX, 2), (OUTLINE_REGEX, 2)):
        path = payload / name
        text = path.read_text(encoding="utf-8-sig")
        text, count = _SLOT_QUERY.subn(gate, text)
        if count != expected:
            raise StageError(f"expected {expected} TexFx slot queries in {name.name}, found {count}")
        if "resinfo" in text:
            raise StageError(f"{name.name} still queries a TexFx slot")
        if name == OUTLINE_REGEX:
            text = _replace(text, "\n" + OUTLINE_SLOTS,
                "\nps-t69 = null\nps-t70 = null\n" + SLOT_NOTE + "\nrun = CommandListSetFlags\n", 1,
                "TexFx outline slot clears")
        path.write_text(text, encoding="utf-8", newline="")

# Source operands written with two or three swizzle letters. The Microsoft
# compiler always prints four (`r0.xyxw`); 3DMigoto's assembler turns a shorter
# one into a mask-mode source operand. D3DMetal accepts it, but DXMT's shader
# converter cannot decode it and the game aborts when the first matching shader
# is compiled.
CONDITION_OPS = {"if_nz", "if_z", "breakc_nz", "breakc_z", "continuec_nz", "continuec_z",
                 "discard_nz", "discard_z", "retc_nz", "retc_z"}
TWO_DESTINATION_OPS = {"imul", "udiv", "umul", "sincos", "swapc", "uaddc", "usubb"}
# Captures whose pattern always ends in exactly three swizzle letters.
THREE_LETTER_CAPTURES = {"clr"}
EXPECTED_SHORT_SWIZZLES = 26
_INSTRUCTION = re.compile(r"^(\s*)([a-z][a-z0-9_]*(?:\([^)\s]*\))*)\s+(.*?)((?:\\n)?)\s*$")
_SHORT_SOURCE = re.compile(r"^(-?\|?)(.*?)\.([xyzw]{2,3})(\|?)$")
_CAPTURE_SOURCE = re.compile(r"^(-?\|?)\$\{(\w+)\}(\|?)$")
_DESTINATION_MASK = re.compile(r"\.([xyzw]{1,4})$")


def _split_operands(text: str) -> list[str]:
    operands, depth, start = [], 0, 0
    for i, ch in enumerate(text):
        if ch in "([":
            depth += 1
        elif ch in ")]":
            depth -= 1
        elif ch == "," and depth == 0:
            operands.append(text[start:i])
            start = i + 1
    operands.append(text[start:])
    return operands


def _four_letter_swizzle(letters: str, destination_mask: str) -> str:
    if len(set(letters)) == 1:  # `.yyy` is a broadcast
        return letters[0] * 4
    keep = set(letters) | set(destination_mask)
    return "".join(c if c in keep else letters[0] for c in "xyzw")


def normalize_line(line: str) -> tuple[str, int]:
    match = _INSTRUCTION.match(line)
    if not match or match.group(2).startswith("dcl_"):
        return line, 0
    indent, opcode, body, newline = match.groups()
    operands = _split_operands(body)
    base = opcode.split("(")[0]
    destinations = 0 if base in CONDITION_OPS else 2 if base in TWO_DESTINATION_OPS else 1
    destination_mask = ""
    if destinations:
        mask = _DESTINATION_MASK.search(operands[0].strip())
        destination_mask = mask.group(1) if mask else "xyzw"
    changed = 0
    for i in range(destinations, len(operands)):
        lead = operands[i][: len(operands[i]) - len(operands[i].lstrip())]
        operand = operands[i].strip()
        capture = _CAPTURE_SOURCE.match(operand)
        if capture and capture.group(2) in THREE_LETTER_CAPTURES:
            prefix, name, suffix = capture.groups()
            operands[i] = f"{lead}{prefix}${{{name}}}x{suffix}"
            changed += 1
            continue
        short = _SHORT_SOURCE.match(operand)
        if not short or short.group(2).startswith(("l(", "d(")):
            continue
        prefix, register, letters, suffix = short.groups()
        swizzle = letters[0] if destinations == 0 else _four_letter_swizzle(letters, destination_mask)
        operands[i] = f"{lead}{prefix}{register}.{swizzle}{suffix}"
        changed += 1
    if not changed:
        return line, 0
    return f"{indent}{opcode} {','.join(operands).strip()}{newline}", changed


def normalize_short_source_swizzles(payload: Path) -> int:
    total = 0
    for path in sorted((payload / "Core").rglob("*.ini")):
        raw = path.read_bytes()
        text = raw.decode("utf-8-sig")
        lines = text.split("\n")
        section, count = "", 0
        for i, line in enumerate(lines):
            stripped = line.strip()
            if stripped.startswith("["):
                section = stripped
                continue
            if not section.endswith(".Replace]") or stripped.startswith(";"):
                continue
            lines[i], changed = normalize_line(line)
            count += changed
        if count:
            path.write_text("\n".join(lines), encoding="utf-8", newline="")
            total += count
    if total != EXPECTED_SHORT_SWIZZLES:
        raise StageError(f"expected {EXPECTED_SHORT_SWIZZLES} short source swizzles, found {total}")
    return total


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
    gate_texfx_slot_reads(output)
    normalize_short_source_swizzles(output)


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
