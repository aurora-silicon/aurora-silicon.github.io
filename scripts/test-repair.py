#!/usr/bin/env python3
"""Verify fedora-upgrade-repair.sh Stage 2 backup, updater preference, and compat alias."""
import os
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
REPAIR = ROOT / 'public' / 'fedora-upgrade-repair.sh'
COMPAT = ROOT / 'public' / 'asahi-upgrade-repair.sh'


def script_body():
    source = REPAIR.read_text()
    assert source.rstrip().endswith('main "$@"')
    return source.rstrip()[:-len('main "$@"')]


def run_snippet(snippet, *, path_prefix=None, env_extra=None):
    env = dict(os.environ)
    if path_prefix:
        env['PATH'] = f'{path_prefix}:{env["PATH"]}'
    if env_extra:
        env.update(env_extra)
    return subprocess.run(
        ['sh', '-c', script_body() + '\n' + snippet],
        env=env, capture_output=True, text=True,
    )


class RepairScriptTests(unittest.TestCase):
    def test_compat_url_is_byte_identical(self):
        self.assertEqual(REPAIR.read_bytes(), COMPAT.read_bytes())

    def test_backup_and_finish_aurora_only(self):
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            esp = root / 'esp'
            (esp / 'aurora').mkdir(parents=True)
            (esp / 'aurora' / 'boot.bin').write_bytes(b'AURORA-STAGE2')
            save = root / 'save'
            r = run_snippet(
                f'SUDO=\nESP={esp}\nSAVE={save}\nkernel=7.3.0-1.aurora.fc45.aarch64\n'
                'back_up_stage2\nfinish\n'
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual((esp / 'aurora' / 'boot.bin.pre-repair').read_bytes(), b'AURORA-STAGE2')
            self.assertFalse((esp / 'm1n1' / 'boot.bin.pre-repair').exists())
            self.assertIn('aurora/boot.bin.pre-repair over aurora/boot.bin.', r.stdout)
            self.assertNotIn('m1n1/boot.bin', r.stdout)

    def test_backup_and_finish_legacy_only(self):
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            esp = root / 'esp'
            (esp / 'm1n1').mkdir(parents=True)
            (esp / 'm1n1' / 'boot.bin').write_bytes(b'LEGACY-STAGE2')
            save = root / 'save'
            r = run_snippet(
                f'SUDO=\nESP={esp}\nSAVE={save}\nkernel=7.3.0-1.aurora.fc45.aarch64\n'
                'back_up_stage2\nfinish\n'
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual((esp / 'm1n1' / 'boot.bin.pre-repair').read_bytes(), b'LEGACY-STAGE2')
            self.assertIn('m1n1/boot.bin.pre-repair over m1n1/boot.bin.', r.stdout)

    def test_backup_and_finish_both_images(self):
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            esp = root / 'esp'
            (esp / 'aurora').mkdir(parents=True)
            (esp / 'm1n1').mkdir(parents=True)
            (esp / 'aurora' / 'boot.bin').write_bytes(b'AURORA-STAGE2')
            (esp / 'm1n1' / 'boot.bin').write_bytes(b'LEGACY-STAGE2')
            save = root / 'save'
            r = run_snippet(
                f'SUDO=\nESP={esp}\nSAVE={save}\nkernel=7.3.0-1.aurora.fc45.aarch64\n'
                'back_up_stage2\nfinish\n'
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertEqual((esp / 'aurora' / 'boot.bin.pre-repair').read_bytes(), b'AURORA-STAGE2')
            self.assertEqual((esp / 'm1n1' / 'boot.bin.pre-repair').read_bytes(), b'LEGACY-STAGE2')
            self.assertIn(
                'aurora/boot.bin.pre-repair over aurora/boot.bin, or '
                'm1n1/boot.bin.pre-repair over m1n1/boot.bin.',
                r.stdout,
            )

    def test_backup_fails_when_no_stage2_exists(self):
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            esp = root / 'esp'
            esp.mkdir()
            r = run_snippet(f'SUDO=\nESP={esp}\nSAVE={root / "save"}\nback_up_stage2\n')
            self.assertNotEqual(r.returncode, 0)
            self.assertIn('aurora/boot.bin', r.stderr)
            self.assertIn('m1n1/boot.bin', r.stderr)

    def _run_check_boot_chain(self, updaters, krel='7.3.0-1.aurora.fc45.aarch64', nevra=None):
        with tempfile.TemporaryDirectory() as td:
            root = pathlib.Path(td)
            bindir = root / 'bin'
            bindir.mkdir()
            boot = root / 'boot'
            entries = boot / 'loader' / 'entries'
            entries.mkdir(parents=True)
            (boot / f'vmlinuz-{krel}').write_bytes(b'kernel')
            (boot / f'initramfs-{krel}.img').write_bytes(b'initrd')
            (entries / f'aurora-{krel}.conf').write_text(f'version {krel}\n')
            log = root / 'ran.log'
            for name, body in {
                # -ql lists the package's files; any other query prints its name.
                'rpm': f'case $1 in -ql) echo /usr/lib/modules/{krel}/vmlinuz ;; *) echo {nevra or krel} ;; esac\n',
                'grubby': f'echo /boot/vmlinuz-{krel}\n',
            }.items():
                p = bindir / name
                p.write_text('#!/bin/sh\n' + body)
                p.chmod(0o755)
            for name in updaters:
                p = bindir / name
                p.write_text(f'#!/bin/sh\necho {name} >> "{log}"\n')
                p.chmod(0o755)
            # Link only the required POSIX tools into bindir so host update-aura/update-m1n1
            # on an Aurora system can never leak into PATH.
            import shutil
            for util in ('sh', 'date', 'grep', 'sed', 'sort', 'tail', 'test'):
                src = shutil.which(util)
                if src:
                    (bindir / util).symlink_to(src)
            r = subprocess.run(
                [str(bindir / 'sh'), '-c', script_body() + f'\nSUDO=\nBOOT={boot}\nENTRIES={entries}\ncheck_boot_chain\n'],
                env={'PATH': str(bindir)},
                capture_output=True, text=True,
            )
            ran = log.read_text().splitlines() if log.exists() else []
            return r, ran

    def test_prefers_update_aura_over_update_m1n1(self):
        r, ran = self._run_check_boot_chain(['update-aura', 'update-m1n1'])
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(ran, ['update-aura'])

    def test_falls_back_to_update_m1n1(self):
        r, ran = self._run_check_boot_chain(['update-m1n1'])
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual(ran, ['update-m1n1'])

    def test_kernel_named_differently_from_its_package(self):
        r, _ = self._run_check_boot_chain(
            ['update-aura'], krel='7.4.0-aurora2', nevra='7.4.0-aurora2.1.fc45.aarch64')
        self.assertEqual(r.returncode, 0, r.stderr)


if __name__ == '__main__':
    unittest.main()
