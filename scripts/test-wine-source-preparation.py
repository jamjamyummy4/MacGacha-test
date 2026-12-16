#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-only
# MacGacha — https://github.com/deruta74/MacGacha — see LICENSE and NOTICE (additional term under GPL section 7(b)).
"""Exercise official-source compatibility preparation without a compiler or network."""
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import shutil
import subprocess
import tarfile
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location('wine_build', ROOT / 'scripts/build-wine.py')
build = importlib.util.module_from_spec(spec)
spec.loader.exec_module(build)


class SourcePreparationTests(unittest.TestCase):
    def fixture(self, root):
        cache = root / 'cache'; cache.mkdir()
        inputs = root / 'inputs'; inputs.mkdir()
        def archive(name, files):
            path = cache / name
            with tarfile.open(path, 'w:gz') as target:
                for filename, value in files.items():
                    entry = tarfile.TarInfo('source/' + filename)
                    entry.size = len(value)
                    target.addfile(entry, io.BytesIO(value))
            return dict(name=name, sha256=build.sha(path))
        source = archive('upstream.tar.xz', {'VERSION': b'Wine version 11.22\n', 'file': b'upstream\n'})
        support = archive('support.tar.gz', {'scripts/driver.sh': b'build glue\n', 'dlls/crypt32/file': b'old fork code\n'})
        patch = inputs / 'compat.patch'
        patch.write_text('--- a/file\n+++ b/file\n@@ -1 +1 @@\n-upstream\n+compatible\n')
        result = inputs / 'result.json'
        result.write_text(json.dumps({'file': hashlib.sha256(b'compatible\n').hexdigest()}))
        lock = dict(sourceArchive=source['name'], inputs=[source, support],
                    compatibility=dict(archive=support['name'], patch=patch.name,
                                       sha256=build.sha(patch), scripts=['driver.sh'],
                                       resultManifest=result.name, resultManifestSha256=build.sha(result)))
        return cache, inputs, lock

    def test_applies_verified_delta_and_only_selected_build_support(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp); cache, inputs, lock = self.fixture(root)
            source = build.prepare_wine_source(lock, cache, root / 'work', inputs)
            self.assertEqual((source / 'file').read_text(), 'compatible\n')
            self.assertEqual((source / 'VERSION').read_text(), 'Wine version 11.22\n')
            self.assertEqual((source / 'scripts/driver.sh').read_text(), 'build glue\n')
            self.assertFalse((source / 'dlls/crypt32').exists())

    def test_rejects_changed_patch_and_support_before_extracting_source(self):
        for target in ('patch', 'support'):
            with self.subTest(target=target), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp); cache, inputs, lock = self.fixture(root)
                path = inputs / 'compat.patch' if target == 'patch' else cache / 'support.tar.gz'
                path.write_bytes(b'tampered')
                with self.assertRaisesRegex(ValueError, 'checksum'):
                    build.prepare_wine_source(lock, cache, root / 'work', inputs)
                self.assertFalse((root / 'work').exists())

    def test_rejects_incompatible_delta(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp); cache, inputs, lock = self.fixture(root)
            patch = inputs / 'compat.patch'
            patch.write_text(patch.read_text().replace('-upstream', '-another-version'))
            lock['compatibility']['sha256'] = hashlib.sha256(patch.read_bytes()).hexdigest()
            with self.assertRaises(subprocess.CalledProcessError):
                build.prepare_wine_source(lock, cache, root / 'work', inputs)

    def test_rejects_successfully_applied_but_incorrect_source_bytes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp); cache, inputs, lock = self.fixture(root)
            patch = inputs / 'compat.patch'
            patch.write_text(patch.read_text().replace('+compatible', '+corrupted'))
            lock['compatibility']['sha256'] = build.sha(patch)
            with self.assertRaisesRegex(ValueError, 'checksum'):
                build.prepare_wine_source(lock, cache, root / 'work', inputs)

    def test_1122_ime_delta_honors_open_status_and_is_bound(self):
        inputs = ROOT / 'compat/wine'
        lock = json.loads((inputs / 'source-runtime-11.22.lock.json').read_text())
        compatibility = lock['compatibility']
        patch = inputs / compatibility['patch']
        manifest = inputs / compatibility['resultManifest']
        self.assertEqual(build.sha(patch), compatibility['sha256'])
        self.assertEqual(build.sha(manifest), compatibility['resultManifestSha256'])

        expected = json.loads(manifest.read_text())
        source = 'dlls/imm32/ime.c'
        self.assertIn(source, expected)
        text = patch.read_text()
        section = text.split(f'--- a/{source}\n', 1)[1].split('\n--- a/', 1)[0]
        self.assertIn('-    ret = TRUE; /* TODO: should be ctx->fOpen */', section)
        self.assertIn('+    ret = ctx->fOpen;', section)

    def test_1122_input_code_page_follows_the_keyboard_layout(self):
        inputs = ROOT / 'compat/wine'
        lock = json.loads((inputs / 'source-runtime-11.22.lock.json').read_text())
        compatibility = lock['compatibility']
        patch = inputs / compatibility['patch']
        manifest = inputs / compatibility['resultManifest']
        self.assertEqual(build.sha(patch), compatibility['sha256'])
        self.assertEqual(build.sha(manifest), compatibility['resultManifestSha256'])

        expected = json.loads(manifest.read_text())
        text = patch.read_text()
        # Both ANSI converters ask the driver for the current alias's language, never a modified HKL or KLID.
        for source, lines in {
            'dlls/user32/message.c': ('NtUserCallNoParam( NtUserCallNoParam_GetKeyboardLayoutLang )',),
            'dlls/win32u/message.c': ('locale = get_locale_data( get_keyboard_layout_lang() );',),
            'dlls/win32u/sysparams.c': ('case NtUserCallNoParam_GetKeyboardLayoutLang:',
                                       'return get_keyboard_layout_lang();'),
            'include/ntuser.h': ('NtUserCallNoParam_GetKeyboardLayoutLang,',),
            'dlls/win32u/input.c': ('(HIWORD(layout) & 0xe000) == 0xe000 && user_driver->pGetKeyboardLayoutLang',
                                   '(lang = user_driver->pGetKeyboardLayoutLang( layout )))',
                                   'return (HIWORD(layout) & 0x8000) ? LOWORD(layout) : HIWORD(layout);'),
            'dlls/winemac.drv/gdi.c': ('.pGetKeyboardLayoutLang = macdrv_GetKeyboardLayoutLang,',),
            'dlls/winemac.drv/keyboard.c': ('layout->layout_id == HIWORD(hkl)', 'lang = layout->lang;'),
        }.items():
            with self.subTest(source=source):
                self.assertIn(source, expected)
                section = text.split(f'--- a/{source}\n', 1)[1].split('\n--- a/', 1)[0]
                added = '\n'.join(line for line in section.splitlines() if line.startswith('+'))
                for line in lines:
                    self.assertIn(line, added)
                if source == 'dlls/winemac.drv/keyboard.c':
                    self.assertNotIn('MAKELONG(', added)
        # A cached language would go stale when WM_INPUTLANGCHANGE replaces the layout.
        self.assertNotIn('kbd_layout_lang', text)

    def test_1122_make_ratio_fits_emulated_modes_instead_of_asserting(self):
        inputs = ROOT / 'compat/wine'
        lock = json.loads((inputs / 'source-runtime-11.22.lock.json').read_text())
        compatibility = lock['compatibility']
        patch = inputs / compatibility['patch']
        self.assertEqual(build.sha(patch), compatibility['sha256'])
        self.assertIn('dlls/win32u/sysparams.c', json.loads((inputs / compatibility['resultManifest']).read_text()))
        section = patch.read_text().split('--- a/dlls/win32u/sysparams.c\n', 1)[1].split('\n--- a/', 1)[0]
        # Wine 11.22 aborts when an emulated mode's DPI ratio does not reduce below 65536.
        self.assertIn('-    assert( num / d < 65536 );', section)
        self.assertIn('-    assert( den / d < 65536 );', section)
        hunk = section.split('\n@@ -318,12 +318,60 @@\n', 1)[1].split('\n@@ ', 1)[0]
        code = '\n'.join(line[1:] for line in hunk.splitlines() if not line.startswith('-'))
        # The hunk opens with the tail of gcd(), which the harness defines itself.
        code = code.split('\n}\n', 1)[1]
        self.assertIn('static struct ratio make_ratio( UINT num, UINT den )', code)
        compiler = shutil.which('cc')
        if not compiler: self.skipTest('no C compiler')
        harness = r"""
#include <stdio.h>
#include <stdint.h>
typedef unsigned int UINT; typedef uint64_t UINT64;
struct ratio { unsigned short num; unsigned short den; }; /* Wine 11.22's server ratio */
#define min(a, b) (((a) < (b)) ? (a) : (b))
static UINT gcd( UINT a, UINT b ) { UINT r; for (;;) { if (!a) return b; if (!b) return a; r = a % b; a = b; b = r; } }
CODE
static int close_to( UINT num, UINT den, struct ratio r, double tolerance )
{
    double exact = (double)num / den, value = (double)r.num / r.den;
    return r.den && (value - exact) / exact < tolerance && (exact - value) / exact < tolerance;
}
int main(void)
{
    /* A 3024x1964 display at the 1800x1169 to 2704x1756 sizes it offers, at 96 and 192 DPI. */
    static const UINT axes[][2] = {{3024, 1800}, {1964, 1169}, {3024, 2048}, {1964, 1330}, {3024, 2294},
                                   {1964, 1490}, {3024, 2704}, {1964, 1756}};
    for (unsigned i = 0; i < sizeof(axes) / sizeof(*axes); i++)
        for (UINT dpi = 96; dpi <= 192; dpi += 96)
            if (!close_to( dpi * axes[i][0], axes[i][1], make_ratio( dpi * axes[i][0], axes[i][1] ), 1e-6 )) return 1;
    /* Fractions that already fit are unchanged. */
    for (UINT num = 1; num < 3000; num += 7)
        for (UINT den = 1; den < 3000; den += 13)
        {
            struct ratio r = make_ratio( num * 64, den * 64 );
            UINT d = gcd( num, den );
            if (r.num != num / d || r.den != den / d) return 2;
        }
    /* Out-of-range values clamp to the nearest representable ratio. */
    struct ratio big = make_ratio( 0xfffffffb, 3 ), tiny = make_ratio( 1, 0x7fffffff );
    if (big.num != 65535 || big.den != 1 || tiny.num != 1 || tiny.den != 65535) return 3;
    puts( "ok" );
    return 0;
}
""".replace('CODE', code)
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / 'ratio.c'
            source.write_text(harness)
            subprocess.run([compiler, '-std=c99', '-Wall', '-Werror', '-o', Path(tmp) / 'ratio', source], check=True)
            result = subprocess.run([Path(tmp) / 'ratio'], capture_output=True, text=True)
            self.assertEqual((result.returncode, result.stdout), (0, 'ok\n'))


if __name__ == '__main__': unittest.main()
