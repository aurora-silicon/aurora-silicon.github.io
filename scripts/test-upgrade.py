#!/usr/bin/env python3
"""Run upgrade.sh's package switch against dnf and rpm doubles."""
import os
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'public' / 'upgrade.sh'


def switch(installed):
    """The dnf commands switch_packages runs with these packages installed."""
    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        (tmp / 'installed').write_text(''.join(name + '\n' for name in installed))
        (tmp / 'dnf.log').touch()
        doubles = {
            'rpm': '[ "$1" = -q ] && grep -qx "$2" "$TEST_ROOT/installed"\n',
            'dnf': 'printf "%s\\n" "$*" >> "$TEST_ROOT/dnf.log"\n',
        }
        for name, body in doubles.items():
            (tmp / name).write_text('#!/bin/sh\n' + body)
            (tmp / name).chmod(0o755)
        # Everything but the final call to main.
        source = SCRIPT.read_text()
        assert source.rstrip().endswith('main "$@"')
        source = source.rstrip()[:-len('main "$@"')]
        env = dict(os.environ, PATH=f'{tmp}:{os.environ["PATH"]}', TEST_ROOT=str(tmp))
        subprocess.run(['sh', '-c', source + '\nSUDO=\nswitch_packages >/dev/null\n'], env=env, check=True)
        return (tmp / 'dnf.log').read_text().splitlines()


class SwitchPackages(unittest.TestCase):
    def test_fex_brings_its_root_filesystem_and_aurora_x86_mesa_in_one_transaction(self):
        commands = switch(['fex-emu'])
        installs = [c for c in commands if ' install ' in f' {c} ']
        self.assertEqual(len(installs), 1)
        words = installs[0].split()
        for name in ('fex-emu-rootfs-fedora', 'mesa-aurora-fex-guest',
                     'mesa-aurora-dri-drivers', 'mesa-aurora-vulkan-drivers'):
            self.assertIn(name, words)
        self.assertIn('--allowerasing', words)

    def test_no_fex_no_guest(self):
        words = ' '.join(switch([])).split()
        self.assertNotIn('fex-emu-rootfs-fedora', words)
        self.assertNotIn('mesa-aurora-fex-guest', words)

    def test_rest_of_the_system_is_upgraded_afterwards(self):
        commands = switch(['fex-emu', 'asahi-repos'])
        self.assertEqual(commands[-2:], ['-y remove asahi-repos', '-y upgrade'])

    def test_speakers_come_from_speakerguardd_v2(self):
        # The repository has only speakerguardd-v2; dnf stops the whole
        # transaction on a name it can't find.
        words = ' '.join(switch([])).split()
        self.assertIn('speakerguardd-v2', words)
        for name in ('speakerguardd', 'speakersafetyd', 'speakersafetyd-aurora-profiles'):
            self.assertNotIn(name, words)

    def test_stage2_updater_prefers_update_aura_with_legacy_fallback(self):
        source = SCRIPT.read_text()
        assert source.rstrip().endswith('main "$@"')
        source = source.rstrip()[:-len('main "$@"')]
        for present, expected in (
            (('update-aura', 'update-m1n1'), 'update-aura'),
            (('update-m1n1',), 'update-m1n1'),
        ):
            with self.subTest(present=present), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                log = tmp / 'called'
                for tool in present:
                    p = tmp / tool
                    p.write_text(f'#!/bin/sh\necho {tool} >> "{log}"\n')
                    p.chmod(0o755)
                env = {'PATH': f'{tmp}:/usr/bin:/bin'}
                subprocess.run(['sh', '-c', source + '\nSUDO=\nrun_stage2_updater\n'], env=env, check=True)
                self.assertEqual(log.read_text().strip(), expected)


if __name__ == '__main__':
    unittest.main()
