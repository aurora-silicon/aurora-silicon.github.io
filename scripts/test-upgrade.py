#!/usr/bin/env python3
"""Verify upgrade.sh across Fedora Asahi, Asahi ALARM, Debian, NixOS, Gravity, and stub handoffs."""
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
    dpkg_pkgs=None,
    has_dnf=True,
    has_rpm=True,
    has_pacman=False,
    has_apt=False,
    has_gpg=False,
    has_nixos=False,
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
    apt_sources_list = tmp / 'apt' / 'sources.list'
    apt_sources_d = tmp / 'apt' / 'sources.list.d'
    apt_pref_d = tmp / 'apt' / 'preferences.d'
    apt_keyrings = tmp / 'apt' / 'keyrings'
    nixos_dir = tmp / 'nixos'
    for d in (apt_sources_d, apt_pref_d, apt_keyrings, nixos_dir):
        d.mkdir(parents=True, exist_ok=True)
    for rel, content in (extra_files or {}).items():
        p = tmp / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            p.write_bytes(content)
        else:
            p.write_text(content)

    # Link only core POSIX utilities needed by upgrade.sh so host pkg managers don't leak.
    for tool in (
        'awk', 'cat', 'cmp', 'cp', 'cut', 'env', 'grep', 'head', 'hostname', 'id',
        'install', 'ln', 'mkdir', 'mktemp', 'mv', 'printf', 'python3', 'readlink',
        'rm', 'sed', 'sha256sum', 'sort', 'stat', 'tail', 'test', 'touch', 'tr',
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
    for log_name in ('curl', 'dnf', 'pacman', 'apt', 'nixos-rebuild', 'aurora-stub'):
        (tmp / f'{log_name}.log').touch()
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
    if has_apt:
        (tmp / 'dpkg_pkgs').write_text(''.join(p + '\n' for p in (dpkg_pkgs or [])))
        write_exec(
            bin_dir / 'dpkg-query',
            'fmt="$3"; pat="$4"\n'
            'matched=0\n'
            'while IFS= read -r pkg; do\n'
            '  case "$pkg" in\n'
            '    $pat)\n'
            '      matched=1\n'
            '      if printf "%s" "$fmt" | grep -q "Package"; then\n'
            '        printf "install ok installed\\t%s\\n" "$pkg"\n'
            '      else\n'
            '        printf "install ok installed\\n"\n'
            '      fi\n'
            '      ;;\n'
            '  esac\n'
            'done < "$TEST_ROOT/dpkg_pkgs"\n'
            '[ "$matched" = 1 ]\n',
        )
        write_exec(bin_dir / 'apt-get', 'printf "%s\\n" "$*" >> "$TEST_ROOT/apt.log"\n')
    if has_gpg:
        write_exec(bin_dir / 'gpg', 'exit 0\n')
    if has_nixos:
        write_exec(bin_dir / 'nixos-rebuild', 'printf "%s\\n" "$*" >> "$TEST_ROOT/nixos-rebuild.log"\n')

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
        f'APT_SOURCES_LIST="{apt_sources_list}"\n'
        f'APT_SOURCES_D="{apt_sources_d}"\n'
        f'APT_PREF_D="{apt_pref_d}"\n'
        f'APT_KEYRINGS="{apt_keyrings}"\n'
        f'NIXOS_DIR="{nixos_dir}"\n'
        f'NIXOS_HOST=macbook\n'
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
                    chosen={'asahi,os-fw-version': '13.5', 'asahi,system-fw-version': '27.2', 'asahi,m1n1-stage1-version': 'v1.4.14'},
                    rpms=['asahi-repos', 'asahi-platform-metapackage', 'kernel-16k'],
                )
                r = subprocess.run(
                    ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\ndry_run_summary\n'],
                    env=env, capture_output=True, text=True,
                )
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertIn('[1/4] Source install: asahi-fedora', r.stdout)
                self.assertIn('Boot chain: m1n1', r.stdout)
                self.assertIn(f'https://aurorasilicon.org/fedora-aurora/{ver}/testing/aarch64', r.stdout)
                self.assertIn('sudo aurora-stub upgrade-stub', r.stdout)
                self.assertEqual((tmp / 'dnf.log').read_text(), '')
                self.assertEqual((tmp / 'aurora-stub.log').read_text(), '')

    def test_gravity_on_fedora_arch_and_debian_detect_and_dry_run(self):
        # 1. Gravity-on-Fedora (M4 and Neo).
        for board, soc in (('j713', 't8132'), ('j700', 't8140')):
            with self.subTest(variant='fedora', board=board), tempfile.TemporaryDirectory() as tmp:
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
                self.assertIn('sudo aurora-stub upgrade-stub', r.stdout)

        # 2. Gravity-on-Arch.
        with self.subTest(variant='arch'), tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=gravity\nID_LIKE=arch\nPRETTY_NAME="Gravity Linux Arch"\n',
                chosen={'os-fw-version': '26.6.2', 'system-fw-version': '27.2', 'm1n1-stage1-version': 'v1.6.1'},
                has_dnf=False,
                has_rpm=False,
                has_pacman=True,
                pacman_pkgs=['gravity-repos', 'beatdropd'],
                pacman_conf='[options]\n\n[gravity]\nServer = https://gravitylinux.org/arch\n\n[core]\n',
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\ndry_run_summary\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn('Source install: gravity-alarm', r.stdout)
            self.assertIn('https://aurorasilicon.org/alarm-aurora/testing/aarch64', r.stdout)
            self.assertIn('sudo aurora-stub upgrade-stub', r.stdout)

        # 3. Gravity-on-Debian.
        with self.subTest(variant='debian'), tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=gravity\nID_LIKE=debian\nPRETTY_NAME="Gravity Linux Debian"\n',
                chosen={'os-fw-version': '26.6.2', 'system-fw-version': '27.2'},
                has_dnf=False,
                has_rpm=False,
                has_apt=True,
                has_gpg=True,
                dpkg_pkgs=['gravity-repos', 'beatdropd', 'linux-image-6.12-gravity'],
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\ndry_run_summary\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn('Source install: gravity-debian', r.stdout)
            self.assertIn('https://aurorasilicon.org/debian-aurora/testing', r.stdout)
            self.assertIn('sudo aurora-stub upgrade-stub', r.stdout)

    def test_gravity_unmappable_base_and_unsupported_fedora_version_refuse_clearly(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=gravity\nID_LIKE=gentoo\nPRETTY_NAME="Gravity Linux Custom"\n',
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

    def test_asahi_alarm_detect_and_refusals(self):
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
            self.assertEqual((tmp / 'pacman.log').read_text(), '')

        for label, extra in (
            ('plain-alarm', dict(pacman_pkgs=['base'], pacman_conf='[options]\n[core]\n', expect='Asahi Arch Linux ARM')),
            ('aurora-image', dict(pacman_pkgs=['linux-aurora'], pacman_conf='[options]\n[aurora]\n[core]\n', extra_files={'image-layout': 'v1\n'}, expect='sudo pacman -Syu')),
            ('custom-pin', dict(pacman_pkgs=['asahi-meta', 'linux-asahi'], pacman_conf='[options]\n[asahi-alarm]\n[core]\n', extra_files={'update-m1n1.default': 'M1N1=/custom/m1n1.bin\n'}, expect='sets its own Stage 2')),
            ('pacman-lock', dict(pacman_pkgs=['asahi-meta', 'linux-asahi'], pacman_conf='[options]\n[asahi-alarm]\n[core]\n', extra_files={'db.lck': ''}, expect='pacman is running')),
        ):
            with self.subTest(label=label), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                expect = extra.pop('expect')
                setup, env = make_system_fixture(
                    tmp,
                    os_release='ID=archarm\nPRETTY_NAME="Arch Linux ARM"\n',
                    has_dnf=False,
                    has_rpm=False,
                    has_pacman=True,
                    **extra,
                )
                r = subprocess.run(
                    ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\n'],
                    env=env, capture_output=True, text=True,
                )
                self.assertNotEqual(r.returncode, 0)
                self.assertIn(expect, r.stderr)

    def test_asahi_debian_detect_dry_run_and_plain_debian_refusal(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=debian\nPRETTY_NAME="Debian GNU/Linux trixie/sid"\n',
                chosen={'asahi,os-fw-version': '13.5', 'asahi,system-fw-version': '27.2'},
                has_dnf=False,
                has_rpm=False,
                has_apt=True,
                has_gpg=True,
                dpkg_pkgs=['asahi-scripts', 'linux-image-6.12-asahi', 'bananas-archive-keyring'],
                extra_files={'apt/sources.list.d/bananas.sources': 'Types: deb\nURIs: https://bananas-archive.debian.net/bananas-archive\n'},
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\ndry_run_summary\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn('Source install: asahi-debian', r.stdout)
            self.assertIn('https://aurorasilicon.org/debian-aurora/testing', r.stdout)
            self.assertIn('aurora-stub-tools', r.stdout)
            self.assertIn('sudo aurora-stub upgrade-stub', r.stdout)
            self.assertEqual((tmp / 'apt.log').read_text(), '')

        # Plain Debian without Asahi/Bananas/Aurora markers refuses clearly.
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=debian\nPRETTY_NAME="Debian GNU/Linux 13"\n',
                has_dnf=False,
                has_rpm=False,
                has_apt=True,
                has_gpg=True,
                dpkg_pkgs=['base-files'],
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertNotEqual(r.returncode, 0)
            self.assertIn('does not appear to be an Asahi/Bananas or Aurora', r.stderr)

    def test_nixos_apple_silicon_detect_dry_run_and_plain_nixos_refusal(self):
        flake = (
            '{\n'
            '  inputs = {\n'
            '    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";\n'
            '    apple-silicon.url = "github:nix-community/nixos-apple-silicon";\n'
            '  };\n'
            '  outputs = { nixpkgs, apple-silicon, ... }: {\n'
            '    nixosConfigurations.macbook = nixpkgs.lib.nixosSystem {\n'
            '      system = "aarch64-linux";\n'
            '      modules = [ apple-silicon.nixosModules.apple-silicon-support ./configuration.nix ];\n'
            '    };\n'
            '  };\n'
            '}\n'
        )
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=nixos\nPRETTY_NAME="NixOS 26.05"\n',
                chosen={'asahi,os-fw-version': '27.2', 'aura,stage1-version': 'v1.0.0b21', 'aurora,aura-stage2-version': 'v1.0.0b23'},
                has_dnf=False,
                has_rpm=False,
                has_nixos=True,
                extra_files={'nixos/flake.nix': flake},
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\ndry_run_summary\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn('Source install: asahi-nixos', r.stdout)
            self.assertIn('Boot chain: aura', r.stdout)
            self.assertIn('github:aurora-silicon/nixos-aurora/channel-testing', r.stdout)
            self.assertIn('sudo aurora-stub upgrade-aura --version beta', r.stdout)
            self.assertEqual((tmp / 'nixos-rebuild.log').read_text(), '')

        # Plain NixOS without Apple Silicon references refuses clearly.
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=nixos\nPRETTY_NAME="NixOS 26.05"\n',
                has_dnf=False,
                has_rpm=False,
                has_nixos=True,
                extra_files={'nixos/configuration.nix': '{ pkgs, ... }: { networking.hostName = "plain"; }\n'},
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertNotEqual(r.returncode, 0)
            self.assertIn('does not reference Apple Silicon', r.stderr)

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
        self.assertIn('--setopt=clean_requirements_on_remove=False', do_cmd)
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
    def test_add_alarm_repository_is_idempotent_strips_gravity_and_places_aurora_first(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            bin_dir = tmp / 'bin'
            bin_dir.mkdir()
            for tool in ('awk', 'cp', 'grep', 'mktemp', 'rm', 'test'):
                (bin_dir / tool).symlink_to(subprocess.check_output(['which', tool], text=True).strip())
            write_exec(bin_dir / 'curl', 'printf "FAKEKEY\\n" > "$3"\n')
            write_exec(bin_dir / 'pacman-key', 'printf "%s\\n" "$*" >> "$TEST_ROOT/pk.log"\n')
            pconf = tmp / 'pacman.conf'
            pconf.write_text(
                '[options]\nHoldPkg = pacman\n\n'
                '[gravity]\nServer = https://gravitylinux.org/arch\n\n'
                '[asahi-alarm]\nServer = https://asahi-alarm.org\n\n'
                '[core]\n'
            )
            (tmp / 'pk.log').touch()
            env = {'PATH': str(bin_dir), 'TEST_ROOT': str(tmp)}
            cmd = script_body() + f'\nSUDO=\nPACMAN_CONF="{pconf}"\nadd_alarm_repository\nadd_alarm_repository\n'
            subprocess.run(['/bin/sh', '-c', cmd], env=env, check=True)
            text = pconf.read_text()
            self.assertEqual(text.count('[aurora]'), 1)
            self.assertNotIn('[gravity]', text)
            self.assertLess(text.index('[aurora]'), text.index('[asahi-alarm]'))
            self.assertLess(text.index('[asahi-alarm]'), text.index('[core]'))
            self.assertTrue((tmp / 'pacman.conf.pre-aurora').is_file())
            self.assertIn('[gravity]', (tmp / 'pacman.conf.pre-aurora').read_text())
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
            self.assertIn('grub-mkrelpath', hook.read_text())
            self.assertIn('Previous Linux kernel ($PRIOR recovery)', hook.read_text())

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


class DebianUpgradeFlow(unittest.TestCase):
    def test_add_debian_repository_verifies_key_disables_bananas_and_is_idempotent(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            bin_dir = tmp / 'bin'
            bin_dir.mkdir()
            for tool in ('awk', 'cat', 'cp', 'grep', 'install', 'mktemp', 'mv', 'rm', 'sed', 'test'):
                (bin_dir / tool).symlink_to(subprocess.check_output(['which', tool], text=True).strip())
            write_exec(bin_dir / 'curl', 'printf "FAKEASC\\n" > "$3"\n')
            write_exec(
                bin_dir / 'gpg',
                'if [ "$1" = --show-keys ]; then printf "fpr:::::::::EC1D8379B48ADD58D5C8A74E52BF31CC0019FCFE:\\n"; exit 0; fi\n'
                'printf "DEARMORED" > "$5"\n',
            )
            apt = tmp / 'apt'
            (apt / 'sources.list.d').mkdir(parents=True)
            (apt / 'preferences.d').mkdir(parents=True)
            (apt / 'keyrings').mkdir(parents=True)
            (apt / 'sources.list.d/bananas.sources').write_text(
                'Types: deb\nURIs: https://bananas-archive.debian.net/bananas-archive\nSuites: trixie-bananas\n'
            )
            (apt / 'sources.list').write_text(
                'deb https://deb.debian.org/debian testing main\n'
                'deb https://bananas.debian.net/debian trixie main\n'
            )
            env = {'PATH': str(bin_dir)}
            cmd = (
                script_body()
                + f'\nSUDO=\nAPT_SOURCES_LIST="{apt}/sources.list"\n'
                + f'APT_SOURCES_D="{apt}/sources.list.d"\nAPT_PREF_D="{apt}/preferences.d"\n'
                + f'APT_KEYRINGS="{apt}/keyrings"\n'
                + 'add_debian_repository\nadd_debian_repository\n'
            )
            subprocess.run(['/bin/sh', '-c', cmd], env=env, check=True)
            self.assertFalse((apt / 'sources.list.d/bananas.sources').exists())
            self.assertTrue((apt / 'sources.list.d/bananas.sources.pre-aurora.disabled').is_file())
            self.assertEqual((apt / 'keyrings/aurora-archive-keyring.gpg').read_bytes(), b'DEARMORED')
            aurora_src = (apt / 'sources.list.d/aurora.sources').read_text()
            self.assertIn('URIs: https://aurorasilicon.org/debian-aurora/testing', aurora_src)
            self.assertIn('Suites: aurora', aurora_src)
            self.assertIn('Pin-Priority: 995', (apt / 'preferences.d/aurora.pref').read_text())
            slist = (apt / 'sources.list').read_text()
            self.assertEqual(slist.count('# disabled-by-aurora-upgrade: '), 1)
            self.assertIn('deb https://deb.debian.org/debian testing main', slist)

    def test_add_debian_repository_refuses_wrong_fingerprint(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            bin_dir = tmp / 'bin'
            bin_dir.mkdir()
            for tool in ('awk', 'mktemp', 'rm'):
                (bin_dir / tool).symlink_to(subprocess.check_output(['which', tool], text=True).strip())
            write_exec(bin_dir / 'curl', 'printf "WRONGKEY\\n" > "$3"\n')
            write_exec(bin_dir / 'gpg', 'printf "fpr:::::::::DEADBEEF00000000000000000000000000000000:\\n"\n')
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\nSUDO=\nadd_debian_repository\n'],
                env={'PATH': str(bin_dir)}, capture_output=True, text=True,
            )
            self.assertNotEqual(r.returncode, 0)
            self.assertIn('does not match Aurora', r.stderr)

    def test_switch_debian_packages_keeps_old_kernel_and_installs_full_stack(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release='ID=debian\n',
                has_dnf=False,
                has_rpm=False,
                has_apt=True,
                has_gpg=True,
                dpkg_pkgs=[
                    'linux-image-6.12-asahi', 'linux-headers-6.12-asahi',
                    'bananas-archive-keyring', 'speakersafetyd', 'plymouth',
                ],
            )
            bin_dir = tmp / 'bin'
            (tmp / 'apt-mark.log').touch()
            (tmp / 'systemctl.log').touch()
            write_exec(bin_dir / 'apt-mark', 'printf "%s\\n" "$*" >> "$TEST_ROOT/apt-mark.log"\n')
            write_exec(bin_dir / 'systemctl', 'printf "%s\\n" "$*" >> "$TEST_ROOT/systemctl.log"\n')
            subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\nswitch_debian_packages >/dev/null\n'],
                env=env, check=True,
            )
            self.assertEqual((tmp / 'apt-mark.log').read_text().strip(), 'manual linux-image-6.12-asahi')
            self.assertIn('disable --now speakersafetyd.service', (tmp / 'systemctl.log').read_text())
            apt_cmds = (tmp / 'apt.log').read_text().splitlines()
            self.assertEqual(apt_cmds[0], 'update')
            install_words = apt_cmds[1].split()
            for pkg in ('aurora-archive-keyring', 'linux-image-aurora', 'linux-headers-aurora',
                        'aura', 'uboot-aurora', 'update-aura', 'aurora-stub-tools',
                        'speakerguardd-v2', 'plymouth-theme-aurora'):
                self.assertIn(pkg, install_words)
            self.assertIn('remove -y bananas-archive-keyring speakersafetyd', apt_cmds[2])
            self.assertEqual(apt_cmds[-1], 'full-upgrade -y')


class NixosUpgradeFlow(unittest.TestCase):
    def test_switch_nixos_flake_rewrites_apple_silicon_to_aurora_hardware_idempotently(self):
        orig = (
            '{\n'
            '  inputs = {\n'
            '    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";\n'
            '    apple-silicon.url = "github:nix-community/nixos-apple-silicon";\n'
            '  };\n'
            '  outputs = { nixpkgs, apple-silicon, ... }: {\n'
            '    nixosConfigurations.macbook = nixpkgs.lib.nixosSystem {\n'
            '      system = "aarch64-linux";\n'
            '      modules = [\n'
            '        apple-silicon.nixosModules.apple-silicon-support\n'
            '        { nixpkgs.overlays = [ apple-silicon.overlays.default ]; }\n'
            '        ./configuration.nix\n'
            '      ];\n'
            '    };\n'
            '  };\n'
            '}\n'
        )
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            nixdir = tmp / 'nixos'
            nixdir.mkdir()
            (nixdir / 'flake.nix').write_text(orig)
            (nixdir / 'flake.lock').write_text('{}\n')
            bin_dir = tmp / 'bin'
            bin_dir.mkdir()
            for tool in ('cp', 'mktemp', 'python3', 'rm', 'test'):
                (bin_dir / tool).symlink_to(subprocess.check_output(['which', tool], text=True).strip())
            (tmp / 'nix.log').touch()
            (tmp / 'rebuild.log').touch()
            write_exec(bin_dir / 'nix', 'printf "%s\\n" "$*" >> "$TEST_ROOT/nix.log"\n')
            write_exec(bin_dir / 'nixos-rebuild', 'printf "%s\\n" "$*" >> "$TEST_ROOT/rebuild.log"\n')
            env = {'PATH': str(bin_dir), 'TEST_ROOT': str(tmp)}
            cmd = (
                script_body()
                + f'\nSUDO=\nNIXOS_DIR="{nixdir}"\nNIXOS_HOST=macbook\nSOURCE=asahi-nixos\n'
                + 'switch_nixos_sources\nSOURCE=aurora-nixos\nswitch_nixos_sources\nupgrade_nixos_system\n'
            )
            subprocess.run(['/bin/sh', '-c', cmd], env=env, check=True)
            rewritten = (nixdir / 'flake.nix').read_text()
            self.assertEqual(rewritten.count('github:aurora-silicon/nixos-aurora/channel-testing'), 1)
            self.assertIn('aurora.nixosModules.hardware', rewritten)
            self.assertNotIn('apple-silicon.nixosModules', rewritten)
            self.assertNotIn('apple-silicon.overlays.default', rewritten)
            self.assertEqual((nixdir / 'flake.nix.pre-aurora').read_text(), orig)
            self.assertTrue((nixdir / 'flake.lock.pre-aurora').is_file())
            self.assertIn('flake update aurora', (tmp / 'nix.log').read_text())
            rebuild = (tmp / 'rebuild.log').read_text()
            self.assertIn(f'switch --flake {nixdir}#macbook', rebuild)
            self.assertIn('https://pkgs.aurorasilicon.org/nixos-aurora/cache', rebuild)

    def test_switch_nixos_legacy_configuration_generates_thin_flake(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            nixdir = tmp / 'nixos'
            nixdir.mkdir()
            (nixdir / 'configuration.nix').write_text('{ ... }: { imports = [ ./apple-silicon-support ]; }\n')
            cmd = (
                script_body()
                + f'\nSUDO=\nNIXOS_DIR="{nixdir}"\nNIXOS_HOST=macbook\nSOURCE=asahi-nixos\n'
                + 'switch_nixos_sources\n'
            )
            subprocess.run(['/bin/sh', '-c', cmd], check=True)
            generated = (nixdir / 'flake.nix').read_text()
            self.assertIn('github:aurora-silicon/nixos-aurora/channel-testing', generated)
            self.assertIn('aurora.nixosModules.hardware', generated)
            self.assertIn('./configuration.nix', generated)
            self.assertTrue((nixdir / 'configuration.nix.pre-aurora').is_file())

    def test_switch_nixos_custom_unrewritable_flake_refuses_safely(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            nixdir = tmp / 'nixos'
            nixdir.mkdir()
            custom = '{ description = "custom flake using nixos-apple-silicon via custom helper"; }\n'
            (nixdir / 'flake.nix').write_text(custom)
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + f'\nSUDO=\nNIXOS_DIR="{nixdir}"\nNIXOS_HOST=macbook\nSOURCE=asahi-nixos\nswitch_nixos_sources\n'],
                capture_output=True, text=True,
            )
            self.assertNotEqual(r.returncode, 0)
            self.assertIn('could not safely rewrite custom', r.stderr)
            self.assertEqual((nixdir / 'flake.nix').read_text(), custom)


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
                + 'printf "STATE=%s|CMD=%s|CHAIN=%s\\n" "$STUB_OFFER" "$STUB_NEXT_CMD" "$BOOT_CHAIN"\n'
            )
            return subprocess.check_output(['/bin/sh', '-c', cmd], text=True)

    def test_case1_stub_below_27_2_offers_upgrade_stub(self):
        for chosen in (
            {'asahi,os-fw-version': '13.5', 'asahi,system-fw-version': '27.2', 'asahi,m1n1-stage1-version': 'v1.4.14'},
            {'os-fw-version': '26.6.2', 'system-fw-version': '27.2', 'm1n1-stage1-version': 'v1.6.1'},
            {'aurora,os-fw-version': '26.6.2', 'aurora,system-fw-version': '26.6.2'},
        ):
            with self.subTest(chosen=chosen):
                out = self.run_handoff(chosen)
                self.assertIn('STATE=upgrade-stub|CMD=sudo aurora-stub upgrade-stub|', out)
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
                self.assertIn('STATE=upgrade-aura|CMD=sudo aurora-stub upgrade-aura --version beta|', out)
                self.assertIn('sudo aurora-stub upgrade-aura --version beta', out)
                self.assertNotIn('upgrade-stub', out)

    def test_case3_stub_27_2_and_b23_pair_is_silent(self):
        for os_fw in ('27.2', '27.3 beta', '28.0 beta', '27.2.1 beta', '27.10'):
            with self.subTest(os_fw=os_fw):
                out = self.run_handoff({
                    'aurora,os-fw-version': os_fw,
                    'aura,stage1-version': 'v1.0.0b23',
                    'aurora,aura-stage2-version': 'v1.0.0b23',
                })
                self.assertEqual(out.strip(), 'STATE=none|CMD=|CHAIN=aura')

    def test_beta_sysfw_and_unparseable_fw_handling(self):
        # 26.6.2 stub with 27.3 beta sysfw must NOT print "system firmware 27.2+ is required".
        out = self.run_handoff({
            'aurora,os-fw-version': '26.6.2',
            'aurora,system-fw-version': '27.3 beta',
        })
        self.assertIn('STATE=upgrade-stub|CMD=sudo aurora-stub upgrade-stub|', out)
        self.assertNotIn('Update macOS first', out)

        # 27.2 beta stub is pre-27.2 release -> upgrade-stub.
        out = self.run_handoff({
            'aurora,os-fw-version': '27.2 beta',
            'aurora,system-fw-version': '27.2',
        })
        self.assertIn('STATE=upgrade-stub|CMD=sudo aurora-stub upgrade-stub|', out)

        # Unparseable / empty firmware versions stay silent (unknown) with zero stderr.
        for bad in ('unknown', '27.', '.2', '27..2', '27.beta'):
            with self.subTest(bad=bad), tempfile.TemporaryDirectory() as tmp:
                dt = pathlib.Path(tmp) / 'chosen'
                dt.mkdir()
                (dt / 'aurora,os-fw-version').write_bytes(bad.encode() + b'\x00')
                r = subprocess.run(
                    ['/bin/sh', '-c', script_body() + f'\nDT_CHOSEN="{dt}"\nprint_stub_handoff\nprintf "STATE=%s\\n" "$STUB_OFFER"\n'],
                    capture_output=True, text=True, check=True,
                )
                self.assertEqual(r.stderr, '')
                self.assertEqual(r.stdout.strip(), 'STATE=unknown')

    def test_post_upgrade_stage2_flag_avoids_stale_dt_stage2_offer(self):
        with tempfile.TemporaryDirectory() as tmp:
            dt = pathlib.Path(tmp) / 'chosen'
            dt.mkdir()
            (dt / 'aurora,os-fw-version').write_bytes(b'27.2\x00')
            (dt / 'aura,stage1-version').write_bytes(b'v1.0.0b23\x00')
            (dt / 'aurora,aura-stage2-version').write_bytes(b'v1.0.0b22\x00')
            out = subprocess.check_output(
                ['/bin/sh', '-c', script_body() + f'\nDT_CHOSEN="{dt}"\nSTAGE2_JUST_UPDATED=1\nprint_stub_handoff\nprintf "STATE=%s\\n" "$STUB_OFFER"\n'],
                text=True,
            )
            self.assertEqual(out.strip(), 'STATE=none')

            # Older Stage 1 still gets the upgrade-aura offer even when Stage 2 was updated.
            (dt / 'aura,stage1-version').write_bytes(b'v1.0.0b21\x00')
            out = subprocess.check_output(
                ['/bin/sh', '-c', script_body() + f'\nDT_CHOSEN="{dt}"\nSTAGE2_JUST_UPDATED=1\nprint_stub_handoff\nprintf "STATE=%s|CMD=%s\\n" "$STUB_OFFER" "$STUB_NEXT_CMD"\n'],
                text=True,
            )
            self.assertIn('STATE=upgrade-aura|CMD=sudo aurora-stub upgrade-aura --version beta', out)

    def test_wording_uses_upgrade_never_convert(self):
        text = SCRIPT.read_text()
        self.assertIsNone(re.search(r'\bconvert(?:s|ed|ing)?\b|\bconversion\b', text, re.IGNORECASE))


class StubStepTests(unittest.TestCase):
    """G1: upgrade.sh runs the stub / Stage 1 step itself (now or at the next boot)."""

    OLD_ASAHI = {
        'asahi,os-fw-version': '13.5',
        'asahi,system-fw-version': '27.2',
        'asahi,m1n1-stage1-version': 'v1.4.14',
        'asahi,m1n1-stage2-version': 'v1.4.14',
    }
    OLD_AURORA = {
        'aurora,os-fw-version': '26.6.2',
        'aurora,system-fw-version': '27.2',
        'aura,stage1-version': 'v1.0.0b21',
        'aurora,aura-stage2-version': 'v1.0.0b21',
        'apfs-preboot-uuid': '11111111-2222-3333-4444-555555555555',
    }

    def fixture(self, tmp, chosen, *, sep=False, apfs=False, tty=True, stub_rc=0, systemctl=True, stub_msg=''):
        dt = tmp / 'chosen'
        dt.mkdir()
        for k, v in chosen.items():
            (dt / k).write_bytes(v.encode() + b'\x00')
        bin_dir = tmp / 'bin'
        bin_dir.mkdir()
        for tool in ('cat', 'chmod', 'date', 'grep', 'install', 'ln', 'mkdir', 'rm', 'sed', 'tee', 'test', 'tr', 'bash', 'sleep', 'script', 'sh'):
            found = subprocess.run(['which', tool], capture_output=True, text=True).stdout.strip()
            if found:
                (bin_dir / tool).symlink_to(found)
        (tmp / 'calls.log').touch()
        write_exec(bin_dir / 'aurora-stub',
                   'printf "aurora-stub %s\\n" "$*" >> "$TEST_ROOT/calls.log"\n'
                   'read -r line || line=EOF\n'
                   'printf "stdin=%s\\n" "$line" >> "$TEST_ROOT/calls.log"\n'
                   + (f'echo "aurora-stub: refusing: {stub_msg}" >&2\n' if stub_msg else '')
                   + f'exit {stub_rc}\n')
        write_exec(bin_dir / 'modprobe', 'printf "modprobe %s\\n" "$*" >> "$TEST_ROOT/calls.log"\n')
        write_exec(bin_dir / 'modinfo', 'exit 1\n')
        if systemctl:
            write_exec(bin_dir / 'systemctl',
                       'printf "systemctl %s\\n" "$*" >> "$TEST_ROOT/calls.log"\n'
                       'if [ "$1" = enable ]; then mkdir -p "$TEST_ROOT/units/multi-user.target.wants" && '
                       'ln -sfn "$TEST_ROOT/units/$2" "$TEST_ROOT/units/multi-user.target.wants/$2"; fi\n')
        units = tmp / 'units'
        units.mkdir()
        sep_dev = tmp / 'sep-pnon'
        if sep:
            sep_dev.touch()
        fs = tmp / 'filesystems'
        fs.write_text('nodev\tproc\n' + ('\tapfs\n' if apfs else '\text4\n'))
        tty_path = tmp / 'tty'
        if tty:
            tty_path.write_text('yes\n')
        setup = (
            f'SUDO=\nDT_CHOSEN="{dt}"\nSEP_DEV="{sep_dev}"\nPROC_FILESYSTEMS="{fs}"\n'
            f'STUB_TTY="{tty_path}"\nSTUB_STATE_DIR="{tmp}/state"\nSTUB_UNIT_DIR="{units}"\n'
            'YES=1\nDISTRO=fedora\n'
        )
        env = {'PATH': str(bin_dir), 'TEST_ROOT': str(tmp), 'HOME': str(tmp)}
        return setup, env

    def run_sh(self, tmp, setup, env, tail):
        return subprocess.run(['/bin/sh', '-c', script_body() + setup + tail],
                              env=env, capture_output=True, text=True)

    def test_asahi_kernel_defers_to_next_boot_with_6gb_grow_and_beta_stage1(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = self.fixture(tmp, self.OLD_ASAHI)
            r = self.run_sh(tmp, setup, env,
                            'detect_stub_handoff\nplan_stub_step\nprintf "STEP=%s|RUN=%s|WHY=%s\\n" "$STUB_STEP" "$STUB_RUN" "$STUB_STEP_WHY"\n')
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn('STEP=next-boot|RUN=upgrade-stub --version beta --grow-stub --grow-target-mb 5722|', r.stdout)
            self.assertIn('no Aurora APFS module or /dev/sep-pnon', r.stdout)
            # 5722 MiB is the 6 GB (decimal) stub aurora-stub and the installer create.
            self.assertEqual(5722 << 20, 5_999_951_872)

    def test_ready_kernel_runs_upgrade_stub_now_on_the_terminal_and_skips_reboot(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = self.fixture(tmp, self.OLD_AURORA, sep=True, apfs=True)
            r = self.run_sh(tmp, setup, env,
                            'STAGE2_JUST_UPDATED=1\nif run_stub_step; then echo STAGED; else echo REBOOT; fi\n')
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn('STAGED', r.stdout)
            self.assertIn('hold the power button', r.stdout)
            calls = (tmp / 'calls.log').read_text().splitlines()
            self.assertIn('aurora-stub upgrade-stub --version beta --grow-stub --grow-target-mb 5722', calls)
            self.assertIn('stdin=yes', calls)  # aurora-stub reads its prompts from the terminal
            self.assertFalse((tmp / 'units' / 'aurora-upgrade-stub.service').exists())

    def test_stage2_trial_pending_defers_stage1_to_next_boot(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            chosen = dict(self.OLD_AURORA, **{'aurora,os-fw-version': '27.2'})
            setup, env = self.fixture(tmp, chosen, sep=True, apfs=True)
            r = self.run_sh(tmp, setup, env,
                            'STAGE2_JUST_UPDATED=1\nSTAGE2_TRIAL=/esp/aurora/boot.bin.next\n'
                            'if run_stub_step; then echo STAGED; else echo REBOOT; fi\n')
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn('REBOOT', r.stdout)
            self.assertIn('Stage 2 trial must commit', r.stdout)
            calls = (tmp / 'calls.log').read_text()
            self.assertNotIn('aurora-stub ', calls)
            self.assertIn('systemctl enable aurora-upgrade-stub.service', calls)
            unit = (tmp / 'units' / 'aurora-upgrade-stub.service').read_text()
            for line in ('TTYPath=/dev/tty1', 'StandardInput=tty', 'Before=display-manager.service getty@tty1.service',
                         'After=local-fs.target systemd-user-sessions.service network-online.target aurora-stage2-commit.service',
                         f'ExecStart=/bin/bash {tmp}/state/stub-step.sh', 'WantedBy=multi-user.target'):
                self.assertIn(line, unit)
            script = (tmp / 'state' / 'stub-step.sh').read_text()
            self.assertIn('aurora-stub upgrade-aura --version beta\n', script)
            self.assertTrue((tmp / 'units' / 'multi-user.target.wants' / 'aurora-upgrade-stub.service').is_symlink())

    def test_boot_step_script_is_one_shot_and_honours_skip_and_run(self):
        for answer, expect_call in (('n\n', False), ('\n', True), ('y\n', True)):
            with self.subTest(answer=answer), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                setup, env = self.fixture(tmp, self.OLD_ASAHI, stub_rc=0)
                r = self.run_sh(tmp, setup, env, 'detect_stub_handoff\nplan_stub_step\narm_stub_step\n')
                self.assertEqual(r.returncode, 0, r.stderr)
                wants = tmp / 'units' / 'multi-user.target.wants' / 'aurora-upgrade-stub.service'
                self.assertTrue(wants.is_symlink())
                boot = subprocess.run(['bash', str(tmp / 'state' / 'stub-step.sh')], input=answer + '\n',
                                      env=env, capture_output=True, text=True, timeout=60)
                self.assertEqual(boot.returncode, 0, boot.stderr)
                self.assertFalse((tmp / 'units' / 'aurora-upgrade-stub.service').exists())
                self.assertFalse(wants.is_symlink() or wants.exists())
                calls = (tmp / 'calls.log').read_text()
                self.assertEqual('aurora-stub upgrade-stub --version beta --grow-stub --grow-target-mb 5722' in calls,
                                 expect_call)
                result = (tmp / 'state' / 'stub-step.result').read_text()
                self.assertIn('rc=0' if expect_call else 'skipped', result)
                self.assertIn('macOS 13.5 -> 27.2 (grown to 6 GB if smaller) + Aura v1.0.0b23', boot.stdout)

    def test_boot_step_failure_continues_boot_with_retry_hint(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = self.fixture(tmp, self.OLD_ASAHI, stub_rc=3)
            self.run_sh(tmp, setup, env, 'detect_stub_handoff\nplan_stub_step\narm_stub_step\n')
            boot = subprocess.run(['bash', str(tmp / 'state' / 'stub-step.sh')], input='y\n\n',
                                  env=env, capture_output=True, text=True, timeout=60)
            self.assertEqual(boot.returncode, 0)
            self.assertIn('stopped (exit 3)', boot.stdout)
            self.assertIn('Retry: sudo aurora-stub upgrade-stub --version beta --grow-stub --grow-target-mb 5722', boot.stdout)
            self.assertIn('rc=3', (tmp / 'state' / 'stub-step.result').read_text())

    RELOCATE_REFUSAL = ('live in-place move of a mounted root requires LUKS2+Btrfs (found plain-btrfs); '
                        'for an unencrypted boxed-in root without contiguous free space, run offline relocation')

    def test_plain_root_relocation_refusal_is_reported_as_blocked_without_retry(self):
        for msg in (self.RELOCATE_REFUSAL,
                    'only 0 MB contiguous unallocated space follows /dev/nvme0n1p4 (need 5722 MB); '
                    'refusing to shrink Linux or relocate automatically'):
            with self.subTest(msg=msg[:30]), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                setup, env = self.fixture(tmp, self.OLD_AURORA, sep=True, apfs=True, stub_rc=1, stub_msg=msg)
                r = self.run_sh(tmp, setup, env, 'if run_stub_step; then echo STAGED; else echo REBOOT; fi\n')
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertIn('Stub step blocked: offline relocation needed.', r.stdout)
                self.assertIn('fully upgraded and keeps booting', r.stdout)
                self.assertIn('curl -fsSL https://aurorasilicon.org/upgrade.sh | sh', r.stdout)
                self.assertIn('https://github.com/aurora-silicon/apfs/issues/200', r.stdout)
                self.assertNotIn('login reminder', r.stdout)
                self.assertIn('REBOOT', r.stdout)
                self.assertNotIn('runs once more at the next boot', r.stdout)
                self.assertFalse((tmp / 'units' / 'aurora-upgrade-stub.service').exists())
                self.assertIn(msg[:40], (tmp / 'state' / 'stub-step.log').read_text())

    def test_boot_step_reports_relocation_block(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = self.fixture(tmp, self.OLD_ASAHI, stub_rc=1, stub_msg=self.RELOCATE_REFUSAL)
            self.run_sh(tmp, setup, env, 'detect_stub_handoff\nplan_stub_step\narm_stub_step\n')
            boot = subprocess.run(['bash', str(tmp / 'state' / 'stub-step.sh')], input='y\n\n',
                                  env=env, capture_output=True, text=True, timeout=60)
            self.assertEqual(boot.returncode, 0, boot.stderr)
            self.assertIn('Stub step blocked: offline relocation needed.', boot.stdout)
            self.assertNotIn('Retry:', boot.stdout)
            self.assertIn('blocked-relocation', (tmp / 'state' / 'stub-step.result').read_text())

    def test_failed_now_step_arms_one_retry_at_next_boot(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = self.fixture(tmp, self.OLD_AURORA, sep=True, apfs=True, stub_rc=7)
            r = self.run_sh(tmp, setup, env, 'if run_stub_step; then echo STAGED; else echo REBOOT; fi\n')
            self.assertIn('REBOOT', r.stdout)
            self.assertIn('runs once more at the next boot', r.stdout)
            self.assertTrue((tmp / 'units' / 'aurora-upgrade-stub.service').exists())

    def test_blocked_sysfw_optout_nixos_and_current_never_run_or_arm(self):
        cases = (
            (dict(self.OLD_ASAHI, **{'asahi,system-fw-version': '26.6.2'}), '', 'blocked', 'Update macOS first'),
            (self.OLD_ASAHI, 'STUB_ALLOW=0\n', 'manual', 'Not run by this script (--no-stub-step)'),
            (self.OLD_ASAHI, 'DISTRO=nixos\n', 'manual', 'cannot arm a boot-time step'),
            ({'aurora,os-fw-version': '27.2', 'aura,stage1-version': 'v1.0.0b23',
              'aurora,aura-stage2-version': 'v1.0.0b23'}, '', 'none', 'nothing to do'),
        )
        for chosen, extra, step, text in cases:
            with self.subTest(step=step, extra=extra), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                setup, env = self.fixture(tmp, chosen)
                r = self.run_sh(tmp, setup + extra, env,
                                'if run_stub_step; then echo STAGED; else echo REBOOT; fi\nprintf "STEP=%s\\n" "$STUB_STEP"\n')
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertIn(f'STEP={step}', r.stdout)
                self.assertIn(text, r.stdout)
                self.assertIn('REBOOT', r.stdout)
                self.assertNotIn('aurora-stub ', (tmp / 'calls.log').read_text())
                self.assertFalse((tmp / 'units' / 'aurora-upgrade-stub.service').exists())

    def test_stage2_only_gap_is_closed_by_the_package_phase(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            chosen = {'aurora,os-fw-version': '27.2', 'aura,stage1-version': 'v1.0.0b23',
                      'aurora,aura-stage2-version': 'v1.0.0b21', 'apfs-preboot-uuid': 'x'}
            setup, env = self.fixture(tmp, chosen, sep=True, apfs=True)
            before = self.run_sh(tmp, setup, env, 'detect_stub_handoff\nplan_stub_step\nprintf "STEP=%s\\n" "$STUB_STEP"\n')
            self.assertIn('STEP=now', before.stdout)
            after = self.run_sh(tmp, setup, env, 'STAGE2_JUST_UPDATED=1\nrun_stub_step || :\nprintf "STEP=%s\\n" "$STUB_STEP"\n')
            self.assertIn('STEP=none', after.stdout)
            self.assertNotIn('aurora-stub ', (tmp / 'calls.log').read_text())

    def test_main_orders_packages_then_stub_step_then_reboot(self):
        overrides = (
            # Keep every state file the script may write under the test root.
            '\nUPGRADE_ORIGIN="$TEST_ROOT/upgrade-origin"\nSTUB_STATE_DIR="$TEST_ROOT/state"\n'
            '\nlog() { printf "%s\\n" "$1" >> "$TEST_ROOT/order.log"; }\n'
            'check_system() { DISTRO=fedora; STUB_STEP=${T_STEP}; log check_system; }\n'
            'confirm() { log confirm; }\nback_up_stage2() { log back_up_stage2; }\n'
            'add_repository() { log add_repository; }\nswitch_packages() { log switch_packages; }\n'
            'drop_muvm_fex_rootfs() { :; }\ncheck_boot_chain() { log check_boot_chain; }\n'
            'finish() { log finish; }\nrun_stub_step() { log run_stub_step; [ "$T_STAGED" = 1 ]; }\n'
            'reboot_now() { log reboot_now; }\n'
        )
        for step, staged, expected in (
            ('now', '1', ['check_system', 'confirm', 'modprobe apfs', 'back_up_stage2', 'add_repository',
                          'switch_packages', 'check_boot_chain', 'finish', 'run_stub_step']),
            ('next-boot', '0', ['check_system', 'confirm', 'back_up_stage2', 'add_repository', 'switch_packages',
                                'check_boot_chain', 'finish', 'run_stub_step', 'reboot_now']),
        ):
            with self.subTest(step=step), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                bin_dir = tmp / 'bin'
                bin_dir.mkdir()
                write_exec(bin_dir / 'modprobe', 'printf "modprobe %s\\n" "$*" >> "$TEST_ROOT/order.log"\n')
                write_exec(bin_dir / 'id', 'echo 0\n')
                env = {'PATH': f'{bin_dir}:/usr/bin:/bin', 'TEST_ROOT': str(tmp), 'T_STEP': step, 'T_STAGED': staged}
                r = subprocess.run(['/bin/sh', '-c', script_body() + overrides + 'main --yes\n'],
                                   env=env, capture_output=True, text=True)
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual((tmp / 'order.log').read_text().split('\n')[:-1], expected)

    def test_no_stub_step_option_and_dry_run_line(self):
        text = SCRIPT.read_text()
        self.assertIn('--no-stub-step) STUB_ALLOW=0 ;;', text)
        self.assertIn('Stub step: %s: aurora-stub %s%s', text)
        self.assertNotIn('nothing is staged or run silently', text)


if __name__ == '__main__':
    unittest.main()
