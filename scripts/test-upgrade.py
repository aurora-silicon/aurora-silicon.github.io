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
                env = {'PATH': str(tmp)}
                subprocess.run(['/bin/sh', '-c', source + '\nSUDO=\nrun_stage2_updater\n'], env=env, check=True)
                self.assertEqual(log.read_text().strip(), expected)

    def test_backup_and_pick_stage2_handle_aurora_only_and_dual_esps(self):
        source = SCRIPT.read_text()
        assert source.rstrip().endswith('main "$@"')
        source = source.rstrip()[:-len('main "$@"')]
        # 1. Renamed-only ESP (aurora/boot.bin only, no m1n1/boot.bin).
        with tempfile.TemporaryDirectory() as tmp:
            esp = pathlib.Path(tmp) / 'esp'
            (esp / 'aurora').mkdir(parents=True)
            (esp / 'aurora/boot.bin').write_bytes(b'AURORA-STAGE2-OLD')
            cmd = (
                source
                + f'\nSUDO=\nESP="{esp}"\nback_up_stage2\n'
                + 'printf "%s|%s\\n" "$STAGE2" "$BACKUP"\n'
            )
            out = subprocess.check_output(['sh', '-c', cmd], text=True).strip()
            self.assertEqual(out, f'{esp}/aurora/boot.bin|{esp}/aurora/boot.bin.pre-aurora')
            self.assertEqual((esp / 'aurora/boot.bin.pre-aurora').read_bytes(), b'AURORA-STAGE2-OLD')

        # 2. Dual-layout ESP: update-aura rewrites aurora/boot.bin with equal mtime.
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            esp = root / 'esp'
            (esp / 'aurora').mkdir(parents=True)
            (esp / 'm1n1').mkdir(parents=True)
            (esp / 'aurora/boot.bin').write_bytes(b'OLD-AURORA')
            (esp / 'm1n1/boot.bin').write_bytes(b'OLD-M1N1')
            aura_bin = root / 'aura.bin'
            aura_bin.write_bytes(b'NEW-AURA-PREFIX')
            cmd = (
                source
                + f'\nSUDO=\nESP="{esp}"\n'
                + 'pre_a=$(stage2_hash "$ESP/aurora/boot.bin")\n'
                + 'pre_m=$(stage2_hash "$ESP/m1n1/boot.bin")\n'
                + 'printf "NEW-AURA-PREFIX+DTB" > "$ESP/aurora/boot.bin"\n'
                + 'touch -r "$ESP/m1n1/boot.bin" "$ESP/aurora/boot.bin"\n'
                + f'pick_stage2 "$pre_a" "$pre_m" "{aura_bin}"\n'
            )
            out = subprocess.check_output(['sh', '-c', cmd], text=True).strip()
            self.assertEqual(out, f'{esp}/aurora/boot.bin')

        # 3. Legacy-only ESP backed up under m1n1/, updater then writes aurora/boot.bin:
        # rollback instructions must keep pointing at the existing m1n1/boot.bin.pre-aurora.
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            esp = root / 'esp'
            (esp / 'm1n1').mkdir(parents=True)
            (esp / 'm1n1/boot.bin').write_bytes(b'OLD-M1N1-STAGE2')
            aura_bin = root / 'aura.bin'
            aura_bin.write_bytes(b'NEW-AURA-PREFIX')
            cmd = (
                source
                + f'\nSUDO=\nESP="{esp}"\nkernel=7.3.0-aurora\n'
                + 'back_up_stage2\n'
                + 'pre_a=$(stage2_hash "$ESP/aurora/boot.bin")\n'
                + 'pre_m=$(stage2_hash "$ESP/m1n1/boot.bin")\n'
                + 'mkdir -p "$ESP/aurora"\n'
                + 'printf "NEW-AURA-PREFIX+DTB" > "$ESP/aurora/boot.bin"\n'
                + f'STAGE2=$(pick_stage2 "$pre_a" "$pre_m" "{aura_bin}")\n'
                + 'resolve_backup\n'
                + 'finish\n'
            )
            out = subprocess.check_output(['sh', '-c', cmd], text=True)
            self.assertTrue((esp / 'm1n1/boot.bin.pre-aurora').is_file())
            self.assertFalse((esp / 'aurora/boot.bin.pre-aurora').exists())
            self.assertIn('copy m1n1/boot.bin.pre-aurora over', out)
            self.assertNotIn('aurora/boot.bin.pre-aurora', out)

    def test_rescue_pick_stage2_selects_written_legacy_image_on_equal_mtime(self):
        rescue = (ROOT / 'public' / 'rescue.sh').read_text()
        # Extract both embedded install.sh scripts (Fedora and ALARM).
        marker = "        cat <<'EOF'\n#!/bin/sh\n"
        parts = rescue.split(marker)
        self.assertEqual(len(parts), 3)
        for idx, part in enumerate(parts[1:], start=1):
            # Pull stage2_hash/stage2_newer/pick_stage2 from the second heredoc of each installer.
            body = part.split("        cat <<'EOF'\n", 1)[1].split('\nEOF\n', 1)[0]
            fn_start = body.index('stage2_hash()')
            fn_end = body.index('\n}', body.index('pick_stage2()')) + 2
            funcs = body[fn_start:fn_end]
            with self.subTest(installer=idx), tempfile.TemporaryDirectory() as tmp:
                root = pathlib.Path(tmp)
                esp = root / 'esp'
                (esp / 'aurora').mkdir(parents=True)
                (esp / 'm1n1').mkdir(parents=True)
                (esp / 'aurora/boot.bin').write_bytes(b'STALE-AURORA')
                (esp / 'm1n1/boot.bin').write_bytes(b'BEFORE-M1N1')
                stage_bin = root / 'stage2.bin'
                stage_bin.write_bytes(b'FRESH-STAGE2')
                # Model a legacy updater writing m1n1/boot.bin with equal mtime (no update-aura in PATH).
                bindir = root / 'bin'
                bindir.mkdir()
                for tool in ('sha256sum', 'cut', 'stat', 'awk', 'cmp', 'touch', 'printf'):
                    p = subprocess.check_output(['which', tool], text=True).strip()
                    (bindir / tool).symlink_to(p)
                script = (
                    f'ESP="{esp}"\nSTAGE2_UPDATER=\n'
                    + funcs
                    + '\npre_a=$(stage2_hash "$ESP/aurora/boot.bin")\n'
                    + 'pre_m=$(stage2_hash "$ESP/m1n1/boot.bin")\n'
                    + 'printf "FRESH-STAGE2+DTB" > "$ESP/m1n1/boot.bin"\n'
                    + 'touch -r "$ESP/aurora/boot.bin" "$ESP/m1n1/boot.bin"\n'
                    + f'a=$(pick_stage2 "$pre_a" "$pre_m" "{stage_bin}")\n'
                    + 'b=$(pick_stage2)\n'
                    + 'printf "%s|%s\\n" "$a" "$b"\n'
                )
                out = subprocess.check_output(
                    ['/bin/sh', '-c', script], env={'PATH': str(bindir)}, text=True
                ).strip()
                self.assertEqual(out, f'{esp}/m1n1/boot.bin|{esp}/m1n1/boot.bin')


if __name__ == '__main__':
    unittest.main()
