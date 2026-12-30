#!/bin/sh
# Exercise the real launcher via stdin. Only fixtures see the mock PATH.
set -eu
cd "$(dirname "$0")/.."
shell=${TEST_SH:-/bin/sh}
"$shell" -n public/install.sh
root=$(mktemp -d "${TMPDIR:-.}/aurora-test.XXXXXXXX")
root=$(cd "$root" && pwd)
trap 'rm -rf "$root"' EXIT
digest_tool=$(command -v openssl)
export root digest_tool
mkdir "$root/bin" "$root/downloads"
for tool in awk rmdir rm openssl; do
  ln -s "$(command -v "$tool")" "$root/bin/$tool"
done
printf 'sample installer' >"$root/fixture"
digest=$(openssl dgst -sha256 -r "$root/fixture" | awk '{print $1}')
# Generate a throwaway signing pair. No publishing key is needed for tests.
openssl genpkey -algorithm Ed25519 -out "$root/test-key"
openssl pkey -in "$root/test-key" -pubout >"$root/test-pub"
openssl pkeyutl -sign -inkey "$root/test-key" -rawin -in "$root/fixture" -out "$root/signature"
pub=$(sed -n '2p' "$root/test-pub")
# After TERM, send HUP on entry to cleanup. After a network error, send
# the first HUP as cleanup removes the exit trap. Exercise each gap alone.
sed -e 's|^  PATH=.*|  PATH="$root/bin"|' \
    -e 's/^    result=\$?$/&; if [ "$fault" = interrupted ]; then hangup; fi/' \
    -e 's/^    trap - 0$/    if [ "$fault" = network ]; then hangup; fi; &/' \
    -e 's|/dev/tty|"$root/tty"|' \
    -e 's|/System/Installation/CDIS|"$root/recovery"|' \
    -e "s/^  sha=.*/  sha=$digest/" \
    -e "s|MCowBQYDK2VwAyEA[^']*|$pub|" public/install.sh >"$root/run"

cat >"$root/mock" <<'MOCK'
#!/bin/sh
set -eu
cmd=${0##*/}
printf '%s %s\n' "$cmd" "$*" >>"$root/log"
case "$cmd" in
  uname) if [ "$1" = -s ]; then echo Darwin; else echo "${arch:-x86_64}"; fi ;;
  pgrep)
    [ "$fault" = busy ] ||
      { [ "$fault" = late_busy ] && [ -d "$root/downloads/private dir/installer/Aurora Installer.app" ]; } ;;
  sysctl)
    case "$*" in
      "-n hw.optional.arm64") echo "${arm:-1}" ;;
      "-n hw.targettype")
        printf '%s\n' "${mock_board:-J413}"
        exit "${board_status:-0}" ;;
      *) exit 1 ;;
    esac ;;
  id) echo "${user_id:-501}" ;;
  sw_vers) echo "${mock_os:-27.2}" ;;
  ioreg)
    case "$*" in *" -l "*) ;; *) exit 1 ;; esac
    value=${boot-mBoot-20457.41.3}
    case "$fault" in
      cut) printf '    "system-firmware-version" = <"%s' "$value" ;;
      string) printf '    "system-firmware-version" = "%s"\n' "$value" ;;
      *)
        printf '    "system-firmware-version" = <"%s">\n' "$value"
        case "$fault" in
          partial) exit 1 ;;
          duplicate) printf '    "system-firmware-version" = <>\n' ;;
        esac ;;
    esac ;;
  mktemp)
    /bin/mkdir "$root/downloads/private dir"
    if [ "$fault" = stop_work ]; then kill -TERM "$PPID"; fi
    echo "$root/downloads/private dir" ;;
  mkdir)
    /bin/mkdir "$@"
    if [ "$fault" = stop_stage ] && [ "$1" = "$root/downloads/private dir/download" ]; then
      kill -TERM "$PPID"
    fi ;;
  sleep) [ "$1" = 1 ] ;;
  df)
    case "$fault" in
      short_space) printf 'header\ndisk 50000 0 50000' ;;
      bad_space) printf 'header\ndisk 50000 0 50000KiB 0%% /\n' ;;
      extra_space) printf 'header\ndisk 50000 0 50000 0%% /\ndisk 50000 49999 1 99%% /other\n' ;;
      *) printf 'header\ndisk 50000 0 %s 0%% /dir with spaces\n' "${space:-50000}" ;;
    esac
    if [ "$fault" = failed_space ]; then exit 1; fi ;;
  mount_tmpfs)
    [ "$1 $2" = '-s 64m' ] && [ "$fault" != ram ] || exit 1
    if [ "$fault" = stop_ram ]; then kill -TERM "$PPID" "$$"; fi ;;
  umount)
    if [ "$fault" = busy_ram ] && [ ! -e "$root/ram-retry" ]; then
      : >"$root/ram-retry"
      exit 1
    fi ;;
  hangup) kill -HUP "$PPID" ;;
  curl)
    case "$*" in '-q '*'--proto =https --proto-redir =https '*'https://github.com/aurora-silicon/'*) ;; *) exit 1 ;; esac
    [ "$fault" != network ] || exit 1
    while [ "$1" != --output ]; do shift; done
    if [ "$fault" = interrupted ]; then
      printf 'partial download' >"$2"
      kill -TERM "$PPID"
      exit 1
    fi
    case "$3" in
      *.sig) [ "$fault" != nosig ] || exit 22
             /bin/cat "$root/signature" >"$2"
             if [ "$fault" = badsig ]; then printf x >"$2"; fi ;;
      *) /bin/cat "$root/fixture" >"$2"
         if [ "$fault" = corrupt ]; then printf x >>"$2"; fi ;;
    esac ;;
  sha256|sha256sum|shasum)
    case "$cmd" in
      sha256) [ "$1" = -q ]; shift ;;
      shasum) [ "$1 $2" = '-a 256' ]; shift 2 ;;
    esac
    "$digest_tool" dgst -sha256 -r "$1" ;;
  codesign)
    case "$*" in
      *--deep*) [ "$fault" != deep ] || exit 1 ;;
      *'anchor apple generic'*'1.2.840.113635.100.6.2.6'*'1.2.840.113635.100.6.1.13'*'subject.OU] = "B55DTZ6VSU" and notarized'*)
        case "$*" in
          *'identifier "org.aurorasilicon.installer.diskimage"'*installer.dmg) [ "$fault" != dmg ] || exit 1 ;;
          *'identifier "org.aurorasilicon.installer"'*Installer.app) [ "$fault" != app ] || exit 1 ;;
          *) exit 1 ;;
        esac ;;
      *) exit 1 ;;
    esac ;;
  spctl) [ "$1 $2 $3" = '--assess --type execute' ] && [ "$fault" != policy ] || exit 1 ;;
  hdiutil)
    case "$1" in
      attach)
        [ "$2 $3 $4 $5 $6" = '-quiet -readonly -nobrowse -noautoopen -mountpoint' ]
        [ "$fault" != mount ] || exit 1
        dir="$7/Aurora Installer.app/Contents/MacOS"
        mkdir -p "$dir"
        if [ "$fault" != incomplete ]; then /bin/cp "$root/mock" "$dir/AuroraInstaller"; fi
        if [ "$fault" = late_attach ]; then exit 1; fi
        if [ "$fault" = stop_mount ]; then kill -TERM "$PPID" "$$"; fi ;;
      detach)
        [ "$#" = 3 ] && [ "$2" = -quiet ] && [ "$3" = "$root/downloads/private dir/installer" ] || exit 1
        [ "$fault" != held ] || exit 1
        if [ "$fault" = late_detach ]; then exit 0; fi
        if [ "$fault" = busy_image ] && [ ! -e "$root/image-retry" ]; then
          : >"$root/image-retry"
          exit 1
        fi
        rm -rf "$3/Aurora Installer.app" ;;
    esac ;;
  open)
    [ "$1 $2" = '-n -W' ] && [ "$4" = --args ] && [ "$fault" != launch ] || exit 1
    if [ "$fault" = terminal_closed ]; then kill -HUP "$PPID"; fi ;;
  AuroraInstaller) [ "$1" = --channel ] && [ "$fault" != launch ] || exit 1 ;;
  *) exit 1 ;;
esac
MOCK
chmod +x "$root/mock"
for tool in mkdir sleep pgrep uname sysctl id sw_vers ioreg mktemp df mount_tmpfs umount hangup curl sha256 codesign spctl hdiutil open; do
  ln -s "$root/mock" "$root/bin/$tool"
done

count=0
check() {
  want=$1
  fault=$2
  export fault
  shift 2
  : >"$root/log"
  if "$shell" -s -- "$@" <"$root/run" >"$root/out" 2>&1; then got=ok; else got=fail; fi
  if [ "$want" = cancel ] && [ "$got" = ok ]; then got=cancel; fi
  if [ "$got" != "$want" ] || [ -n "$(ls -A "$root/downloads")" ]; then
    cat "$root/log" "$root/out" >&2
    echo "Expected $want for $fault $*" >&2
    exit 1
  fi
  if [ "$want" = ok ]; then
    grep -Eq '^(open|AuroraInstaller) ' "$root/log"
    grep -q '^hdiutil detach ' "$root/log"
  elif [ "$fault" != launch ]; then
    if grep -Eq '^(open|AuroraInstaller) ' "$root/log"; then exit 1; fi
  fi
  count=$((count+1))
}
logged() { grep -Fq -- "$1" "$root/log" || { cat "$root/log" >&2; exit 1; }; }
absent() { if grep -Fq -- "$1" "$root/log"; then cat "$root/log" >&2; exit 1; fi; }

# Another copy can start while this one downloads or verifies the app.
late_launch() {
  check fail late_busy stable
  logged 'spctl '
  logged 'hdiutil detach'
  grep -Fq 'Quit the running Aurora Installer' "$root/out"
  if grep -Fq 'Opening Aurora Installer.' "$root/out"; then exit 1; fi
}

# Check the cleanup tools before staging any files or mounting a RAM disk.
missing_cleanup() {
  for tool do
    mv "$root/bin/$tool" "$root/disabled"
    check fail missing_cleanup
    grep -Fq "without $tool" "$root/out"
    absent 'mktemp '
    absent 'mount_tmpfs '
    absent 'curl '
    mv "$root/disabled" "$root/bin/$tool"
  done
}

missing_cleanup rm rmdir
mv "$root/bin/umount" "$root/disabled"
check ok normal
mv "$root/disabled" "$root/bin/umount"
logged 'open -n -W'
logged '--args --channel beta'
logged 'hdiutil detach'
absent 'mount_tmpfs'
check ok normal stable
logged '--args --channel stable'
check fail busy
absent 'curl '
late_launch
check fail invalid edge
check fail invalid beta --wipe
arm=0 check fail unsupported
user_id=0 check fail root
mock_os=14.9 check fail old
space=10 check fail full
absent 'curl '
space=32768 check ok normal
check fail failed_space
grep -Fq 'free space' "$root/out"
absent 'curl '
for problem in network corrupt dmg; do
  check fail "$problem"
  if [ "$problem" = network ]; then logged 'hangup '; fi
  absent 'hdiutil attach'
  absent '.dmg.sig'
done
check fail stop_work
absent 'curl '
check fail stop_stage
absent 'curl '
check ok terminal_closed
check ok busy_image
test "$(grep -c '^hdiutil detach ' "$root/log")" -eq 2
logged 'sleep 1'
check fail mount
check fail interrupted
logged 'hangup '
absent 'hdiutil attach'
for problem in incomplete app deep policy launch; do
  check fail "$problem"
  logged 'hdiutil detach'
  absent '.dmg.sig'
done
mv "$root/bin/sha256" "$root/bin/sha256sum"
check ok normal
logged 'sha256sum '
mv "$root/bin/sha256sum" "$root/bin/shasum"
arch=arm64 check ok normal beta
logged 'shasum -a 256'
mkdir "$root/recovery"
export user_id=0
: >"$root/tty"
check fail eof
absent 'curl '
for answer in '' n anything; do
  printf '%s\n' "$answer" >"$root/tty"
  check cancel decline
  absent 'curl '
  absent 'mount_tmpfs'
done
printf 'YES\n' >"$root/tty"
missing_cleanup rm rmdir umount
late_launch
logged 'umount '
check ok normal stable
logged 'mount_tmpfs'
logged 'AuroraInstaller --channel stable'
grep -Fq 'EXPERIMENTAL. If no window opens' "$root/out"
grep -Fq "Installing from Recovery isn't possible yet. Restart into macOS and open the installer there." "$root/out"
grep -Fq 'just to look around? [y/N]' "$root/out"
printf 'y\n' >"$root/tty"
logged 'umount '
absent 'open -n'
for value in mBoot-20457.41.2 iBoot-20457.9.90 invalid '' mBoot-20457.41.3x; do
  boot="$value" check fail firmware
  absent 'curl '
done
for problem in partial cut duplicate; do
  check fail "$problem"
  grep -Fq 'Cannot confirm system firmware' "$root/out"
  absent 'mktemp '
  absent 'curl '
done
for value in 'mBoot-20457.41\0563' iBoot-1000000000.1 mBoot-20457.41.3.0000000001; do
  boot="$value" check fail firmware
  grep -Fq 'Cannot confirm system firmware' "$root/out"
  absent 'mktemp '
done
boot=iBoot-20457.41.3 check ok string
boot=mBoot-20457.100.1 check ok newer
for value in 15.7 26.7.5 27.1; do
  mock_os="$value" boot=mBoot-20457.41.3 check ok previous
  logged 'AuroraInstaller --channel beta'
done
# The native 27.2 policy has three boot minimums across the supported boards.
for model in J804 apple,j833ct; do
  mock_board="$model" boot=mBoot-20457.1.29 check ok minimum
  mock_board="$model" boot=mBoot-20457.1.28 check fail firmware
  absent 'curl '
done
for model in K114c k114s APPLE,K116C apple,k116s; do
  mock_board="$model" boot=iBoot-13822.120.5 check ok minimum
  mock_board="$model" boot=iBoot-13822.120.4 check fail firmware
  absent 'curl '
done
for model in J413 K114cAP unknown 'J804
K114c'; do
  mock_board="$model" boot=mBoot-20457.1.29 check fail firmware
  absent 'curl '
done
mock_board=J804 board_status=1 boot=mBoot-20457.1.29 check fail firmware
absent 'curl '
mock_board=J804 board_status=1 boot=mBoot-20457.41.3 check ok normal
mock_os=27.2 boot=mBoot-20457.41.2 check fail firmware
absent 'curl '
mock_os=26.7.5 boot=unknown check fail firmware
absent 'curl '
for value in 14.7 27.2.invalid; do
  mock_os="$value" check fail old
  grep -Fq 'SwiftUI' "$root/out"
  absent 'curl '
done
for problem in failed_space short_space bad_space extra_space; do
  check fail "$problem"
  grep -Fq 'free space' "$root/out"
  logged 'umount '
  absent 'curl '
  absent 'hdiutil attach'
done
for problem in interrupted network; do
  check fail "$problem"
  logged 'hangup '
  logged 'umount '
  absent 'hdiutil attach'
done
check ok busy_ram
test "$(grep -c '^umount ' "$root/log")" -eq 2
logged 'sleep 1'
# Keep the image and RAM disk if eject fails or the mount point stays occupied.
for fault in held late_attach late_detach; do
  export fault
  : >"$root/log"
  if "$shell" -s <"$root/run" >"$root/out" 2>&1; then exit 1; fi
  case "$fault" in
    held)
      grep -q 'Could not eject' "$root/out"
      test "$(grep -c '^hdiutil detach ' "$root/log")" -eq 2 ;;
    late_attach)
      grep -q 'mount point' "$root/out"
      absent 'hdiutil detach'
      absent 'AuroraInstaller --channel' ;;
    late_detach)
      grep -q 'mount point' "$root/out"
      logged 'hdiutil detach' ;;
  esac
  absent 'umount '
  test -f "$root/downloads/private dir/download/installer.dmg"
  rm -rf "$root/downloads/private dir"
  count=$((count+1))
done
check fail ram
check fail stop_ram
logged 'umount '
check fail stop_mount
logged 'hdiutil detach'
logged 'umount '
check fail launch
grep -Fq 'SwiftUI' "$root/out"
logged 'umount '
rm "$root/bin/spctl"
check ok codesign_only
logged 'and notarized'
rm "$root/bin/codesign"
check ok signature
logged '.dmg.sig'
check fail nosig
check fail badsig
absent 'hdiutil attach'
mv "$root/bin/shasum" "$root/disabled"
check ok openssl_hash
mv "$root/disabled" "$root/bin/shasum"
rm "$root/bin/openssl"
check fail missing
grep -q "Signature verification is unavailable" "$root/out"
absent 'hdiutil attach'
rm "$root/bin/shasum"
check fail nohash
grep -q 'SHA-256 is unavailable' "$root/out"

# Every proper prefix of the final call, including a cut just after its name.
sed '$d' "$root/run" >"$root/prefix"
call=$(tail -n 1 "$root/run")
: >"$root/log"
while [ -n "$call" ]; do
  call=${call%?}
  { cat "$root/prefix"; printf '%s' "$call"; } | "$shell" -s -- stable >/dev/null 2>&1 || :
  test ! -s "$root/log"
done
echo "$count scenarios and truncated input passed with $shell"
