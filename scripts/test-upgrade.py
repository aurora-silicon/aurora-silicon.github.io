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
        self.assertEqual(commands[-2:], ['-y remove asahi-repos', '-y --allow-vendor-change upgrade'])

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


class RescueKernelNames(unittest.TestCase):
    """rescue.sh finds Aurora's Fedora kernel under its 7.3 and its 7.4 name."""

    SCRIPT = (ROOT / 'public' / 'rescue.sh').read_text()

    def newest(self, *packages):
        with tempfile.TemporaryDirectory() as tmp:
            sums = pathlib.Path(tmp) / 'sums'
            sums.write_text(''.join(f'{"0" * 64}  {p}\n' for p in packages))
            start = self.SCRIPT.index('newest() {')
            functions = self.SCRIPT[start:self.SCRIPT.index('\n}\n', start) + 3]
            start = self.SCRIPT.index('kernels() {')
            functions += self.SCRIPT[start:self.SCRIPT.index('\n}\n', start) + 3]
            return subprocess.check_output(
                ['sh', '-c', f'FEDORA=45\n{functions}kernels "{sums}" | cut -d" " -f1 | newest'], text=True).strip()

    def test_newest_kernel_in_a_release(self):
        old = 'kernel-aurora-core-7.3.0-86.fc45.aurora.aarch64.rpm'
        others = ('kernel-aurora-core-7.9.0-aurora1.1.fc44.aarch64.rpm', 'kernel-aurora-7.9.0-aurora1.1.fc45.aarch64.rpm',
                  'kernel-aurora-modules-extra-7.9.0-aurora1.1.fc45.aarch64.rpm')
        shared = [f'kernel-aurora-core-7.4.0-aurora{n}.1.fc45.aarch64.rpm' for n in (9, 10)]
        self.assertEqual(self.newest(old, *others), '7.3.0-86')
        self.assertEqual(self.newest(*others, shared[0]), '7.4.0-aurora9.1')
        self.assertEqual(self.newest(old, *shared), '7.4.0-aurora10.1')
        self.assertEqual(self.newest(*reversed(shared), old), '7.4.0-aurora10.1')

    def test_installer_takes_the_kernels_name_from_its_files(self):
        start = self.SCRIPT.index('    PACKAGE=$(rpm -qp')
        lines = self.SCRIPT[start:self.SCRIPT.index('\n}\n', start)]
        for krel, package in (('7.3.0-86.fc45.aurora.aarch64', '7.3.0-86.fc45.aurora.aarch64'),
                              ('7.4.0-aurora2', '7.4.0-aurora2.1.fc45.aarch64')):
            with self.subTest(krel=krel), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                write_exec(tmp / 'rpm', f'case $1 in -qpl) printf "%s\\n" /usr/lib/modules/{krel}/config '
                                        f'/usr/lib/modules/{krel}/vmlinuz ;; *) echo kernel-aurora-core-{package} ;; esac\n')
                out = subprocess.check_output(
                    ['sh', '-c', f'die() {{ exit 1; }}\nCORE_RPM=x.rpm\n{lines}\necho "$KREL $PACKAGE"'],
                    env=dict(os.environ, PATH=f'{tmp}:{os.environ["PATH"]}'), text=True).strip()
                self.assertEqual(out, f'{krel} kernel-aurora-core-{package}')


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
                self.assertIn('there is nothing you need to do', r.stdout)
                self.assertNotIn('aurora-stub upgrade-stub', r.stdout)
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
                self.assertIn('there is nothing you need to do', r.stdout)
                self.assertNotIn('aurora-stub upgrade-stub', r.stdout)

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
            self.assertIn('there is nothing you need to do', r.stdout)
            self.assertNotIn('aurora-stub upgrade-stub', r.stdout)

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
            self.assertIn('there is nothing you need to do', r.stdout)
            self.assertNotIn('aurora-stub upgrade-stub', r.stdout)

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
            self.assertIn('there is nothing you need to do', r.stdout)
            self.assertNotIn('aurora-stub upgrade-stub', r.stdout)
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
                    'linux-image-7.3.0-10-aurora', 'linux-image-7.4.0-aurora2',
                    'bananas-archive-keyring', 'speakersafetyd', 'plymouth', 'firefox-esr',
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
            install_words = next(c for c in apt_cmds if ' install -y --allow-downgrades ' in f' {c} ').split()
            self.assertIn('Dpkg::Options::=--force-overwrite', install_words)
            for pkg in ('aurora-archive-keyring', 'linux-image-aurora', 'linux-headers-aurora',
                        'aura', 'uboot-aurora', 'update-aura', 'aurora-stub-tools',
                        'speakerguardd-v2', 'plymouth-theme-aurora', 'firefox'):
                self.assertIn(pkg, install_words)
            self.assertTrue(any('remove -y bananas-archive-keyring speakersafetyd' in c for c in apt_cmds), apt_cmds)
            self.assertTrue(any('full-upgrade -y' in c for c in apt_cmds[3:]), apt_cmds)


class BootChainKernelNames(unittest.TestCase):
    """The final check finds Aurora's kernel under its 7.3 and its 7.4 name."""

    # Stop after the kernel's files were checked; Stage 2 has its own tests.
    STOP = '\nrun_stage2_updater() { echo "checked $kernel" >&3; exit 0; }\n'

    def check(self, function, boot_files, doubles, grub_cfg=''):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            boot = tmp / 'boot'
            (boot / 'grub').mkdir(parents=True)
            (boot / 'grub' / 'grub.cfg').write_text(grub_cfg)
            for name in boot_files:
                if name.startswith('dtb-'):
                    (boot / name).mkdir()
                else:
                    (boot / name).write_text('x')
            for name, body in doubles.items():
                write_exec(tmp / name, body)
            env = dict(os.environ, PATH=f'{tmp}:{os.environ["PATH"]}')
            setup = f'\nSUDO=\nBOOT="{boot}"\nESP="{tmp}/esp"\nGRUB_CFG="{boot}/grub/grub.cfg"\nGRUB_DEFAULT_D="{tmp}/grub.d"\n'
            run = subprocess.run(
                ['sh', '-c', 'exec 3>&1 >/dev/null\n' + script_body() + self.STOP + setup + function + '\n'],
                env=env, capture_output=True, text=True)
            self.assertEqual(run.returncode, 0, run.stderr)
            return run.stdout.strip()

    def test_fedora(self):
        # (kernel release, package version-release.arch), oldest first
        old = ('7.3.0-86.fc45.aurora.aarch64', '7.3.0-86.fc45.aurora.aarch64')
        new = ('7.4.0-aurora2', '7.4.0-aurora2.1.fc45.aarch64')
        for installed in ([old], [new], [old, new]):
            krel = installed[-1][0]
            with self.subTest(krel=krel, installed=len(installed)):
                files = ' '.join(f'/usr/lib/modules/{k}/config /usr/lib/modules/{k}/vmlinuz' for k, _ in installed)
                names = ' '.join(n for _, n in installed)
                doubles = {
                    'rpm': f'case $1 in -ql) printf "%s\\n" {files} ;; *) printf "%s\\n" {names} ;; esac\n',
                    'dracut': 'exit 0\n',
                    'grubby': f'echo /boot/vmlinuz-{krel}\n',
                }
                out = self.check('check_boot_chain', [f'vmlinuz-{krel}', f'initramfs-{krel}.img', f'dtb-{krel}'], doubles)
                self.assertEqual(out, f'checked {krel}')

    def test_debian(self):
        others = ['linux-image-aurora', 'linux-image-6.12-asahi', 'linux-image-arm64']
        for installed in (['7.3.0-10-aurora'], ['7.4.0-aurora2'], ['7.3.0-10-aurora', '7.4.0-aurora2']):
            krel = installed[-1]
            with self.subTest(installed=installed):
                packages = ' '.join(others + [f'linux-image-{k}' for k in installed])
                doubles = {
                    'dpkg-query': f'for p in {packages}; do case $p in $4) printf "install ok installed\\t%s\\n" "$p" ;; esac; done\n',
                    'dracut': 'exit 0\n', 'grub-install': 'exit 0\n', 'update-grub': 'exit 0\n',
                }
                out = self.check('check_debian_boot_chain', [f'vmlinuz-{krel}', f'initrd.img-{krel}'], doubles,
                                 grub_cfg=f'linux /vmlinuz-{krel}\n')
                self.assertEqual(out, f'checked {krel}')


class NixosUpgradeFlow(unittest.TestCase):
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


NIXOS_COMMUNITY_FLAKE = (
    '{\n'
    '  description = "NixOS on Apple Silicon";\n'
    '\n'
    '  inputs = {\n'
    '    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";\n'
    '    apple-silicon = {\n'
    '      url = "github:nix-community/nixos-apple-silicon";\n'
    '      inputs.nixpkgs.follows = "nixpkgs";\n'
    '    };\n'
    '  };\n'
    '\n'
    '  outputs = { self, nixpkgs, apple-silicon, ... }: {\n'
    '    nixosConfigurations.macbook = nixpkgs.lib.nixosSystem {\n'
    '      system = "aarch64-linux";\n'
    '      modules = [\n'
    '        apple-silicon.nixosModules.apple-silicon-support\n'
    '        { nixpkgs.overlays = [ apple-silicon.overlays.apple-silicon-overlay ]; }\n'
    '        ./configuration.nix\n'
    '      ];\n'
    '    };\n'
    '  };\n'
    '}\n'
)


def nixos_env(tmp, rebuild_body='', nix_body=''):
    """PATH doubles for nix, nixos-rebuild and git; logs land in tmp."""
    bin_dir = tmp / 'bin'
    bin_dir.mkdir()
    for tool in ('awk', 'cat', 'cmp', 'cp', 'grep', 'install', 'mktemp', 'python3', 'rm', 'sed', 'sha256sum', 'stat', 'test', 'tr'):
        (bin_dir / tool).symlink_to(subprocess.check_output(['which', tool], text=True).strip())
    for log in ('nix.log', 'rebuild.log', 'git.log'):
        (tmp / log).touch()
    write_exec(bin_dir / 'nix', 'printf "%s\\n" "$*" >> "$TEST_ROOT/nix.log"\n' + nix_body)
    write_exec(bin_dir / 'nixos-rebuild', 'printf "%s\\n" "$*" >> "$TEST_ROOT/rebuild.log"\n' + rebuild_body)
    write_exec(bin_dir / 'git', 'printf "%s\\n" "$*" >> "$TEST_ROOT/git.log"\n'
               'case "$*" in *rev-parse*) [ -n "$GIT_REPO" ] ;; esac\n')
    return {'PATH': str(bin_dir), 'TEST_ROOT': str(tmp), 'GIT_REPO': ''}


def nixos_run(tmp, nixdir, steps, env, source='asahi-nixos', extra=''):
    cmd = (script_body() + f'\nSUDO=\nNIXOS_DIR="{nixdir}"\nNIXOS_HOST=macbook\nSOURCE={source}\n'
           + extra + steps + '\n')
    return subprocess.run(['/bin/sh', '-c', cmd], env=env, capture_output=True, text=True)


class NixosAppleSiliconUpgrade(unittest.TestCase):
    """nixos-apple-silicon installs move onto Aurora's documented existing-system stack."""

    def test_community_flake_switches_modules_overlays_and_nixpkgs_and_reruns_cleanly(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            nixdir = tmp / 'nixos'
            nixdir.mkdir()
            (nixdir / 'flake.nix').write_text(NIXOS_COMMUNITY_FLAKE)
            (nixdir / 'flake.lock').write_text('{}\n')
            env = nixos_env(tmp)
            r = nixos_run(tmp, nixdir, 'switch_nixos_sources', env)
            self.assertEqual(r.returncode, 0, r.stderr)
            out = (nixdir / 'flake.nix').read_text()
            self.assertEqual(out.count('aurora.url = "github:aurora-silicon/nixos-aurora/channel-testing";'), 1)
            # Aurora's binary cache only matches Aurora's nixpkgs.
            self.assertIn('nixpkgs.follows = "aurora/nixpkgs";', out)
            self.assertNotIn('nixpkgs.url', out)
            self.assertIn('outputs = { aurora, self, nixpkgs, apple-silicon, ... }:', out)
            for module in ('aurora.inputs.apple-silicon.nixosModules.default', 'aurora.nixosModules.default',
                           'aurora.nixosModules.installed'):
                self.assertEqual(out.count(module), 1, module)
            self.assertIn('nixpkgs.overlays = [ aurora.inputs.apple-silicon.overlays.default aurora.overlays.default ];', out)
            self.assertIn('boot.loader.systemd-boot.enable = lib.mkForce false;', out)
            self.assertIn('aurora.desktop = lib.mkDefault "minimal";', out)
            self.assertIn(f'aurora.update.flake = lib.mkDefault "{nixdir}#macbook";', out)
            self.assertNotIn('apple-silicon.nixosModules.apple-silicon-support', out)
            self.assertNotIn('apple-silicon.overlays.apple-silicon-overlay', out)
            self.assertEqual((nixdir / 'flake.nix.pre-aurora').read_text(), NIXOS_COMMUNITY_FLAKE)
            self.assertEqual((nixdir / 'flake.lock.pre-aurora').read_text(), '{}\n')
            self.assertIn(f'flake lock {nixdir}', (tmp / 'nix.log').read_text())

            # The rewritten flake is detected as Aurora NixOS and re-runs as an update.
            r = nixos_run(tmp, nixdir, 'check_nixos >/dev/null; echo "SOURCE=$SOURCE"; switch_nixos_sources', env,
                          source='')
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn('SOURCE=aurora-nixos', r.stdout)
            self.assertEqual((nixdir / 'flake.nix').read_text(), out)
            self.assertEqual((nixdir / 'flake.nix.pre-aurora').read_text(), NIXOS_COMMUNITY_FLAKE)
            self.assertIn(f'flake update aurora --flake {nixdir}', (tmp / 'nix.log').read_text())

    def test_url_form_with_inputs_pattern_and_registry_nixpkgs(self):
        flake = (
            '{\n'
            '  inputs.apple-silicon.url = "github:tpwrules/nixos-apple-silicon";\n'
            '  outputs = { self, nixpkgs, ... }@inputs: {\n'
            '    nixosConfigurations.macbook = nixpkgs.lib.nixosSystem {\n'
            '      modules = [ inputs.apple-silicon.nixosModules.default ./configuration.nix\n'
            '        { nixpkgs.overlays = [ inputs.apple-silicon.overlays.default ]; } ];\n'
            '    };\n'
            '  };\n'
            '}\n'
        )
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            nixdir = tmp / 'nixos'
            nixdir.mkdir()
            (nixdir / 'flake.nix').write_text(flake)
            r = nixos_run(tmp, nixdir, 'switch_nixos_sources', nixos_env(tmp))
            self.assertEqual(r.returncode, 0, r.stderr)
            out = (nixdir / 'flake.nix').read_text()
            self.assertIn('  inputs.aurora.url = "github:aurora-silicon/nixos-aurora/channel-testing";\n', out)
            # nixpkgs came from the registry: it now follows Aurora's.
            self.assertIn('  inputs.nixpkgs.follows = "aurora/nixpkgs";\n', out)
            self.assertIn('outputs = { aurora, self, nixpkgs, ... }@inputs:', out)
            self.assertIn('[ aurora.inputs.apple-silicon.nixosModules.default aurora.nixosModules.default', out)
            self.assertIsNone(re.search(r'(?<!aurora\.)inputs\.apple-silicon\.(?:nixosModules|overlays)', out))

    def test_configuration_nix_local_copy_and_channel_import_get_a_flake(self):
        for imp in ('./apple-silicon-support', '<apple-silicon-support/apple-silicon-support>'):
            with self.subTest(imp=imp), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                nixdir = tmp / 'nixos'
                nixdir.mkdir()
                conf = ('{ config, lib, pkgs, ... }:\n{\n  imports =\n    [ ./hardware-configuration.nix\n'
                        f'      {imp}\n    ];\n  hardware.asahi.enable = true;\n'
                        '  boot.loader.systemd-boot.enable = true;\n}\n')
                (nixdir / 'configuration.nix').write_text(conf)
                env = nixos_env(tmp)
                env['GIT_REPO'] = '1'
                r = nixos_run(tmp, nixdir, 'switch_nixos_sources\nupgrade_nixos_system', env,
                              extra='nixos_stage2_dir() { return 1; }\n')
                # The rebuild ran; the Stage 2 check is covered elsewhere.
                self.assertIn("could not find Aurora's Stage 2", r.stderr)
                new_conf = (nixdir / 'configuration.nix').read_text()
                self.assertNotIn(imp, new_conf)
                self.assertIn('./hardware-configuration.nix', new_conf)
                self.assertIn('hardware.asahi.enable = true;', new_conf)
                self.assertEqual((nixdir / 'configuration.nix.pre-aurora').read_text(), conf)
                flake = (nixdir / 'flake.nix').read_text()
                self.assertIn('aurora.url = "github:aurora-silicon/nixos-aurora/channel-testing";', flake)
                self.assertIn('nixpkgs.follows = "aurora/nixpkgs";', flake)
                self.assertIn('nixosConfigurations."macbook"', flake)
                for module in ('aurora.inputs.apple-silicon.nixosModules.default', 'aurora.nixosModules.installed',
                               './configuration.nix', 'boot.loader.systemd-boot.enable = lib.mkForce false;'):
                    self.assertIn(module, flake)
                self.assertNotIn('--impure', flake)
                self.assertIn('add --intent-to-add -- flake.nix', (tmp / 'git.log').read_text())
                rebuild = (tmp / 'rebuild.log').read_text()
                self.assertIn(f'switch --flake {nixdir}#macbook --option extra-substituters', rebuild)
                self.assertNotIn('--impure', rebuild)
                # nixos-rebuild-ng (NixOS 25.11+) rejects unknown flags and adds the flake features itself.
                self.assertNotIn('--extra-experimental-features', rebuild)

    def test_configuration_nix_with_nix_path_lookups_rebuilds_impure(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            nixdir = tmp / 'nixos'
            nixdir.mkdir()
            (nixdir / 'configuration.nix').write_text(
                '{ ... }: { imports = [ ./apple-silicon-support <home-manager/nixos> ]; }\n')
            r = nixos_run(tmp, nixdir, 'switch_nixos_sources\nupgrade_nixos_system', nixos_env(tmp),
                          extra='nixos_stage2_dir() { return 1; }\n')
            self.assertIn('aurora-upgrade: --impure', (nixdir / 'flake.nix').read_text())
            self.assertIn('<home-manager/nixos>', (nixdir / 'configuration.nix').read_text())
            self.assertIn(f'switch --flake {nixdir}#macbook --impure', (tmp / 'rebuild.log').read_text())
            self.assertIn('rebuild with: sudo nixos-rebuild switch --impure', r.stdout)

    def test_unknown_apple_silicon_import_refuses_without_changes(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            nixdir = tmp / 'nixos'
            nixdir.mkdir()
            conf = '{ ... }: { imports = [ /opt/asahi/module.nix ]; hardware.asahi.enable = true; }\n'
            (nixdir / 'configuration.nix').write_text(conf)
            r = nixos_run(tmp, nixdir, 'switch_nixos_sources', nixos_env(tmp))
            self.assertNotEqual(r.returncode, 0)
            self.assertIn('could not find the apple-silicon-support import', r.stderr)
            self.assertEqual((nixdir / 'configuration.nix').read_text(), conf)
            self.assertFalse((nixdir / 'flake.nix').exists())


class NixosAuroraUpgrade(unittest.TestCase):
    """Older Aurora NixOS installs move onto the Beta channel."""

    def image_flake(self, url):
        return ('{\n  inputs.aurora.url = "' + url + '";\n'
                '  outputs = { aurora, ... }: { };\n}\n')

    def test_pinned_or_main_aurora_input_moves_to_channel_testing_and_channels_stay(self):
        cases = {
            'github:aurora-silicon/nixos-aurora/fd6219cd121d77ac0e23dbfe52299d712df90dc1':
                'github:aurora-silicon/nixos-aurora/channel-testing',
            'github:aurora-silicon/nixos-aurora': 'github:aurora-silicon/nixos-aurora/channel-testing',
            'github:aurora-silicon/nixos-aurora/main': 'github:aurora-silicon/nixos-aurora/channel-testing',
            'github:aurora-silicon/nixos-aurora/channel-testing': 'github:aurora-silicon/nixos-aurora/channel-testing',
            'github:aurora-silicon/nixos-aurora/channel-edge': 'github:aurora-silicon/nixos-aurora/channel-edge',
        }
        for before, after in cases.items():
            with self.subTest(before=before), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                nixdir = tmp / 'nixos'
                nixdir.mkdir()
                (nixdir / 'flake.nix').write_text(self.image_flake(before))
                r = nixos_run(tmp, nixdir, 'switch_nixos_sources', nixos_env(tmp), source='aurora-nixos')
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual((nixdir / 'flake.nix').read_text(), self.image_flake(after))
                self.assertIn(f'flake update aurora --flake {nixdir}', (tmp / 'nix.log').read_text())


class NixosWithoutPython(unittest.TestCase):
    def test_no_python3_on_path_uses_python_from_the_nixpkgs_registry(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            nixdir = tmp / 'nixos'
            nixdir.mkdir()
            flake = '{\n  inputs.aurora.url = "github:aurora-silicon/nixos-aurora/fd6219cd121d77ac0e23dbfe52299d712df90dc1";\n}\n'
            (nixdir / 'flake.nix').write_text(flake)
            real_python = subprocess.check_output(['which', 'python3'], text=True).strip()
            env = nixos_env(tmp, nix_body=(
                'if [ "$3" = shell ] && [ "$4" = nixpkgs#python3 ] && [ "$5" = -c ]; then\n'
                f'  shift 6; exec {real_python} "$@"\nfi\n'))
            (pathlib.Path(env['PATH']) / 'python3').unlink()
            r = nixos_run(tmp, nixdir, 'switch_nixos_sources', env, source='aurora-nixos')
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn('nixos-aurora/channel-testing', (nixdir / 'flake.nix').read_text())
            self.assertIn('shell nixpkgs#python3 -c python3 -', (tmp / 'nix.log').read_text())


class NixosRewriteNeverTruncates(unittest.TestCase):
    def test_python_that_prints_nothing_leaves_flake_and_configuration_unchanged(self):
        """A python3 that exits 0 without output (a broken helper) must never empty the user's files."""
        cases = (
            ('aurora-nixos', 'flake.nix', '{ inputs.aurora.url = "github:aurora-silicon/nixos-aurora/main"; }\n',
             'could not update the aurora input'),
            ('asahi-nixos', 'flake.nix', NIXOS_COMMUNITY_FLAKE, 'could not safely rewrite custom'),
            ('asahi-nixos', 'configuration.nix', '{ ... }: { imports = [ ./apple-silicon-support ]; }\n',
             'could not find the apple-silicon-support import'),
        )
        for source, name, text, message in cases:
            with self.subTest(source=source, name=name), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                nixdir = tmp / 'nixos'
                nixdir.mkdir()
                (nixdir / name).write_text(text)
                env = nixos_env(tmp)
                (pathlib.Path(env['PATH']) / 'python3').unlink()
                write_exec(pathlib.Path(env['PATH']) / 'python3', 'cat >/dev/null\nexit 0\n')
                r = nixos_run(tmp, nixdir, 'switch_nixos_sources', env, source=source)
                self.assertNotEqual(r.returncode, 0)
                self.assertIn(message, r.stderr)
                self.assertEqual((nixdir / name).read_text(), text)
                self.assertFalse((nixdir / 'flake.nix').exists() and name == 'configuration.nix')


class NixosEspAndStage2(unittest.TestCase):
    def test_nixos_apple_silicon_esp_at_boot_is_found(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp, os_release='ID=nixos\n', has_dnf=False, has_rpm=False, has_nixos=True,
                extra_files={'nixos/configuration.nix': '{ ... }: { imports = [ ./apple-silicon-support ]; }\n'},
            )
            write_exec(pathlib.Path(env['PATH']) / 'findmnt',
                       'case "$*" in "-n /boot/efi") exit 1 ;; "-n -o FSTYPE /boot") echo vfat ;; esac\nexit 0\n')
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup
                 + 'ESP=/boot/efi\nBOOT=/boot\ncheck_system\necho "ESP=$ESP GRUB_EFI=$GRUB_EFI"\n'],
                env=env, capture_output=True, text=True,
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn('ESP=/boot GRUB_EFI=/boot/EFI/BOOT/BOOTAA64.EFI', r.stdout)

    def test_upgrade_verifies_aurora_stage2_from_the_new_generation(self):
        for writes, ok in ((True, True), (False, False)):
            with self.subTest(writes=writes), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                nixdir = tmp / 'nixos'
                nixdir.mkdir()
                (nixdir / 'flake.nix').write_text('{ }\n')
                esp = tmp / 'esp'
                (esp / 'm1n1').mkdir(parents=True)
                (esp / 'm1n1' / 'boot.bin').write_bytes(b'ASAHI-M1N1+UBOOT')
                stage2 = tmp / 'stage2'
                stage2.mkdir()
                (stage2 / 'aura.bin').write_bytes(b'AURA')
                body = (f'printf "AURA-DTBS-UBOOT" > "{esp}/m1n1/boot.bin"\n' if writes else '')
                env = nixos_env(tmp, rebuild_body=body, nix_body=f'echo "{stage2}"\n')
                r = nixos_run(tmp, nixdir, 'upgrade_nixos_system\necho "S2=$STAGE2 JUST=$STAGE2_JUST_UPDATED"',
                              env, source='aurora-nixos', extra=f'ESP="{esp}"\n')
                if ok:
                    self.assertEqual(r.returncode, 0, r.stderr)
                    self.assertIn(f'S2={esp}/m1n1/boot.bin JUST=1', r.stdout)
                    self.assertIn('build --no-link --print-out-paths', (tmp / 'nix.log').read_text())
                    self.assertIn('config.system.build.auroraStage2', (tmp / 'nix.log').read_text())
                else:
                    self.assertNotEqual(r.returncode, 0)
                    self.assertIn("is not Aurora's Stage 2", r.stderr)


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

    def test_case1_stub_below_27_2_stays_and_asks_nothing(self):
        for chosen in (
            {'asahi,os-fw-version': '13.5', 'asahi,system-fw-version': '27.2', 'asahi,m1n1-stage1-version': 'v1.4.14'},
            {'os-fw-version': '26.6.2', 'system-fw-version': '27.2', 'm1n1-stage1-version': 'v1.6.1'},
            {'aurora,os-fw-version': '26.6.2', 'aurora,system-fw-version': '26.6.2'},
        ):
            with self.subTest(chosen=chosen):
                out = self.run_handoff(chosen)
                self.assertIn('STATE=keep|CMD=|', out)
                self.assertIn('there is nothing you need to do', out)
                self.assertNotIn('aurora-stub', out)
                self.assertNotIn('upgrade-aura', out)
                for alarm in ("isn't available", 'new install', 'Installer', 'Update macOS'):
                    self.assertNotIn(alarm, out)

    def test_question_comes_last_and_says_what_y_does(self):
        # The firmware note must not look like a refusal: what happens comes
        # first, the note after it, and the question names the upgrade.
        with tempfile.TemporaryDirectory() as tmp:
            dt = pathlib.Path(tmp)
            (dt / 'asahi,os-fw-version').write_bytes(b'13.5\x00')
            (dt / 'asahi,system-fw-version').write_bytes(b'27.2\x00')
            for distro in ('fedora', 'alarm', 'debian', 'nixos'):
                with self.subTest(distro=distro):
                    cmd = (script_body() + f'\nDT_CHOSEN="{dt}"\nDISTRO={distro} SOURCE=x YES=0 FEDORA=45\n'
                           + 'detect_stub_handoff\nconfirm\n')
                    run = subprocess.run(['setsid', '-w', '/bin/sh', '-c', cmd], text=True,
                                         capture_output=True)
                    out = run.stdout
                    order = [out.index(t) for t in (
                        'This upgrades your system to Aurora now. Your files and settings stay.',
                        '[3/4 & 4/4] Next', "Don't use the system until", 'stays on macOS 13.5 for now',
                        'Upgrade to Aurora now? [y/N]')]
                    self.assertEqual(order, sorted(order))
                    self.assertEqual(out.count('stays on macOS 13.5 for now'), 1)
                    self.assertNotIn('Continue?', out)
                    self.assertNotEqual(run.returncode, 0)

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
        self.assertIn('STATE=keep|CMD=|', out)
        self.assertNotIn('Update macOS to 27.2 or newer first', out)

        # 27.2 beta stub is pre-27.2 release -> stays.
        out = self.run_handoff({
            'aurora,os-fw-version': '27.2 beta',
            'aurora,system-fw-version': '27.2',
        })
        self.assertIn('STATE=keep|CMD=|', out)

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

DEBIAN_PREF = (
    "Explanation: Aurora's builds of hardware and desktop packages replace Debian's\n"
    "Explanation: packages of the same name, even when Debian has a newer version or\n"
    "Explanation: a target release (priority 990) is set; Aurora rebases its builds\n"
    "Explanation: onto Debian's updates.\n"
    "Package: *\n"
    "Pin: release o=Aurora Silicon, l=*based on Debian*\n"
    "Pin-Priority: 995\n"
    "\n"
    "Explanation: Aurora signs the packages of its other apt distributions with the\n"
    "Explanation: same key; none of those is for this system.\n"
    "Package: *\n"
    "Pin: release o=Aurora Silicon\n"
    "Pin-Priority: -1\n"
    "\n"
    "Explanation: Debian's own Asahi speaker stack never replaces Aurora's: its\n"
    "Explanation: profiles and daemon do not carry Aurora's protection.\n"
    "Package: asahi-audio alsa-ucm-conf-asahi speakersafetyd\n"
    "Pin: release o=Debian\n"
    "Pin-Priority: -1\n"
)

UBUNTU_FIREFOX_PREF = (
    "\n"
    "Explanation: Ubuntu's firefox package only installs the snap, and its version\n"
    "Explanation: is always higher. It must not replace Aurora's Firefox when\n"
    "Explanation: Aurora's package list is missing, such as after a failed update.\n"
    "Package: firefox\n"
    "Pin: release o=Ubuntu\n"
    "Pin-Priority: -1\n"
)


class DebianUbuntuSwarmFixes(unittest.TestCase):
    """Ubuntu routing (ubuntu-aurora feed), Debian stable refusal, pref text, and stock -> Aurora moves."""

    def detect(self, os_release, dpkg_pkgs, extra_files=None):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release=os_release,
                chosen={'asahi,os-fw-version': '13.5', 'asahi,system-fw-version': '27.2'},
                has_dnf=False,
                has_rpm=False,
                has_apt=True,
                has_gpg=True,
                dpkg_pkgs=dpkg_pkgs,
                extra_files=extra_files,
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\ndry_run_summary\n'],
                env=env, capture_output=True, text=True,
            )
            return r, (tmp / 'curl.log').read_text(), (tmp / 'apt.log').read_text()

    def test_ubuntu_asahi_routes_to_ubuntu_feed(self):
        r, curl_log, apt_log = self.detect(
            'ID=ubuntu\nID_LIKE=debian\nVERSION_ID="26.04"\nPRETTY_NAME="Ubuntu 26.04 LTS"\n',
            ['ubuntu-minimal', 'linux-image-6.18.0-1001-asahi'],
            {'apt/sources.list.d/ubuntu-asahi-ubuntu-asahi.sources':
             'Types: deb\nURIs: https://ppa.launchpadcontent.net/ubuntu-asahi/ubuntu-asahi/ubuntu/\n'},
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('Source install: asahi-ubuntu', r.stdout)
        self.assertIn('https://aurorasilicon.org/ubuntu-aurora/testing', r.stdout)
        self.assertNotIn('debian-aurora', r.stdout)
        self.assertIn('https://aurorasilicon.org/ubuntu-aurora/testing/dists/aurora/InRelease', curl_log)
        self.assertEqual(apt_log, '')

    def test_ubuntu_asahi_detected_by_package_without_ppa_source(self):
        r, _, _ = self.detect(
            'ID=ubuntu\nID_LIKE=debian\nVERSION_ID="26.04"\n', ['ubuntu-asahi', 'linux-image-7.3.0-1001-asahi-arm'],
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('Source install: asahi-ubuntu', r.stdout)

    def test_aurora_ubuntu_rerun_is_an_upgrade_not_a_refusal(self):
        r, curl_log, _ = self.detect(
            'ID=ubuntu\nID_LIKE=debian\nVERSION_ID="26.04"\nPRETTY_NAME="Aurora, based on Ubuntu 26.04"\n',
            ['aurora-archive-keyring', 'linux-image-aurora', 'asahi-scripts'],
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('Source install: aurora-ubuntu', r.stdout)
        self.assertIn('ubuntu-aurora/testing/dists/aurora/InRelease', curl_log)

    def test_aurora_debian_image_detected_as_aurora(self):
        # Aurora Debian images ship Aurora's own asahi-scripts build; they are Aurora installs.
        r, curl_log, _ = self.detect(
            'PRETTY_NAME="Aurora, based on Debian testing"\nID=debian\n',
            ['aurora-archive-keyring', 'linux-image-aurora', 'asahi-scripts'],
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('Source install: aurora-debian', r.stdout)
        self.assertIn('debian-aurora/testing/dists/aurora/InRelease', curl_log)

    def test_ubuntu_other_release_and_plain_ubuntu_refused(self):
        r, _, _ = self.detect(
            'ID=ubuntu\nID_LIKE=debian\nVERSION_ID="25.10"\n', ['linux-image-6.17.0-1001-asahi'],
        )
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('built for Ubuntu 26.04 (found: 25.10)', r.stderr)
        self.assertIn('do-release-upgrade', r.stderr)
        r, _, _ = self.detect('ID=ubuntu\nID_LIKE=debian\nVERSION_ID="26.04"\n', ['ubuntu-minimal'])
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('does not appear to be an Ubuntu Asahi or Aurora', r.stderr)

    def test_debian_stable_refused(self):
        r, _, _ = self.detect(
            'ID=debian\nVERSION_ID="13"\nVERSION_CODENAME=trixie\nPRETTY_NAME="Debian GNU/Linux 13 (trixie)"\n',
            ['asahi-scripts', 'linux-image-6.12-asahi'],
        )
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('built for Debian testing', r.stderr)
        self.assertIn("sudo sed -i -E 's/\\btrixie\\b/testing/g' /etc/apt/sources.list", r.stderr)
        self.assertIn('sudo apt update && sudo apt full-upgrade', r.stderr)

    def run_add_repo(self, vendor_setup):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            bin_dir = tmp / 'bin'
            bin_dir.mkdir()
            for tool in ('awk', 'cat', 'cp', 'grep', 'install', 'mktemp', 'mv', 'rm', 'sed', 'test'):
                (bin_dir / tool).symlink_to(subprocess.check_output(['which', tool], text=True).strip())
            write_exec(bin_dir / 'curl', 'printf "%s\\n" "$4" >> "$TEST_ROOT/curl.log"\nprintf "ASC\\n" > "$3"\n')
            write_exec(
                bin_dir / 'gpg',
                'if [ "$1" = --show-keys ]; then printf "fpr:::::::::EC1D8379B48ADD58D5C8A74E52BF31CC0019FCFE:\\n"; exit 0; fi\n'
                'printf "DEARMORED" > "$5"\n',
            )
            apt = tmp / 'apt'
            for d in ('sources.list.d', 'preferences.d', 'keyrings'):
                (apt / d).mkdir(parents=True)
            (apt / 'sources.list.d/ubuntu-asahi.sources').write_text(
                'Types: deb\nURIs: https://ppa.launchpadcontent.net/ubuntu-asahi/ubuntu-asahi/ubuntu/\n'
            )
            cmd = (
                script_body()
                + f'\nSUDO=\nAPT_SOURCES_LIST="{apt}/sources.list"\n'
                + f'APT_SOURCES_D="{apt}/sources.list.d"\nAPT_PREF_D="{apt}/preferences.d"\n'
                + f'APT_KEYRINGS="{apt}/keyrings"\n' + vendor_setup
                + 'add_debian_repository >/dev/null\n'
            )
            subprocess.run(['/bin/sh', '-c', cmd], env={'PATH': str(bin_dir), 'TEST_ROOT': str(tmp)}, check=True)
            return ((tmp / 'curl.log').read_text(),
                    (apt / 'sources.list.d/aurora.sources').read_text(),
                    (apt / 'preferences.d/aurora.pref').read_text(),
                    sorted(x.name for x in (apt / 'sources.list.d').iterdir()))

    def test_debian_pref_matches_aurora_archive_keyring_file(self):
        curl_log, src, pref, _ = self.run_add_repo('')
        self.assertIn('https://aurorasilicon.org/debian-aurora/aurora-debian-archive.asc', curl_log)
        self.assertIn('URIs: https://aurorasilicon.org/debian-aurora/testing', src)
        # Byte-identical to debian-aurora packages/aurora-archive-keyring/aurora.pref,
        # so installing that package takes the file over without a conffile prompt.
        self.assertEqual(pref, DEBIAN_PREF)

    def test_ubuntu_repository_uses_ubuntu_feed_key_and_pref(self):
        setup = (
            'ID=ubuntu\nID_LIKE=debian\nVERSION_ID=26.04\nDEBIAN_FEED=$UBUNTU_FEED\n'
            'DEBIAN_REPO=$UBUNTU_FEED/testing\nDEBIAN_KEY_FILE=$UBUNTU_KEY_FILE\nDEBIAN_VENDOR=Ubuntu\n'
        )
        curl_log, src, pref, names = self.run_add_repo(setup)
        self.assertIn('https://aurorasilicon.org/ubuntu-aurora/aurora-ubuntu-archive.asc', curl_log)
        self.assertIn('URIs: https://aurorasilicon.org/ubuntu-aurora/testing\n', src)
        self.assertIn('Suites: aurora\n', src)
        expected = (
            DEBIAN_PREF.replace("Debian's", "Ubuntu's")
            .replace('Debian has', 'Ubuntu has')
            .replace('based on Debian', 'based on Ubuntu')
            .replace('o=Debian', 'o=Ubuntu')
            + UBUNTU_FIREFOX_PREF
        )
        self.assertEqual(pref, expected)
        self.assertIn('ubuntu-asahi.sources.pre-aurora.disabled', names)

    def run_prefer(self, installed, aurora_index, bulk_ok=True):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            bin_dir = tmp / 'bin'
            bin_dir.mkdir()
            for tool in ('awk', 'cat', 'env', 'grep', 'mktemp', 'printf', 'rm', 'sed', 'sort', 'tr', 'head', 'tail', 'ls'):
                (bin_dir / tool).symlink_to(subprocess.check_output(['which', tool], text=True).strip())
            (tmp / 'Packages').write_text(aurora_index)
            (tmp / 'installed').write_text(''.join(f'install ok installed\t{p}\t{v}\n' for p, v in installed))
            write_exec(bin_dir / 'dpkg-query', 'cat "$TEST_ROOT/installed"\n')
            # dpkg --compare-versions A gt B for the simple versions used here.
            write_exec(bin_dir / 'dpkg', '[ "$1" = --compare-versions ] || exit 2\n'
                       '[ "$2" != "$4" ] && [ "$(printf "%s\\n%s\\n" "$2" "$4" | sort -V | tail -n 1)" = "$2" ]\n')
            write_exec(bin_dir / 'apt-helper', 'cat "$2"\n')
            write_exec(
                bin_dir / 'apt-get',
                'printf "%s\\n" "$*" >> "$TEST_ROOT/apt.log"\n'
                'case "$1" in indextargets) printf "%s\\n" "$TEST_ROOT/Packages"; exit 0 ;; esac\n'
                + ('exit 0\n' if bulk_ok else
                   'n=0; for a in "$@"; do case "$a" in Dpkg::*) ;; *=*) n=$((n+1)) ;; esac; done\n'
                   '[ "$n" -le 1 ] || exit 100\n'
                   'case "$*" in *gnome-shell=*) exit 100 ;; esac\nexit 0\n'),
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + f'\nSUDO=\nAPT_HELPER="{bin_dir}/apt-helper"\nprefer_aurora_debian_packages\n'],
                env={'PATH': str(bin_dir), 'TEST_ROOT': str(tmp)}, capture_output=True, text=True,
            )
            log = (tmp / 'apt.log').read_text().splitlines() if (tmp / 'apt.log').exists() else []
            return r, log

    INDEX = (
        'Package: pipewire\nVersion: 1.6.12-1+aurora2\nArchitecture: arm64\n\n'
        'Package: gnome-shell\nVersion: 51.0-3+aurora1\nArchitecture: arm64\n\n'
        'Package: gnome-shell\nVersion: 51.0-4+aurora1\nArchitecture: arm64\n\n'
        'Package: mesa-vulkan-drivers\nVersion: 27.0.0-1\nArchitecture: arm64\n\n'
        'Package: aura\nVersion: 1.0.0-2\nArchitecture: arm64\n\n'
    )

    def test_stock_packages_newer_than_aurora_are_moved_to_aurora(self):
        r, log = self.run_prefer(
            [('pipewire', '1.6.13-1'), ('gnome-shell', '51.0-5'), ('mesa-vulkan-drivers', '27.0.0-1'),
             ('bash', '5.3-1'), ('firefox', '163.0-1')],
            self.INDEX,
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        installs = [line for line in log if ' install ' in f' {line} ']
        self.assertEqual(len(installs), 1, log)
        words = installs[0].split()
        self.assertIn('--allow-downgrades', words)
        self.assertIn('--no-remove', words)
        self.assertIn('pipewire=1.6.12-1+aurora2', words)
        self.assertIn('gnome-shell=51.0-4+aurora1', words)  # highest Aurora version
        for w in words:
            self.assertFalse(w.startswith(('mesa-vulkan-drivers=', 'bash=', 'firefox=', 'aura=')), w)

    def test_all_on_aurora_is_a_no_op(self):
        r, log = self.run_prefer([('pipewire', '1.6.12-1+aurora2'), ('aura', '1.0.0-2')], self.INDEX)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual([line for line in log if line.startswith('install')], [])

    def test_unswitchable_package_is_reported_not_fatal(self):
        r, log = self.run_prefer([('pipewire', '1.6.13-1'), ('gnome-shell', '51.0-5')], self.INDEX, bulk_ok=False)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('stay on the stock build', r.stderr)
        self.assertIn('gnome-shell', r.stderr)
        self.assertNotIn('pipewire', r.stderr.split('stock build')[1].split('\n')[0])
        self.assertTrue(any('pipewire=1.6.12-1+aurora2' in line and 'gnome' not in line for line in log), log)

    def test_wget_fallback_when_curl_is_missing(self):
        # Asahi (Bananas) Debian GNOME ships wget but not curl.
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            bin_dir = tmp / 'bin'
            bin_dir.mkdir()
            write_exec(bin_dir / 'wget', 'printf "%s\\n" "$*" >> "$TEST_ROOT/wget.log"\nexit 0\n')
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\ncurl -fsSL -o /dev/null https://example.invalid/InRelease && echo OK\n'
                 'curl -I https://example.invalid/ || echo REFUSED\n'],
                env={'PATH': str(bin_dir), 'TEST_ROOT': str(tmp)}, capture_output=True, text=True,
            )
            self.assertEqual(r.returncode, 0, r.stderr)
            self.assertIn('OK', r.stdout)
            self.assertIn('REFUSED', r.stdout)
            self.assertEqual((tmp / 'wget.log').read_text(), '-q -O /dev/null https://example.invalid/InRelease\n')

    def test_interrupted_run_is_finished_before_the_switch(self):
        # A previous run that died in dpkg (file conflict) leaves unconfigured
        # packages; the rerun must finish it instead of failing apt's checks.
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp, os_release='ID=debian\n', has_dnf=False, has_rpm=False, has_apt=True, has_gpg=True,
                dpkg_pkgs=['linux-image-6.12-asahi'],
            )
            bin_dir = tmp / 'bin'
            write_exec(bin_dir / 'apt-get', 'printf "%s\\n" "$*" >> "$TEST_ROOT/apt.log"\n[ "$1" = check ] && exit 100\nexit 0\n')
            write_exec(bin_dir / 'dpkg', 'printf "dpkg %s\\n" "$*" >> "$TEST_ROOT/apt.log"\n')
            write_exec(bin_dir / 'apt-mark', 'exit 0\n')
            subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\nSOURCE=asahi-debian\nswitch_debian_packages >/dev/null\n'],
                env=env, check=True,
            )
            cmds = (tmp / 'apt.log').read_text().splitlines()
            i_cfg = next(i for i, c in enumerate(cmds) if c.startswith('dpkg --configure -a'))
            i_fix = next(i for i, c in enumerate(cmds) if 'Dpkg::Options::=--force-overwrite' in c and 'install -f -y' in c)
            i_inst = next(i for i, c in enumerate(cmds) if ' install -y --allow-downgrades ' in f' {c} ')
            self.assertLess(i_cfg, i_fix)
            self.assertLess(i_fix, i_inst)

    def test_grub_snippet_puts_newest_aurora_kernel_first(self):
        # Asahi's 7.3.8/7.3.9 kernels sort above Aurora's 7.3.0-N-aurora in Debian's GRUB,
        # and Aurora's 7.4 kernels are named 7.4.0-auroraN.
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            bin_dir = tmp / 'bin'
            bin_dir.mkdir()
            for tool in ('cat', 'grep', 'install', 'mktemp', 'rm', 'ls', 'sort', 'sed', 'test'):
                (bin_dir / tool).symlink_to(subprocess.check_output(['which', tool], text=True).strip())
            subprocess.run(
                ['/bin/sh', '-c', script_body() + f'\nSUDO=\nGRUB_DEFAULT_D="{tmp}/grub.d"\ninstall_grub_aurora_first\n'],
                env={'PATH': str(bin_dir)}, check=True,
            )
            snippet = (tmp / 'grub.d/49-aurora-kernel-first.cfg').read_text()
            boot = tmp / 'boot'
            boot.mkdir()
            for k in ('7.3.8+deb14-asahi', '7.3.9+deb14-asahi', '7.3.0-9-aurora', '7.3.0-10-aurora'):
                (boot / f'vmlinuz-{k}').touch()
                (boot / f'initrd.img-{k}').touch()
            probe = snippet.replace('/boot/', f'{boot}/') + '\nprintf "%s" "$GRUB_TOP_LEVEL"\n'
            r = subprocess.run(['/bin/sh', '-c', probe], env={'PATH': str(bin_dir)}, capture_output=True, text=True)
            self.assertEqual(r.stdout, f'{boot}/vmlinuz-7.3.0-10-aurora')
            # 7.4.0-auroraN (with initrd) beats 7.3.0-10-aurora, and a kernel without initrd is skipped.
            (boot / 'vmlinuz-7.4.0-aurora27').touch()
            (boot / 'initrd.img-7.4.0-aurora27').touch()
            (boot / 'vmlinuz-7.4.0-aurora28').touch()  # no initrd -> skipped
            (boot / 'vmlinuz-7.4.0-aurora27-debug').touch()  # non-numeric suffix -> ignored
            (boot / 'initrd.img-7.4.0-aurora27-debug').touch()
            r = subprocess.run(['/bin/sh', '-c', probe], env={'PATH': str(bin_dir)}, capture_output=True, text=True)
            self.assertEqual(r.stdout, f'{boot}/vmlinuz-7.4.0-aurora27')
            # Release beats its own -rc.
            (boot / 'vmlinuz-7.5.0-rc1-aurora1').touch()
            (boot / 'initrd.img-7.5.0-rc1-aurora1').touch()
            (boot / 'vmlinuz-7.5.0-aurora1').touch()
            (boot / 'initrd.img-7.5.0-aurora1').touch()
            r = subprocess.run(['/bin/sh', '-c', probe], env={'PATH': str(bin_dir)}, capture_output=True, text=True)
            self.assertEqual(r.stdout, f'{boot}/vmlinuz-7.5.0-aurora1')
            # An administrator's own GRUB_TOP_LEVEL wins.
            r = subprocess.run(['/bin/sh', '-c', 'GRUB_TOP_LEVEL=/boot/vmlinuz-x\n' + probe],
                               env={'PATH': str(bin_dir)}, capture_output=True, text=True)
            self.assertEqual(r.stdout, '/boot/vmlinuz-x')
            # No Aurora kernel yet: leave GRUB's order alone.
            for p in boot.glob('*aurora*'):
                p.unlink()
            r = subprocess.run(['/bin/sh', '-c', probe], env={'PATH': str(bin_dir)}, capture_output=True, text=True)
            self.assertEqual(r.stdout, '')
            # Already-current update-aura conffile is preserved untouched; an older -aurora-only snippet is updated.
            cfg_file = tmp / 'grub.d/49-aurora-kernel-first.cfg'
            cfg_file.write_text('# custom update-aura conffile -aurora[0-9]*$\n')
            subprocess.run(
                ['/bin/sh', '-c', script_body() + f'\nSUDO=\nGRUB_DEFAULT_D="{tmp}/grub.d"\ninstall_grub_aurora_first\n'],
                env={'PATH': str(bin_dir)}, check=True,
            )
            self.assertIn('# custom update-aura conffile', cfg_file.read_text())
            cfg_file.write_text('ls -1 /boot/vmlinuz-*-aurora\n')
            subprocess.run(
                ['/bin/sh', '-c', script_body() + f'\nSUDO=\nGRUB_DEFAULT_D="{tmp}/grub.d"\ninstall_grub_aurora_first\n'],
                env={'PATH': str(bin_dir)}, check=True,
            )
            self.assertIn('-aurora[0-9]*$', cfg_file.read_text())

    GRUB_CFG_OLD_GRUB = (
        "### BEGIN /etc/grub.d/10_linux ###\n"
        "menuentry 'Debian GNU/Linux' --class debian $menuentry_id_option 'gnulinux-simple-c7e6' {\n"
        "\tlinux\t/vmlinuz-7.3.8+deb14-asahi root=UUID=c7e6 ro quiet\n"
        "\tinitrd\t/initrd.img-7.3.8+deb14-asahi\n}\n"
        "submenu 'Advanced options for Debian GNU/Linux' $menuentry_id_option 'gnulinux-advanced-c7e6' {\n"
        "\tmenuentry 'Debian GNU/Linux, with Linux 7.3.8+deb14-asahi' --class debian $menuentry_id_option 'gnulinux-7.3.8+deb14-asahi-advanced-c7e6' {\n"
        "\t\tlinux\t/vmlinuz-7.3.8+deb14-asahi root=UUID=c7e6 ro quiet\n\t}\n"
        "\tmenuentry 'Debian GNU/Linux, with Linux 7.3.0-10-aurora' --class debian $menuentry_id_option 'gnulinux-7.3.0-10-aurora-advanced-c7e6' {\n"
        "\t\tlinux\t/vmlinuz-7.3.0-10-aurora root=UUID=c7e6 ro quiet\n\t}\n"
        "\tmenuentry 'Debian GNU/Linux, with Linux 7.3.0-10-aurora (recovery mode)' --class debian $menuentry_id_option 'gnulinux-7.3.0-10-aurora-recovery-c7e6' {\n"
        "\t\tlinux\t/vmlinuz-7.3.0-10-aurora root=UUID=c7e6 ro single\n\t}\n}\n"
    )

    def run_grub_check(self, cfg_text):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            bin_dir = tmp / 'bin'
            bin_dir.mkdir()
            for tool in ('grep', 'sed', 'head', 'printf'):
                (bin_dir / tool).symlink_to(subprocess.check_output(['which', tool], text=True).strip())
            cfg = tmp / 'grub.cfg'
            cfg.write_text(cfg_text)
            return subprocess.run(
                ['/bin/sh', '-c', script_body() + f'\nSUDO=\nGRUB_CFG="{cfg}"\ncheck_grub_boots_kernel 7.3.0-10-aurora && echo BOOTS-AURORA\n'],
                env={'PATH': str(bin_dir)}, capture_output=True, text=True,
            )

    def test_old_grub_without_top_level_is_refused_with_the_exact_setting(self):
        # GRUB < 2.12 (bookworm-era Asahi Debian) ignores GRUB_TOP_LEVEL.
        r = self.run_grub_check(self.GRUB_CFG_OLD_GRUB)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('boots kernel 7.3.8+deb14-asahi by default', r.stderr)
        self.assertIn('needs GRUB 2.12 or later', r.stderr)
        self.assertIn('GRUB_DEFAULT="gnulinux-advanced-c7e6>gnulinux-7.3.0-10-aurora-advanced-c7e6"', r.stderr)

    def test_grub_with_aurora_first_passes(self):
        cfg = self.GRUB_CFG_OLD_GRUB.replace(
            "\tlinux\t/vmlinuz-7.3.8+deb14-asahi root=UUID=c7e6 ro quiet\n\tinitrd",
            "\tlinux\t/vmlinuz-7.3.0-10-aurora root=UUID=c7e6 ro quiet\n\tinitrd", 1)
        r = self.run_grub_check(cfg)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('BOOTS-AURORA', r.stdout)

    def run_switch(self, source, dpkg_pkgs):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp, os_release='ID=debian\n', has_dnf=False, has_rpm=False, has_apt=True, has_gpg=True,
                dpkg_pkgs=dpkg_pkgs,
            )
            write_exec(tmp / 'bin' / 'apt-mark', 'exit 0\n')
            subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + f'\nSOURCE={source}\nswitch_debian_packages >/dev/null\n'],
                env=env, check=True,
            )
            return (tmp / 'apt.log').read_text()

    def test_force_overwrite_only_while_the_vendor_switch_is_unfinished(self):
        # A re-run or update on an Aurora system never overwrites other packages' files.
        log = self.run_switch('aurora-debian', ['linux-image-7.3.0-10-aurora', 'linux-image-aurora', 'aurora-archive-keyring'])
        self.assertIn('install -y --allow-downgrades', log)
        self.assertNotIn('force-overwrite', log)
        log = self.run_switch('aurora-ubuntu', ['linux-image-7.3.0-10-aurora', 'aurora-archive-keyring'])
        self.assertNotIn('force-overwrite', log)
        # First run from Asahi/Bananas.
        self.assertIn('-o Dpkg::Options::=--force-overwrite install -y --allow-downgrades',
                      self.run_switch('asahi-debian', ['linux-image-7.3.8+deb14-asahi']))
        # A first run that stopped half way is detected as aurora-debian, but
        # Asahi's packages are still installed: the switch is not finished.
        self.assertIn('force-overwrite',
                      self.run_switch('aurora-debian', ['linux-image-aurora', 'firmware-apple-avd']))

    def test_unset_home_does_not_abort_the_upgrade(self):
        # Seen in the qemu run: upgrade.sh from a systemd unit died "HOME: parameter not set".
        r = subprocess.run(['/bin/sh', '-c', script_body() + '\nunset HOME\ndrop_muvm_fex_rootfs && echo OK\n'],
                           env={'PATH': '/usr/bin:/bin'}, capture_output=True, text=True)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('OK', r.stdout)

    def test_missing_index_warns_and_continues(self):
        r, log = self.run_prefer([('pipewire', '1.6.13-1')], '')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("package index was not found", r.stderr)


def run_alarm_shell(tmp, body, *, pacman_script='', extra_bins=None, tools=()):
    """Run upgrade.sh's functions with PATH doubles; return CompletedProcess."""
    bin_dir = tmp / 'bin'
    bin_dir.mkdir(exist_ok=True)
    for tool in ('awk', 'cat', 'cp', 'cut', 'find', 'grep', 'mktemp', 'printf', 'rm', 'sed', 'test', 'tr') + tuple(tools):
        found = subprocess.run(['which', tool], capture_output=True, text=True).stdout.strip()
        if found and not (bin_dir / tool).exists():
            (bin_dir / tool).symlink_to(found)
    (tmp / 'calls.log').touch()
    write_exec(bin_dir / 'pacman', pacman_script or 'printf "pacman %s\\n" "$*" >> "$TEST_ROOT/calls.log"\n')
    for name in ('pacman-key', 'mkinitcpio', 'grub-install', 'grub-mkconfig', 'limine-update', 'systemctl'):
        write_exec(bin_dir / name, f'printf "{name} %s\\n" "$*" >> "$TEST_ROOT/calls.log"\n')
    write_exec(bin_dir / 'curl', 'printf "FAKEKEY\\n" > "$3"\n')
    for name, script in (extra_bins or {}).items():
        write_exec(bin_dir / name, script)
    env = {'PATH': str(bin_dir), 'TEST_ROOT': str(tmp), 'HOME': str(tmp)}
    return subprocess.run(['/bin/sh', '-c', script_body() + '\nSUDO=\n' + body], env=env, capture_output=True, text=True)


class AuroraAlarmAndOmarchySources(unittest.TestCase):
    """Older Aurora ALARM / Aurora Omarchy installs and Omarchy Mac take the upgrade path (G2, G3)."""

    def detect(self, os_release, **kw):
        tmp = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory()))
        setup, env = make_system_fixture(
            tmp, os_release=os_release, has_dnf=False, has_rpm=False, has_pacman=True,
            chosen={'asahi,os-fw-version': '13.5', 'asahi,system-fw-version': '27.2'}, **kw)
        return subprocess.run(
            ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\ndry_run_summary\n'],
            env=env, capture_output=True, text=True)

    def test_older_aurora_alarm_image_is_upgraded_not_refused(self):
        r = self.detect(
            'NAME="Arch Linux ARM"\nID=archarm\nPRETTY_NAME="Arch Linux ARM"\n',
            pacman_pkgs=['linux-aurora', 'aura', 'base'],
            pacman_conf='[options]\n\n[aurora]\nServer = https://aurorasilicon.org/alarm-aurora/testing/aarch64\n\n[core]\n',
            extra_files={'image-layout': 'v1\n'})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('Source install: aurora-alarm', r.stdout)
        self.assertNotIn('sudo pacman -Syu', r.stdout + r.stderr)
        self.assertIn('there is nothing you need to do', r.stdout)
        self.assertNotIn('aurora-stub upgrade-stub', r.stdout)

    def test_aurora_omarchy_and_omarchy_mac_are_detected(self):
        omarchy = 'NAME="Omarchy"\nPRETTY_NAME="Omarchy"\nID=omarchy\nID_LIKE=arch\n'
        r = self.detect(
            omarchy, pacman_pkgs=['linux-aurora', 'omarchy'],
            pacman_conf='[options]\n[aurora]\nServer = https://aurorasilicon.org/alarm-aurora/testing/aarch64\n[omarchy-aurora]\n[omarchy]\n[asahi-alarm]\n[core]\n',
            extra_files={'image-layout': 'v1\n'})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('Source install: aurora-omarchy (Omarchy)', r.stdout)

        r = self.detect(
            omarchy, pacman_pkgs=['linux-asahi', 'asahi-meta', 'omarchy', 'omarchy-mac'],
            pacman_conf='[options]\n[omarchy]\n[asahi-alarm]\n[core]\n')
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('Source install: asahi-omarchy (Omarchy)', r.stdout)

        r = self.detect(omarchy, pacman_pkgs=['omarchy'], pacman_conf='[options]\n[omarchy]\n[core]\n')
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('Asahi Arch Linux ARM', r.stderr)

    def test_existing_aurora_section_moves_ahead_of_every_repository(self):
        tmp = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory()))
        pconf = tmp / 'pacman.conf'
        pconf.write_text(
            '[options]\nHoldPkg = pacman glibc\nIgnorePkg = foo\n\n'
            '[omarchy]\nSigLevel = Required DatabaseOptional\nServer = https://pkgs.omarchy.org/edge/aarch64\n\n'
            '[asahi-alarm]\nServer = https://github.com/asahi-alarm/asahi-alarm/releases/download/$arch\n\n'
            '[core]\nInclude = /etc/pacman.d/mirrorlist\n\n[extra]\nInclude = /etc/pacman.d/mirrorlist\n\n'
            '[aurora]\nSigLevel = Required DatabaseRequired\nServer = https://aurorasilicon.org/alarm-aurora/testing/aarch64\n\n'
            '# local comment\n#[custom]\n')
        body = f'PACMAN_CONF="{pconf}"\nSOURCE=aurora-omarchy\nadd_alarm_repository >/dev/null\ncp "{pconf}" "{tmp}/first"\nadd_alarm_repository >/dev/null\n'
        r = run_alarm_shell(tmp, body)
        self.assertEqual(r.returncode, 0, r.stderr)
        text = pconf.read_text()
        self.assertEqual(text, (tmp / 'first').read_text(), 'second run must not change pacman.conf')
        sections = re.findall(r'^\[([^\]]+)\]$', text, re.M)
        self.assertEqual(sections, ['options', 'aurora', 'omarchy-aurora', 'omarchy', 'asahi-alarm', 'core', 'extra'])
        self.assertEqual(text.count('Server = https://aurorasilicon.org/alarm-aurora/testing/aarch64'), 1)
        self.assertIn('[omarchy-aurora]\nSigLevel = Required DatabaseRequired\nServer = https://aurorasilicon.org/omarchy-aurora/testing/aarch64\n', text)
        self.assertIn('IgnorePkg = foo', text)
        self.assertTrue(text.rstrip().endswith('# local comment\n#[custom]'))

    def test_foreign_aurora_server_is_replaced_and_plain_alarm_gets_no_omarchy_repo(self):
        tmp = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory()))
        pconf = tmp / 'pacman.conf'
        pconf.write_text('[options]\n\n[core]\nInclude = m\n\n[aurora]\nServer = https://example.invalid/old\n')
        r = run_alarm_shell(tmp, f'PACMAN_CONF="{pconf}"\nSOURCE=aurora-alarm\nadd_alarm_repository >/dev/null\n')
        self.assertEqual(r.returncode, 0, r.stderr)
        text = pconf.read_text()
        self.assertNotIn('example.invalid', text)
        self.assertNotIn('omarchy', text)
        self.assertLess(text.index('[aurora]'), text.index('[core]'))

    def test_stock_builds_newer_than_aurora_forks_are_replaced(self):
        tmp = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory()))
        pconf = tmp / 'pacman.conf'
        pconf.write_text('[options]\n[aurora]\n[omarchy-aurora]\n[omarchy]\n[core]\n')
        pacman = (
            'case "$1 $2" in\n'
            '"-Sl aurora") printf "aurora pipewire 1:1.4.9-1.1 [installed: 1:1.5.0-1]\\n'
            'aurora mesa-aurora 26.0-1 [installed]\\naurora udisks2 2.11-1.2 [installed: 2.11.1-1]\\naurora aura 1.0-1\\n" ;;\n'
            '"-Sl omarchy-aurora") printf "omarchy-aurora omarchy 4.6.1-1.182 [installed: 4.7.0-1]\\n" ;;\n'
            '*) printf "pacman %s\\n" "$*" >> "$TEST_ROOT/calls.log" ;;\n'
            'esac\n')
        r = run_alarm_shell(tmp, f'PACMAN_CONF="{pconf}"\nreinstall_aurora_forks >/dev/null\n', pacman_script=pacman)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertEqual((tmp / 'calls.log').read_text().strip(),
                         'pacman -S --noconfirm --ask=4 aurora/pipewire aurora/udisks2 omarchy-aurora/omarchy')

    def test_asahi_metapackages_are_removed_before_the_swap(self):
        # Real asahi-base 2026-12-18: asahi-meta requires asahi-fwextract, which
        # Aurora's packages conflict with -> "could not satisfy dependencies".
        tmp = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory()))
        (tmp / 'installed').write_text('asahi-meta\nasahi-fwextract\nlinux-asahi\n')
        pconf = tmp / 'pacman.conf'
        pconf.write_text('[options]\n[aurora]\n[asahi-alarm]\n[core]\n')
        pacman = (
            'if [ "$1" = -Q ]; then grep -qx "$2" "$TEST_ROOT/installed"; exit $?; fi\n'
            'if [ "$1" = -Qlq ] || [ "$1" = -Sl ]; then exit 0; fi\n'
            'printf "pacman %s\\n" "$*" >> "$TEST_ROOT/calls.log"\n')
        r = run_alarm_shell(tmp, f'PACMAN_CONF="{pconf}"\nSOURCE=asahi-alarm\nswitch_alarm_packages >/dev/null\n', pacman_script=pacman)
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = (tmp / 'calls.log').read_text().splitlines()
        self.assertEqual(calls[0], 'pacman -R --noconfirm asahi-meta')
        self.assertTrue(calls[1].startswith('pacman -Syu --noconfirm --needed --ask=4 '))

    def test_foreign_stage2_is_replaced_once_with_allow_downgrade(self):
        # Real asahi-base: update-aura holds Asahi's Stage 2 ("the U-Boot in
        # m1n1/boot.bin (2026.07) is of unknown source ... --allow-downgrade").
        # Shared Stage 2 path (Fedora, Debian and ALARM alike), decided from
        # the bytes: live == *.pre-aurora and that copy has no ##aura_ver##.
        asahi = b'm1n1 ##m1n1_ver##v1.4.21 u-boot 2026.07'
        aura = b'aura ##aura_ver##v1.0.0b18 u-boot 2026.07'
        for distro, origin, live, backup, expect in (
            ('alarm', 'asahi-alarm', asahi, asahi, 'update-aura --allow-downgrade'),
            ('alarm', 'gravity-alarm', asahi, asahi, 'update-aura --allow-downgrade'),
            ('fedora', 'asahi-fedora', asahi, asahi, 'update-aura --allow-downgrade'),
            ('fedora', 'gravity-fedora', asahi, asahi, 'update-aura --allow-downgrade'),
            ('debian', 'asahi-debian', asahi, asahi, 'update-aura --allow-downgrade'),
            ('debian', 'gravity-debian', asahi, asahi, 'update-aura --allow-downgrade'),
            # rerun after an interrupted run: [aurora] + linux-aurora already
            # there, so the source reads aurora-*, but the Stage 2 is Asahi's
            ('alarm', 'aurora-alarm', asahi, asahi, 'update-aura --allow-downgrade'),
            ('fedora', 'aurora-fedora', asahi, asahi, 'update-aura --allow-downgrade'),
            ('debian', 'aurora-debian', asahi, asahi, 'update-aura --allow-downgrade'),
            # already moved: live is Aurora's
            ('alarm', 'asahi-alarm', aura, asahi, 'update-aura'),
            ('debian', 'asahi-debian', aura, asahi, 'update-aura'),
            # an Aurora install's own Stage 2 is never forced
            ('alarm', 'aurora-alarm', aura, aura, 'update-aura'),
            ('fedora', 'aurora-fedora', aura, aura, 'update-aura'),
            ('debian', 'aurora-debian', aura, aura, 'update-aura'),
        ):
            with self.subTest(origin=origin, live=live[:4], backup=backup[:4]):
                tmp = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory()))
                (tmp / 'boot.bin').write_bytes(live)
                (tmp / 'boot.bin.pre-aurora').write_bytes(backup)
                origin_file = tmp / 'state' / 'upgrade-origin'
                body = (f'UPGRADE_ORIGIN="{origin_file}"\nDISTRO={distro}\nSOURCE={origin}\nrecord_upgrade_origin\n'
                        f'SOURCE=aurora-{distro}\nrecord_upgrade_origin\n'
                        f'STAGE2="{tmp}/boot.bin"\nBACKUP="{tmp}/boot.bin.pre-aurora"\nrun_stage2_updater\n')
                r = run_alarm_shell(tmp, body, extra_bins={'update-aura': 'printf "update-aura %s\\n" "$*" >> "$TEST_ROOT/calls.log"\n'},
                                    tools=('cmp', 'mkdir', 'tee'))
                self.assertEqual(r.returncode, 0, r.stderr)
                self.assertEqual((tmp / 'calls.log').read_text().strip(), expect)
                self.assertEqual(origin_file.read_text(), origin + '\n', 'the first origin is never overwritten')

    def test_aurora_section_using_include_keeps_its_mirrorlist(self):
        tmp = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory()))
        pconf = tmp / 'pacman.conf'
        pconf.write_text('[options]\n\n[core]\nInclude = m\n\n[aurora]\nSigLevel = Required DatabaseRequired\nInclude = /etc/pacman.d/aurora-mirrorlist\n')
        r = run_alarm_shell(tmp, f'PACMAN_CONF="{pconf}"\nSOURCE=aurora-alarm\nadd_alarm_repository >/dev/null\n')
        self.assertEqual(r.returncode, 0, r.stderr)
        text = pconf.read_text()
        self.assertIn('[aurora]\nSigLevel = Required DatabaseRequired\nInclude = /etc/pacman.d/aurora-mirrorlist\n', text)
        self.assertNotIn('testing/aarch64', text)
        self.assertLess(text.index('[aurora]'), text.index('[core]'))
    def test_omarchy_shadowing_packages_never_fight_aurora_ones(self):
        # Real Aurora Omarchy 2026-11-18: omarchy/aurora-scripts and
        # aurora/update-aura both replace asahi-scripts -> "unresolvable
        # package conflicts". With [omarchy] configured it is ignored.
        for conf, expect in (('[options]\n[aurora]\n[omarchy-aurora]\n[omarchy]\n[core]\n', True),
                             ('[options]\n[aurora]\n[asahi-alarm]\n[core]\n', False)):
            with self.subTest(omarchy=expect):
                tmp = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory()))
                pconf = tmp / 'pacman.conf'
                pconf.write_text(conf)
                pacman = ('if [ "$1" = -Q ] || [ "$1" = -Qlq ] || [ "$1" = -Sl ]; then exit 1; fi\n'
                          'printf "pacman %s\\n" "$*" >> "$TEST_ROOT/calls.log"\n')
                r = run_alarm_shell(tmp, f'PACMAN_CONF="{pconf}"\nSOURCE=aurora-omarchy\nswitch_alarm_packages >/dev/null\n', pacman_script=pacman)
                self.assertEqual(r.returncode, 0, r.stderr)
                syu = [c for c in (tmp / 'calls.log').read_text().splitlines() if c.startswith('pacman -Syu')][0]
                self.assertEqual('--ignore aurora-scripts,speakerguardd' in syu, expect, syu)

    def test_legacy_speaker_daemons_are_removed_after_the_swap(self):
        # Real Aurora Omarchy 2026-11-18: [omarchy] upgraded speakersafetyd to
        # 3.0.0, which aurora-audio does not replace; SGV2 is the only stack.
        tmp = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory()))
        (tmp / 'installed').write_text('speakersafetyd\nspeakerguardd-v2\n')
        pacman = ('if [ "$1" = -Q ]; then grep -qx "$2" "$TEST_ROOT/installed"; exit $?; fi\n'
                  'printf "pacman %s\\n" "$*" >> "$TEST_ROOT/calls.log"\n')
        r = run_alarm_shell(tmp, 'remove_legacy_speaker_daemons >/dev/null\nremove_legacy_speaker_daemons >/dev/null\n', pacman_script=pacman)
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = (tmp / 'calls.log').read_text()
        self.assertIn('systemctl disable --now speakersafetyd.service', calls)
        self.assertIn('pacman -Rns --noconfirm speakersafetyd\n', calls)
        self.assertNotIn('speakerguardd-v2', calls)

    def boot_chain(self, *, source, esp_files, limine_update=False):
        tmp = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory()))
        esp = tmp / 'esp'
        boot = tmp / 'boot'
        (boot / 'grub').mkdir(parents=True)
        (boot / 'grub' / 'grub.cfg').write_text('old\n')
        (boot / 'vmlinuz-linux-aurora').write_text('k')
        (boot / 'initramfs-linux-aurora.img').write_text('i')
        for rel, content in esp_files.items():
            f = esp / rel
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_text(content)
        upd = tmp / 'aurora-limine-update'
        if limine_update:
            write_exec(upd, 'printf "aurora-limine-update\\n" >> "$TEST_ROOT/calls.log"\n'
                       f'printf "/Aurora/limine/linux-aurora/linux.efi\\n" > "{esp}/limine.conf"\n')
        pacman = 'if [ "$1" = -Q ]; then [ "$2" = linux-aurora ] || exit 1; echo "linux-aurora 7.3.0-1"; exit 0; fi\n'
        mkconfig = f'printf "grub-mkconfig %s\\n" "$*" >> "$TEST_ROOT/calls.log"\necho "linux /vmlinuz-linux-aurora" > "{boot}/grub/grub.cfg"\n'
        body = (f'ESP="{esp}"\nBOOT="{boot}"\nGRUB_EFI="{esp}/EFI/BOOT/BOOTAA64.EFI"\nGRUB_CFG="{boot}/grub/grub.cfg"\n'
                f'AURORA_LIMINE_UPDATE="{upd}"\nSOURCE={source}\n'
                'stage2_hash() { :; }\nrun_stage2_updater() { :; }\nverify_stage2_written() { :; }\n'
                'check_alarm_boot_chain >/dev/null\n')
        takeover = tmp / 'omarchy-boot'
        write_exec(takeover, 'printf "omarchy-boot %s\\n" "$*" >> "$TEST_ROOT/calls.log"\n')
        body = f'OMARCHY_BOOT="{takeover}"\n' + body
        r = run_alarm_shell(tmp, body, pacman_script=pacman, extra_bins={'grub-mkconfig': mkconfig})
        return r, (tmp / 'calls.log').read_text()

    def test_omarchy_on_grub_with_limine_hook_is_taken_over_to_limine(self):
        # Real Aurora Omarchy 2026-11-18 (GRUB): omarchy-aurora 4.6 pulls in
        # limine-mkinitcpio-hook, which drops the linux-aurora preset and the
        # /boot kernel; GRUB would boot nothing. upgrade.sh runs Omarchy's own
        # takeover, then refreshes and checks Limine.
        tmp = pathlib.Path(self.enterContext(tempfile.TemporaryDirectory()))
        esp, boot = tmp / 'esp', tmp / 'boot'
        (esp / 'EFI' / 'BOOT').mkdir(parents=True)
        (esp / 'EFI' / 'BOOT' / 'BOOTAA64.EFI').write_text('GRUB')
        (boot / 'grub').mkdir(parents=True)
        (boot / 'grub' / 'grub.cfg').write_text('old\n')
        takeover = tmp / 'omarchy-boot'
        write_exec(takeover, 'printf "omarchy-boot %s\\n" "$*" >> "$TEST_ROOT/calls.log"\n'
                   f'printf "Limine bootloader" > "{esp}/EFI/BOOT/BOOTAA64.EFI"\n'
                   f'printf "path: boot():/EFI/Linux/omarchy_linux-aurora.efi\\n" > "{esp}/limine.conf"\n')
        pacman = 'if [ "$1" = -Q ]; then case "$2" in linux-aurora) echo "linux-aurora 7.3.0-82";; limine-mkinitcpio-hook) ;; *) exit 1;; esac; exit 0; fi\n'
        body = (f'ESP="{esp}"\nBOOT="{boot}"\nGRUB_EFI="{esp}/EFI/BOOT/BOOTAA64.EFI"\nGRUB_CFG="{boot}/grub/grub.cfg"\n'
                f'OMARCHY_BOOT="{takeover}"\nAURORA_LIMINE_UPDATE="{tmp}/none"\nSOURCE=aurora-omarchy\n'
                'stage2_hash() { :; }\nrun_stage2_updater() { :; }\nverify_stage2_written() { :; }\n'
                'check_alarm_boot_chain >/dev/null\n')
        r = run_alarm_shell(tmp, body, pacman_script=pacman,
                            extra_bins={'limine-mkinitcpio': 'printf "limine-mkinitcpio\\n" >> "$TEST_ROOT/calls.log"\n'})
        self.assertEqual(r.returncode, 0, r.stderr)
        calls = (tmp / 'calls.log').read_text().splitlines()
        self.assertEqual(calls[0], 'omarchy-boot takeover')
        self.assertIn('limine-mkinitcpio', calls)
        self.assertNotIn('mkinitcpio -p linux-aurora', '\n'.join(calls))
        self.assertFalse(any(c.startswith('grub-install') for c in calls))

    def test_limine_loader_is_never_replaced_by_grub(self):
        r, calls = self.boot_chain(
            source='aurora-alarm', limine_update=True,
            esp_files={'Aurora/limine/state': 'native\n', 'EFI/BOOT/BOOTAA64.EFI': 'LIMINE', 'limine.conf': 'old\n'})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn('grub-install', calls)
        self.assertIn('aurora-limine-update', calls)

        r, calls = self.boot_chain(
            source='aurora-omarchy',
            esp_files={'EFI/BOOT/BOOTAA64.EFI': 'Limine 9 bootloader', 'EFI/BOOT/limine.conf': '/EFI/Linux/omarchy_linux-aurora.efi\n'})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn('grub-install', calls)
        self.assertIn('limine-update', calls)

    def test_grub_reinstalled_only_for_asahi_and_gravity_sources(self):
        grub = {'EFI/BOOT/BOOTAA64.EFI': 'GRUB'}
        r, calls = self.boot_chain(source='aurora-alarm', esp_files=grub)
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertNotIn('grub-install', calls)
        self.assertIn('grub-mkconfig -o', calls)
        self.assertNotIn('omarchy-boot', calls)
        # No limine-mkinitcpio-hook installed: never a loader takeover, on any source.
        for source in ('asahi-alarm', 'gravity-alarm', 'asahi-omarchy', 'aurora-omarchy'):
            r, calls = self.boot_chain(source=source, esp_files=grub)
            self.assertEqual(r.returncode, 0, r.stderr)
            if not source.startswith('aurora-'):
                self.assertIn('grub-install --target=arm64-efi', calls)
            self.assertNotIn('omarchy-boot', calls)
            self.assertIn('mkinitcpio -p linux-aurora', calls)
        r, calls = self.boot_chain(
            source='aurora-alarm', esp_files={'Aurora/limine/state': 'pending\n', 'EFI/BOOT/BOOTAA64.EFI': 'GRUB', 'limine.conf': 'x'})
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('grub-mkconfig -o', calls)
        self.assertNotIn('limine', calls)


class FedoraSourceUpgrade(unittest.TestCase):
    def check(self, os_release, rpms):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            setup, env = make_system_fixture(
                tmp,
                os_release=os_release,
                compatible=b'apple,j314s\x00apple,t6000\x00apple,arm-platform\x00',
                chosen={'asahi,os-fw-version': '13.5', 'asahi,m1n1-stage1-version': 'v1.4.21'},
                rpms=rpms,
            )
            r = subprocess.run(
                ['/bin/sh', '-c', script_body() + '\n' + setup + '\ncheck_system\ndry_run_summary\n'],
                env=env, capture_output=True, text=True,
            )
            return r, (tmp / 'dnf.log').read_text()

    def test_fedora_asahi_43_gets_the_release_upgrade_steps(self):
        # The Asahi installer (alx.sh) still installs Fedora Asahi Remix 43.
        r, dnf = self.check(
            'ID=fedora\nVERSION_ID=43\nPRETTY_NAME="Fedora Linux 43 (Forty Three)"\n',
            ['fedora-asahi-remix-release', 'asahi-repos', 'kernel-16k'],
        )
        self.assertNotEqual(r.returncode, 0)
        self.assertIn('upgrade to Fedora 44 first', r.stderr)
        self.assertIn('dnf system-upgrade download --releasever=44', r.stderr)
        self.assertIn('then run this script again', r.stderr)
        self.assertEqual(dnf, '')

    def test_fedora_asahi_remix_detected_by_package_with_plain_fedora_id(self):
        # Fedora Asahi Remix 44 images ship ID=fedora; the release package identifies them.
        r, dnf = self.check(
            'ID=fedora\nVERSION_ID=44\nPRETTY_NAME="Fedora Linux Asahi Remix 44 (Forty Four)"\n',
            ['fedora-asahi-remix-release', 'asahi-repos', 'kernel-16k'],
        )
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn('Source install: asahi-fedora', r.stdout)
        self.assertIn('fedora-aurora/44/testing/aarch64', r.stdout)
        self.assertEqual(dnf, '')


    @staticmethod
    def switch_rpmqa(installed, source_kind):
        """switch_packages with an rpm double that also answers `rpm -qa --qf ... GLOB`."""
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            (tmp / 'installed').write_text(''.join(name + '\n' for name in installed))
            (tmp / 'dnf.log').touch()
            write_exec(tmp / 'rpm', '''
if [ "$1" = -qa ]; then
    pat=$4
    while read -r n; do case $n in $pat) echo "$n" ;; esac; done < "$TEST_ROOT/installed"
    exit 0
fi
[ "$1" = -q ] && grep -qx "$2" "$TEST_ROOT/installed"
''')
            write_exec(tmp / 'dnf', 'printf "%s\\n" "$*" >> "$TEST_ROOT/dnf.log"\n')
            write_exec(tmp / 'systemctl', 'exit 0\n')
            env = dict(os.environ, PATH=f'{tmp}:{os.environ["PATH"]}', TEST_ROOT=str(tmp))
            prefix = f'\nSUDO=\nSOURCE={source_kind!r}\nswitch_packages >/dev/null\n'
            subprocess.run(['sh', '-c', script_body() + prefix], env=env, check=True)
            return (tmp / 'dnf.log').read_text().splitlines()

    def test_asahi_release_is_replaced_in_the_install_transaction_for_every_flavour(self):
        # The identity packages own /usr/lib/os-release; installing aurora-release
        # next to them failed in rpm with a file conflict (real F44 Minimal image).
        flavours = {
            'minimal': ['fedora-asahi-remix-release', 'fedora-asahi-remix-release-common',
                        'fedora-asahi-remix-release-identity-basic'],
            'kde': ['fedora-asahi-remix-release', 'fedora-asahi-remix-release-common',
                    'fedora-asahi-remix-release-kde', 'fedora-asahi-remix-release-identity-kde'],
            'gnome': ['fedora-asahi-remix-release', 'fedora-asahi-remix-release-common',
                      'fedora-asahi-remix-release-workstation', 'fedora-asahi-remix-release-identity-workstation'],
            'server': ['fedora-asahi-remix-release', 'fedora-asahi-remix-release-common',
                       'fedora-asahi-remix-release-server', 'fedora-asahi-remix-release-identity-server'],
        }
        for flavour, release in flavours.items():
            with self.subTest(flavour=flavour):
                log = self.switch_rpmqa(['asahi-repos', 'kernel-16k', 'fedora-repos', *release], 'asahi-fedora')
                swap = [line for line in log if ' do ' in f' {line} ']
                self.assertEqual(len(swap), 1, log)
                self.assertIn('--allowerasing --action=install', swap[0])
                self.assertIn(' aurora-release ', f' {swap[0]} ')
                removed = swap[0].split('--action=remove ', 1)[1].split()
                self.assertEqual(sorted(removed), sorted(release))
                self.assertNotIn('fedora-repos', removed)
                self.assertNotIn('kernel-16k', removed)
                self.assertFalse(any(line.startswith('-y --refresh install') for line in log), log)
                self.assertIn('-y remove asahi-repos', log)
                self.assertEqual(log[-1], '-y --allow-vendor-change upgrade')

    def test_aurora_fedora_rerun_keeps_the_plain_install(self):
        log = switch(['aurora-release', 'aurora-repos', 'kernel-aurora'], 'aurora-fedora')
        self.assertTrue(any(line.startswith('-y --refresh install --allowerasing') for line in log), log)
        self.assertFalse(any(' do ' in f' {line} ' for line in log), log)


    def run_default_kernel_type(self, content):
        with tempfile.TemporaryDirectory() as tmp:
            conf = pathlib.Path(tmp) / 'kernel'
            if content is not None:
                conf.write_text(content)
            subprocess.run(['sh', '-c', script_body() + f'\nSUDO=\nSYSCONFIG_KERNEL="{conf}"\nset_fedora_default_kernel_type\n'],
                           check=True)
            backup = pathlib.Path(str(conf) + '.pre-aurora')
            return (conf.read_text() if conf.exists() else None,
                    backup.read_text() if backup.exists() else None)

    def test_asahi_default_kernel_type_moves_to_kernel_aurora(self):
        # DEFAULTKERNEL=kernel-16k-core makes 20-grub.install keep GRUB on the old
        # kernel for every kernel-aurora update (version lacks "16k").
        asahi = '# UPDATEDEFAULT specifies ...\nUPDATEDEFAULT=yes\n\nDEFAULTKERNEL=kernel-16k-core\n'
        new, backup = self.run_default_kernel_type(asahi)
        self.assertIn('DEFAULTKERNEL=kernel-aurora-core\n', new)
        self.assertIn('UPDATEDEFAULT=yes\n', new)
        self.assertNotIn('kernel-16k', new)
        self.assertEqual(backup, asahi)
        # Idempotent: a rerun changes nothing and keeps the original backup.
        with tempfile.TemporaryDirectory() as tmp:
            conf = pathlib.Path(tmp) / 'kernel'
            conf.write_text(asahi)
            for _ in range(2):
                subprocess.run(['sh', '-c', script_body() + f'\nSUDO=\nSYSCONFIG_KERNEL="{conf}"\nset_fedora_default_kernel_type\n'],
                               check=True)
            self.assertEqual(pathlib.Path(str(conf) + '.pre-aurora').read_text(), asahi)

    def test_aurora_and_stock_default_kernel_types_are_left_alone(self):
        for value in ('kernel-core', 'kernel-aurora-core'):
            with self.subTest(value=value):
                text = f'UPDATEDEFAULT=yes\nDEFAULTKERNEL={value}\n'
                new, backup = self.run_default_kernel_type(text)
                self.assertEqual(new, text)
                self.assertIsNone(backup)
        self.assertEqual(self.run_default_kernel_type(None), (None, None))


class PackageParityAndVersionBanner(unittest.TestCase):
    def test_alarm_and_debian_lists_include_lzfse_and_image_packages(self):
        r = subprocess.run(
            ['/bin/sh', '-c', script_body() + '\nprintf "ALARM=%s\\nDEBIAN=%s\\n" "$ALARM_PACKAGES" "$DEBIAN_PACKAGES"'],
            capture_output=True, text=True, check=True,
        )
        alarm = r.stdout.split('ALARM=', 1)[1].split('\nDEBIAN=', 1)[0].split()
        debian = r.stdout.split('\nDEBIAN=', 1)[1].split()
        self.assertIn('lzfse', alarm)
        self.assertIn('bolt', alarm)
        self.assertIn('lzfse', debian)
        self.assertIn('tiny-dfr', debian)

    def test_alarm_desktop_adds_camera_denoise_framing_and_minimal_skips_it(self):
        for installed, expect in ((['kwin'], True), (['gnome-shell'], True), ([], False)):
            with self.subTest(installed=installed), tempfile.TemporaryDirectory() as tmp:
                tmp = pathlib.Path(tmp)
                bin_dir = tmp / 'bin'
                bin_dir.mkdir()
                log_file = tmp / 'pacman.log'
                installed_list = ' '.join(installed)
                write_exec(bin_dir / 'pacman', f'''
case "$1" in
  -Q)
    for p in {installed_list}; do [ "$2" = "$p" ] && exit 0; done
    exit 1
    ;;
  -Qlq|-Sl) exit 0 ;;
  *) echo "$*" >> "{log_file}"; exit 0 ;;
esac
''')
                write_exec(bin_dir / 'grep', 'exit 1\n')
                write_exec(bin_dir / 'sed', 'exec /usr/bin/sed "$@"\n')
                write_exec(bin_dir / 'test', 'exit 1\n')
                env = {'PATH': str(bin_dir)}
                r = subprocess.run(
                    ['/bin/sh', '-c', script_body() + '\nSUDO=\nSOURCE=asahi-alarm\nPACMAN_CONF=/dev/null\nswitch_alarm_packages >/dev/null\n'],
                    env=env, capture_output=True, text=True,
                )
                self.assertEqual(r.returncode, 0, r.stderr)
                log = log_file.read_text()
                self.assertIn(' lzfse ', f' {log} ')
                if expect:
                    self.assertIn('aurora-camera-denoise-framing', log)
                else:
                    self.assertNotIn('aurora-camera-denoise-framing', log)

    def test_main_prints_version_line_at_start(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = pathlib.Path(tmp)
            script = tmp / 'upgrade.sh'
            text = SCRIPT.read_text()
            self.assertIn('SCRIPT_VERSION="unreleased"', text)
            script.write_text(text.replace('SCRIPT_VERSION="unreleased"', 'SCRIPT_VERSION="2026-12-30 abc1234"', 1))
            r = subprocess.run(
                ['/bin/sh', str(script), '--dry-run'],
                env={'PATH': '/usr/bin:/bin'},
                capture_output=True, text=True,
            )
            first_line = r.stdout.splitlines()[0] if r.stdout else ''
            self.assertEqual(first_line, 'Aurora Linux upgrader (2026-12-30 abc1234)')


if __name__ == '__main__':
    unittest.main()
