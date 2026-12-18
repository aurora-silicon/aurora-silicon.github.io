#!/usr/bin/env python3
"""Verify upgrade.sh across Fedora Asahi, Asahi ALARM, Gravity Linux, and stub handoffs."""
import os
import pathlib
import re
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPT = ROOT / 'public' / 'upgrade.sh'


def script_body():
    source = SCRIPT.read_text()
    assert source.rstrip().endswith('main "$@"')
    return source.rstrip()[:-len('main "$@"')]


def write_exec(path, body):
    path.write_text('#!/bin/sh\n' + body)
    path.chmod(0o755)


def switch(installed, source_kind=''):
    """Run switch_packages against dnf, rpm, and systemctl doubles."""
    with tempfile.TemporaryDirectory() as tmp:
        tmp = pathlib.Path(tmp)
        (tmp / 'installed').write_text(''.join(name + '\n' for name in installed))
        (tmp / 'dnf.log').touch()
        (tmp / 'systemctl.log').touch()
        doubles = {
            'rpm': '[ "$1" = -q ] && grep -qx "$2" "$TEST_ROOT/installed"\n',
            'dnf': 'printf "%s\\n" "$*" >> "$TEST_ROOT/dnf.log"\n',
            'systemctl': 'printf "%s\\n" "$*" >> "$TEST_ROOT/systemctl.log"\n',
        }
        for name, body in doubles.items():
            write_exec(tmp / name, body)
        env = dict(os.environ, PATH=f'{tmp}:{os.environ["PATH"]}', TEST_ROOT=str(tmp))
        prefix = f'\nSUDO=\nSOURCE={source_kind!r}\nswitch_packages >/dev/null\n'
        subprocess.run(['sh', '-c', script_body() + prefix], env=env, check=True)
        return (tmp / 'dnf.log').read_text().splitlines()


def make_system_fixture(
    tmp,
    *,
    os_release,
    compatible=b'apple,j713\x00apple,t8132\x00apple,arm-platform\x00',
    chosen=None,
    rpms=None,
    pacman_pkgs=None,
    pacman_conf=None,
    has_dnf=True,
    has_rpm=True,
    has_pacman=False,
    arch='aarch64',
    root_mb=20000,
    boot_mb=1024,
    esp_mounted=True,
    repo_ok=True,
    extra_files=None,
):
    """Build a self-contained fake system root and PATH doubles."""
    bin_dir = tmp / 'bin'
    bin_dir.mkdir()
    esp = tmp / 'esp'
    (esp / 'm1n1').mkdir(parents=True)
    (esp / 'm1n1' / 'boot.bin').write_bytes(b'OLD-STAGE2')
    boot = tmp / 'boot'
    boot.mkdir()
    os_rel = tmp / 'os-release'
    os_rel.write_text(os_release)
    dt_compat = tmp / 'compatible'
    dt_compat.write_bytes(compatible)
    dt_chosen = tmp / 'chosen'
    dt_chosen.mkdir()
    for k, v in (chosen or {}).items():
        (dt_chosen / k).write_bytes(v.encode() + b'\x00')
    pconf = tmp / 'pacman.conf'
    if pacman_conf is not None:
        pconf.write_text(pacman_conf)
    plock = tmp / 'db.lck'
    upd_m1n1 = tmp / 'update-m1n1.default'
    upd_aura = tmp / 'update-aura.default'
    img_layout = tmp / 'image-layout'
    for rel, content in (extra_files or {}).items():
        p = tmp / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            p.write_bytes(content)
        else:
            p.write_text(content)

    # Link only core POSIX utilities needed by upgrade.sh so host rpm/dnf/pacman don't leak.
    for tool in (
        'awk', 'cat', 'cmp', 'cp', 'cut', 'grep', 'head', 'id', 'install',
        'ln', 'mkdir', 'mktemp', 'printf', 'readlink', 'rm', 'sed', 'sha256sum',
        'sort', 'stat', 'tail', 'test', 'touch', 'tr',
    ):
        found = subprocess.run(['which', tool], capture_output=True, text=True)
        if found.returncode == 0 and found.stdout.strip():
            (bin_dir / tool).symlink_to(found.stdout.strip())

    write_exec(bin_dir / 'uname', f'echo {arch}\n')
    write_exec(bin_dir / 'findmnt', 'exit 0\n' if esp_mounted else 'exit 1\n')
    write_exec(
        bin_dir / 'df',
        f'printf "Filesystem 1M-blocks Used Available Use%% Mounted\\n"\n'
        f'if [ "$2" = "/" ]; then printf "/dev/root 50000 30000 {root_mb} 60%% /\\n"; '
        f'else printf "/dev/boot 2000 500 {boot_mb} 25%% %s\\n" "$2"; fi\n',
    )
    write_exec(
        bin_dir / 'curl',
        'printf "%s\\n" "$*" >> "$TEST_ROOT/curl.log"\n'
        + ('exit 0\n' if repo_ok else 'exit 22\n'),
    )
    (tmp / 'curl.log').touch()
    (tmp / 'dnf.log').touch()
    (tmp / 'pacman.log').touch()
    (tmp / 'aurora-stub.log').touch()
    write_exec(bin_dir / 'aurora-stub', 'printf "%s\\n" "$*" >> "$TEST_ROOT/aurora-stub.log"\nexit 99\n')

    if has_rpm:
        (tmp / 'rpms').write_text(''.join(p + '\n' for p in (rpms or [])))
        write_exec(bin_dir / 'rpm', '[ "$1" = -q ] && grep -qx "$2" "$TEST_ROOT/rpms"\n')
    if has_dnf:
        write_exec(bin_dir / 'dnf', 'printf "%s\\n" "$*" >> "$TEST_ROOT/dnf.log"\n')
    if has_pacman:
        (tmp / 'pacman_pkgs').write_text(''.join(p + '\n' for p in (pacman_pkgs or [])))
        write_exec(
            bin_dir / 'pacman',
            'if [ "$1" = -Q ]; then grep -qx "$2" "$TEST_ROOT/pacman_pkgs"; exit $?; fi\n'
            'printf "%s\\n" "$*" >> "$TEST_ROOT/pacman.log"\n',
        )

    vars_setup = (
        f'SUDO=\n'
        f'ESP="{esp}"\n'
        f'BOOT="{boot}"\n'
        f'GRUB_EFI="{esp}/EFI/BOOT/BOOTAA64.EFI"\n'
        f'GRUB_CFG="{boot}/grub/grub.cfg"\n'
        f'GRUB_D="{tmp}/grub.d"\n'
        f'OS_RELEASE="{os_rel}"\n'
        f'DT_COMPAT="{dt_compat}"\n'
        f'DT_CHOSEN="{dt_chosen}"\n'
        f'PACMAN_CONF="{pconf}"\n'
        f'PACMAN_LOCK="{plock}"\n'
        f'UPDATE_M1N1_DEFAULT="{upd_m1n1}"\n'
        f'UPDATE_AURA_DEFAULT="{upd_aura}"\n'
        f'AURORA_IMAGE_LAYOUT="{img_layout}"\n'
    )
    env = {'PATH': str(bin_dir), 'TEST_ROOT': str(tmp), 'HOME': str(tmp)}
    return vars_setup, env


class SwitchPackages(unittest.TestCase):
    def test_fex_brings_its_root_filesystem_and_aurora_x86_mesa_in_one_transaction(self):
        commands = switch(['fex-emu'])
        installs = [c for c in commands if ' install ' in f' {c} ']
        self.assertEqual(len(installs), 1)
        words = installs[0].split()
        for name in ('fex-emu-rootfs-fedora', 'mesa-aurora-fex-guest',
                     'mesa-aurora-dri-drivers', 'mesa-aurora-vulkan-drivers',
                     'kernel-aurora', 'aura', 'uboot-aurora',
                     'update-aura', 'aurora-stub-tools'):
            self.assertIn(name, words)
        self.assertIn('--allowerasing', words)

    def test_no_fex_no_guest(self):
        words = ' '.join(switch([])).split()
        self.assertNotIn('fex-emu-rootfs-fedora', words)
        self.assertNotIn('mesa-aurora-fex-guest', words)

    def test_rest_of_the_system_is_upgraded_afterwards(self):
        commands = switch(['fex-emu', 'asahi-repos'])
        self.assertEqual(commands[-2:], ['-y remove asahi-repos', '-y upgrade'])

    def test_prior_asahi_kernel_is_marked_user_installed(self):
        commands = switch(['kernel-16k', 'kernel-16k-core', 'asahi-repos'])
        self.assertEqual(commands[0], '-y mark user kernel-16k kernel-16k-core')

    def test_speakers_come_from_speakerguardd_v2(self):
        words = ' '.join(switch([])).split()
        self.assertIn('speakerguardd-v2', words)
        for name in ('speakerguardd', 'speakersafetyd', 'speakersafetyd-aurora-profiles'):
            self.assertNotIn(name, words)

    def test_stage2_updater_prefers_update_aura_with_legacy_fallback(self):
        for present, expected in (
            (('update-aura', 'update-m1n1'), 'update-aura'),
            (('update-m1n1',), 'update-m1n1'),
        ):
            with self.subTest(present=present), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                log = tmp / 'called'
                for tool in present:
                    write_exec(tmp / tool, f'echo {tool} >> "{log}"\n')
                env = {'PATH': str(tmp)}
                subprocess.run(['/bin/sh', '-c', script_body() + '\nSUDO=\nrun_stage2_updater\n'], env=env, check=True)
                self.assertEqual(log.read_text().strip(), expected)

    def test_backup_and_pick_stage2_handle_aurora_only_and_dual_esps(self):
        # 1. Renamed-only ESP (aurora/boot.bin only, no m1n1/boot.bin).
        with tempfile.TemporaryDirectory() as tmp:
            esp = pathlib.Path(tmp) / 'esp'
            (esp / 'aurora').mkdir(parents=True)
            (esp / 'aurora/boot.bin').write_bytes(b'AURORA-STAGE2-OLD')
            cmd = (
                script_body()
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
                script_body()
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
                script_body()
                + f'\nSUDO=\nESP="{esp}"\nDT_CHOSEN="{root}/no-chosen"\nkernel=7.3.0-aurora\n'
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

    def test_verify_stage2_written_handles_ctxr_and_armed_aura_try(self):
        # 1. CTXR board (e.g. Gravity on M4/Neo): update-aura writes m1n1/boot-ctxr.bin
        # while leaving m1n1/boot.bin untouched.
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            esp = root / 'esp'
            (esp / 'm1n1').mkdir(parents=True)
            (esp / 'm1n1/boot.bin').write_bytes(b'GRAVITY-M1N1')
            aura_bin = root / 'aura.bin'
            aura_bin.write_bytes(b'AURA-B23-PREFIX')
            cmd = (
                script_body()
                + f'\nSUDO=\nESP="{esp}"\n'
                + f'find_aura_bin() {{ printf "%s\\n" "{aura_bin}"; }}\n'
                + 'back_up_stage2\n'
                + 'pre_a=$(stage2_hash "$ESP/aurora/boot.bin")\n'
                + 'pre_m=$(stage2_hash "$ESP/m1n1/boot.bin")\n'
                + 'pre_ac=$(stage2_hash "$ESP/aurora/boot-ctxr.bin")\n'
                + 'pre_mc=$(stage2_hash "$ESP/m1n1/boot-ctxr.bin")\n'
                + 'printf "AURA-B23-PREFIX+DTB+UBOOT" > "$ESP/m1n1/boot-ctxr.bin"\n'
                + 'verify_stage2_written "$pre_a" "$pre_m" "$pre_ac" "$pre_mc"\n'
                + 'printf "%s|%s\\n" "$STAGE2" "$STAGE2_TRIAL"\n'
            )
            out = subprocess.check_output(['sh', '-c', cmd], text=True).strip()
            self.assertEqual(out, f'{esp}/m1n1/boot-ctxr.bin|')

        # 2. Armed aura-try trial (line 1 = armed, line 2 = ESP-relative .next path).
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            esp = root / 'esp'
            (esp / 'm1n1').mkdir(parents=True)
            (esp / 'm1n1/boot-ctxr.bin').write_bytes(b'OLD-AURA-B21')
            (esp / 'm1n1/boot-ctxr.bin.next').write_bytes(b'AURA-B23-PREFIX+TRIAL')
            (esp / 'aura-try').write_text('armed\nm1n1/boot-ctxr.bin.next\n')
            aura_bin = root / 'aura.bin'
            aura_bin.write_bytes(b'AURA-B23-PREFIX')
            cmd = (
                script_body()
                + f'\nSUDO=\nESP="{esp}"\nDT_CHOSEN="{root}/no-chosen"\nkernel=7.3.0-aurora\n'
                + f'find_aura_bin() {{ printf "%s\\n" "{aura_bin}"; }}\n'
                + 'back_up_stage2\n'
                + 'verify_stage2_written "" "" "" ""\n'
                + 'printf "TRIAL=%s\\n" "$STAGE2_TRIAL"\n'
                + 'finish\n'
            )
            out = subprocess.check_output(['sh', '-c', cmd], text=True)
            self.assertIn(f'TRIAL={esp}/m1n1/boot-ctxr.bin.next', out)
            self.assertIn('Stage 2 trial armed at m1n1/boot-ctxr.bin.next', out)

    def test_rescue_pick_stage2_selects_written_legacy_image_on_equal_mtime(self):
        rescue = (ROOT / 'public' / 'rescue.sh').read_text()
        marker = "        cat <<'EOF'\n#!/bin/sh\n"
        parts = rescue.split(marker)
        self.assertEqual(len(parts), 3)
        for idx, part in enumerate(parts[1:], start=1):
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


class DetectSystemAndDryRun(unittest.TestCase):
    def test_fedora_asahi_44_and_45_and_dry_run(self):
        for ver in ('44', '45'):
            with self.subTest(ver=ver), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                setup, env = make_system_fixture(
                    tmp,
                    os_release=f'ID=fedora-asahi-remix\nVERSION_ID={ver}\nPRETTY_NAME="Fedora Linux Asahi Remix {ver}"\n',
                    compatible=b'apple,j413\x00apple,t8112\x00apple,arm-platform\x00',
                    chosen={'asahi,os-fw-version': '13.5', 'asahi,system-fw-version': '27.2'},
                    rpms=['asahi-repos', 'asahi-platform-metapackage', 'kernel-16k'],
                )
                r = subprocess.run(
                    ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\ndry_run_summary\n'],
                    env=env, capture_output=True, text=True,
                )
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertIn('Source install: asahi-fedora', r.stdout)
                self.assertIn(f'https://aurorasilicon.org/fedora-aurora/{ver}/testing/aarch64', r.stdout)
                self.assertIn('sudo aurora-stub upgrade-stub', r.stdout)
                self.assertEqual((tmp / 'dnf.log').read_text(), '')
                self.assertEqual((tmp / 'aurora-stub.log').read_text(), '')

    def test_gravity_linux_m4_and_neo_detect_and_dry_run(self):
        for board, soc in (('j713', 't8132'), ('j700', 't8140')):
            with self.subTest(board=board), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                setup, env = make_system_fixture(
                    tmp,
                    os_release='ID=gravity\nID_LIKE=fedora\nVERSION_ID=44\nPRETTY_NAME="Gravity Linux 44 (Forty Four)"\n',
                    compatible=f'apple,{board}\x00apple,{soc}\x00apple,arm-platform\x00'.encode(),
                    chosen={'os-fw-version': '26.6.2', 'system-fw-version': '27.2', 'm1n1-stage1-version': 'v1.6.1'},
                    rpms=['gravity-release', 'gravity-repos', 'gravity-platform-metapackage', 'beatdropd', 'kernel-16k'],
                )
                r = subprocess.run(
                    ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\ndry_run_summary\n'],
                    env=env, capture_output=True, text=True,
                )
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertIn('Source install: gravity-fedora', r.stdout)
                self.assertIn('https://aurorasilicon.org/fedora-aurora/44/testing/aarch64', r.stdout)
                self.assertIn('gravity-platform-metapackage', r.stdout)
                self.assertIn('beatdropd', r.stdout)
                self.assertIn('sudo aurora-stub upgrade-stub', r.stdout)
                self.assertEqual((tmp / 'dnf.log').read_text(), '')
                self.assertEqual((tmp / 'aurora-stub.log').read_text(), '')

    def test_gravity_unmappable_base_refuses_clearly(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=gravity\nID_LIKE=debian\nVERSION_ID=13\nPRETTY_NAME="Gravity Linux Custom"\n',
                has_dnf=False,
                has_rpm=False,
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertNotEqual(r.returncode, 0)
            self.assertIn('cannot map Gravity Linux base', r.stderr)
            self.assertIn('https://aurorasilicon.org', r.stderr)

    def test_gravity_unsupported_fedora_version_refuses_clearly(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=gravity\nID_LIKE=fedora\nVERSION_ID=42\nPRETTY_NAME="Gravity Linux 42"\n',
                rpms=['gravity-release'],
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertNotEqual(r.returncode, 0)
            self.assertIn('Gravity Linux on Fedora 44 and 45', r.stderr)

    def test_asahi_alarm_detect_and_dry_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=archarm\nPRETTY_NAME="Arch Linux ARM"\n',
                compatible=b'apple,j313\x00apple,t8103\x00apple,arm-platform\x00',
                chosen={'asahi,os-fw-version': '13.5', 'asahi,system-fw-version': '27.2'},
                has_dnf=False,
                has_rpm=False,
                has_pacman=True,
                pacman_pkgs=['asahi-meta', 'linux-asahi'],
                pacman_conf='[options]\n\n[asahi-alarm]\nServer = https://asahi-alarm.org\n\n[core]\n',
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\ndry_run_summary\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn('Source install: asahi-alarm', r.stdout)
            self.assertIn('https://aurorasilicon.org/alarm-aurora/testing/aarch64', r.stdout)
            self.assertIn('aurora-stub-tools', r.stdout)
            self.assertIn('update-aura', r.stdout)
            self.assertIn('sudo aurora-stub upgrade-stub', r.stdout)
            self.assertEqual((tmp / 'pacman.log').read_text(), '')

    def test_asahi_alarm_refusals(self):
        # 1. Plain ALARM without Asahi repo or packages.
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=archarm\nPRETTY_NAME="Arch Linux ARM"\n',
                has_dnf=False,
                has_rpm=False,
                has_pacman=True,
                pacman_pkgs=['base'],
                pacman_conf='[options]\n\n[core]\n',
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertNotEqual(r.returncode, 0)
            self.assertIn('Asahi Arch Linux ARM', r.stderr)

        # 2. Existing Aurora ALARM image (/etc/aurora/image-layout present).
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=archarm\nPRETTY_NAME="Arch Linux ARM"\n',
                has_dnf=False,
                has_rpm=False,
                has_pacman=True,
                pacman_pkgs=['linux-aurora'],
                pacman_conf='[options]\n\n[aurora]\n\n[core]\n',
                extra_files={'image-layout': 'v1\n'},
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertNotEqual(r.returncode, 0)
            self.assertIn('sudo pacman -Syu', r.stderr)

        # 3. Custom /etc/default/update-m1n1 pin.
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=archarm\nPRETTY_NAME="Arch Linux ARM"\n',
                has_dnf=False,
                has_rpm=False,
                has_pacman=True,
                pacman_pkgs=['asahi-meta', 'linux-asahi'],
                pacman_conf='[options]\n\n[asahi-alarm]\n\n[core]\n',
                extra_files={'update-m1n1.default': 'M1N1=/custom/m1n1.bin\n'},
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertNotEqual(r.returncode, 0)
            self.assertIn('sets its own Stage 2', r.stderr)

        # 4. Active pacman lock.
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=archarm\nPRETTY_NAME="Arch Linux ARM"\n',
                has_dnf=False,
                has_rpm=False,
                has_pacman=True,
                pacman_pkgs=['asahi-meta', 'linux-asahi'],
                pacman_conf='[options]\n\n[asahi-alarm]\n\n[core]\n',
                extra_files={'db.lck': ''},
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertNotEqual(r.returncode, 0)
            self.assertIn('pacman is running', r.stderr)

    def test_unsupported_distro_refuses_clearly(self):
        for os_rel in (
            'ID=ubuntu\nVERSION_ID=24.04\nPRETTY_NAME="Ubuntu 24.04"\n',
            'ID=fedora\nVERSION_ID=44\nPRETTY_NAME="Fedora Linux 44"\n',
        ):
            with self.subTest(os_rel=os_rel), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                setup, env = make_system_fixture(tmp, os_release=os_rel, rpms=[])
                r = subprocess.run(
                    ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\n'],
                    env=env, capture_output=True, text=True,
                )
                self.assertNotEqual(r.returncode, 0)
                self.assertIn('unsupported distribution', r.stderr)


class GravitySwitchPackages(unittest.TestCase):
    def test_gravity_atomic_swap_preserves_kernel_and_replaces_protected_metapackage(self):
        installed = [
            'kernel-16k', 'kernel-16k-core', 'kernel-16k-modules-extra',
            'gravity-platform-metapackage', 'gravity-platform-metapackage-core',
            'gravity-release', 'gravity-repos', 'gravity-logos', 'gravity-bootloader',
            'gravity-scripts', 'gravity-audio', 'beatdropd', 'gravity-x86', 'plymouth',
        ]
        commands = switch(installed, source_kind='gravity-fedora')
        self.assertEqual(commands[0], '-y mark user kernel-16k kernel-16k-core kernel-16k-modules-extra')
        do_cmds = [c for c in commands if ' do ' in f' {c} ']
        self.assertEqual(len(do_cmds), 1)
        do_cmd = do_cmds[0]
        self.assertIn('--setopt=protected_packages=', do_cmd)
        self.assertIn('--allow-vendor-change', do_cmd)
        self.assertIn('--allowerasing', do_cmd)
        install_part, remove_part = do_cmd.split('--action=remove', 1)
        for pkg in ('kernel-aurora', 'aura', 'uboot-aurora', 'update-aura',
                    'aurora-stub-tools', 'speakerguardd-v2', 'plymouth-theme-aurora',
                    'fex-emu-rootfs-fedora', 'mesa-aurora-fex-guest'):
            self.assertIn(pkg, install_part.split())
        for pkg in ('gravity-platform-metapackage', 'gravity-release', 'gravity-repos',
                    'gravity-logos', 'gravity-bootloader', 'gravity-audio', 'beatdropd', 'gravity-x86'):
            self.assertIn(pkg, remove_part.split())
        for kern in ('kernel-16k', 'kernel-16k-core', 'kernel-16k-modules-extra'):
            self.assertNotIn(kern, remove_part.split())
        self.assertEqual(commands[-1], '-y --allow-vendor-change upgrade')

    def test_gravity_idempotent_rerun_when_gravity_packages_already_removed(self):
        commands = switch(['aurora-release', 'aurora-repos', 'kernel-16k'], source_kind='gravity-fedora')
        self.assertEqual(commands[0], '-y mark user kernel-16k')
        self.assertIn('install --allowerasing --allow-vendor-change', commands[1])
        self.assertEqual(commands[-1], '-y --allow-vendor-change upgrade')


class AlarmUpgradeFlow(unittest.TestCase):
    def test_add_alarm_repository_is_idempotent_and_places_aurora_first(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            bin_dir = tmp / 'bin'
            bin_dir.mkdir()
            for tool in ('awk', 'cp', 'grep', 'mktemp', 'rm', 'test'):
                (bin_dir / tool).symlink_to(subprocess.check_output(['which', tool], text=True).strip())
            write_exec(bin_dir / 'curl', 'printf "FAKEKEY\\n" > "$3"\n')
            write_exec(bin_dir / 'pacman-key', 'printf "%s\\n" "$*" >> "$TEST_ROOT/pk.log"\n')
            pconf = tmp / 'pacman.conf'
            pconf.write_text('[options]\nHoldPkg = pacman\n\n[asahi-alarm]\nServer = https://asahi-alarm.org\n\n[core]\n')
            (tmp / 'pk.log').touch()
            env = {'PATH': str(bin_dir), 'TEST_ROOT': str(tmp)}
            cmd = script_body() + f'\nSUDO=\nPACMAN_CONF="{pconf}"\nadd_alarm_repository\nadd_alarm_repository\n'
            subprocess.run(['/bin/sh', '-c', cmd], env=env, check=True)
            text = pconf.read_text()
            self.assertEqual(text.count('[aurora]'), 1)
            self.assertLess(text.index('[aurora]'), text.index('[asahi-alarm]'))
            self.assertLess(text.index('[asahi-alarm]'), text.index('[core]'))
            self.assertTrue((tmp / 'pacman.conf.pre-aurora').is_file())
            self.assertNotIn('[aurora]', (tmp / 'pacman.conf.pre-aurora').read_text())
            pk_log = (tmp / 'pk.log').read_text()
            self.assertIn('--lsign-key A33623FB30665BEFAA0FFB6DE35EC749219B20F7', pk_log)

    def test_back_up_alarm_kernel_preserves_recovery_outside_boot_vmlinuz_glob(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            boot = tmp / 'boot'
            boot.mkdir()
            (boot / 'vmlinuz-linux-asahi').write_bytes(b'OLD-ASAHI-KERNEL')
            (boot / 'initramfs-linux-asahi.img').write_bytes(b'OLD-ASAHI-INITRD')
            grub_d = tmp / 'grub.d'
            grub_d.mkdir()
            cmd = (
                script_body()
                + f'\nSUDO=\nBOOT="{boot}"\nGRUB_D="{grub_d}"\n'
                + 'back_up_alarm_kernel\nback_up_alarm_kernel\n'
            )
            subprocess.run(['/bin/sh', '-c', cmd], check=True)
            self.assertEqual((boot / 'pre-aurora/vmlinuz-linux-asahi').read_bytes(), b'OLD-ASAHI-KERNEL')
            self.assertEqual((boot / 'pre-aurora/initramfs-linux-asahi.img').read_bytes(), b'OLD-ASAHI-INITRD')
            hook = grub_d / '41_aurora_previous_kernel'
            self.assertTrue(hook.is_file())
            self.assertEqual(hook.stat().st_mode & 0o111, 0o111)
            self.assertIn('Previous Asahi Linux kernel (recovery)', hook.read_text())

    def test_switch_alarm_packages_installs_full_stack_and_presets_units(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            bin_dir = tmp / 'bin'
            bin_dir.mkdir()
            for tool in ('grep', 'sed', 'test', 'printf'):
                (bin_dir / tool).symlink_to(subprocess.check_output(['which', tool], text=True).strip())
            (tmp / 'installed').write_text('linux-asahi-headers\nspeakersafetyd\nplymouth\n')
            (tmp / 'pacman.log').touch()
            (tmp / 'systemctl.log').touch()
            write_exec(
                bin_dir / 'pacman',
                'if [ "$1" = -Q ]; then grep -qx "$2" "$TEST_ROOT/installed"; exit $?; fi\n'
                'if [ "$1" = -Qlq ]; then printf "/usr/lib/systemd/system/aurora-stub-finish.service\\n"; exit 0; fi\n'
                'printf "%s\\n" "$*" >> "$TEST_ROOT/pacman.log"\n',
            )
            write_exec(bin_dir / 'systemctl', 'printf "%s\\n" "$*" >> "$TEST_ROOT/systemctl.log"\n')
            env = {'PATH': str(bin_dir), 'TEST_ROOT': str(tmp)}
            cmd = script_body() + '\nSUDO=\nswitch_alarm_packages >/dev/null\n'
            subprocess.run(['/bin/sh', '-c', cmd], env=env, check=True)
            pac = (tmp / 'pacman.log').read_text().strip()
            for pkg in ('linux-aurora', 'linux-aurora-headers', 'aura', 'uboot-aurora',
                        'update-aura', 'aurora-stub-tools', 'speakerguardd-v2',
                        'aurora-speaker-upgrade', 'plymouth-theme-aurora'):
                self.assertIn(pkg, pac.split())
            self.assertIn('--ask=4', pac.split())
            sys_log = (tmp / 'systemctl.log').read_text()
            self.assertIn('disable --now speakersafetyd.service', sys_log)
            self.assertIn('preset --preset-mode=enable-only aurora-stub-finish.service', sys_log)


class StubHandoffTests(unittest.TestCase):
    def run_handoff(self, chosen):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            dt = tmp / 'chosen'
            dt.mkdir()
            for k, v in chosen.items():
                (dt / k).write_bytes(v.encode() + b'\x00')
            cmd = (
                script_body()
                + f'\nDT_CHOSEN="{dt}"\n'
                + 'print_stub_handoff\n'
                + 'printf "STATE=%s|CMD=%s\\n" "$STUB_OFFER" "$STUB_NEXT_CMD"\n'
            )
            return subprocess.check_output(['/bin/sh', '-c', cmd], text=True)

    def test_case1_stub_below_27_2_offers_upgrade_stub(self):
        for chosen in (
            {'asahi,os-fw-version': '13.5', 'asahi,system-fw-version': '27.2'},
            {'os-fw-version': '26.6.2', 'system-fw-version': '27.2', 'm1n1-stage1-version': 'v1.6.1'},
            {'aurora,os-fw-version': '26.6.2', 'aurora,system-fw-version': '26.6.2'},
        ):
            with self.subTest(chosen=chosen):
                out = self.run_handoff(chosen)
                self.assertIn('STATE=upgrade-stub|CMD=sudo aurora-stub upgrade-stub', out)
                self.assertIn('sudo aurora-stub upgrade-stub', out)
                self.assertNotIn('upgrade-aura', out)
                if chosen.get('aurora,system-fw-version') == '26.6.2':
                    self.assertIn('Update macOS first', out)

    def test_case2_stub_27_2_with_older_aura_offers_upgrade_aura_beta(self):
        for chosen in (
            {
                'aurora,os-fw-version': '27.2',
                'aura,stage1-version': 'v1.0.0b21',
                'aurora,aura-stage2-version': 'v1.0.0b23',
            },
            {
                'aurora,os-fw-version': '27.2',
                'aura,stage1-version': 'v1.0.0b23',
                'aurora,aura-stage2-version': 'v1.0.0b22',
            },
            {
                'asahi,os-fw-version': '27.2',
                'asahi,m1n1-stage1-version': '1.6.1',
                'asahi,m1n1-stage2-version': '1.6.1',
            },
        ):
            with self.subTest(chosen=chosen):
                out = self.run_handoff(chosen)
                self.assertIn('STATE=upgrade-aura|CMD=sudo aurora-stub upgrade-aura --version beta', out)
                self.assertIn('sudo aurora-stub upgrade-aura --version beta', out)
                self.assertNotIn('upgrade-stub', out)

    def test_case3_stub_27_2_and_b23_pair_is_silent(self):
        out = self.run_handoff({
            'aurora,os-fw-version': '27.2',
            'aura,stage1-version': 'v1.0.0b23',
            'aurora,aura-stage2-version': 'v1.0.0b23',
        })
        self.assertEqual(out.strip(), 'STATE=none|CMD=')

    def test_wording_uses_upgrade_never_convert(self):
        text = SCRIPT.read_text()
        self.assertIsNone(re.search(r'\bconvert(?:s|ed|ing)?\b|\bconversion\b', text, re.IGNORECASE))


if __name__ == '__main__':
    unittest.main()
