#!/bin/bash
set -euo pipefail

project=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
runner=${1:-$project/build/bin/armbridge-run}
[[ $runner = /* ]] || runner="$PWD/$runner"
[[ -x $runner ]] || { printf 'Missing ArmBridge CLI %s\n' "$runner" >&2; exit 69; }
manager="$project/Tools/enable-cli.sh"

scratch=$(mktemp -d "${TMPDIR:-/tmp}/armbridge-cli.XXXXXXXX")
scratch=$(cd -- "$scratch" && pwd -P)
trap 'rm -rf -- "$scratch"' EXIT
mkdir "$scratch/home" "$scratch/tmp" "$scratch/other-bin"
export HOME="$scratch/home" CFFIXED_USER_HOME="$scratch/home" TMPDIR="$scratch/tmp/"
export PATH="$HOME/.local/bin:$scratch/other-bin:/usr/bin:/bin:/usr/sbin:/sbin"
export ARMBRIDGE_CLI_TEST='fixture environment'
cd "$scratch"

arm="$scratch/ARM fixture"
intel="$scratch/Intel fixture"
universal="$scratch/Universal fixture"
stdout="$scratch/stdout"
stderr="$scratch/stderr"
input="$scratch/stdin"
printf 'fixture stdin\n' >"$input"

clang -arch arm64 -O2 -mmacosx-version-min=26.0 "$project/Tests/CLI.c" -o "$arm"
clang -arch x86_64 -O2 -mmacosx-version-min=26.0 "$project/Tests/CLI.c" -o "$intel"
lipo -create "$arm" "$intel" -output "$universal"
codesign --force --sign - --timestamp=none "$arm" "$intel" "$universal"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    [[ ! -s $stdout ]] || cat "$stdout" >&2
    [[ ! -s $stderr ]] || cat "$stderr" >&2
    exit 1
}

expect() {
    local wanted=$1 got=0
    shift
    "$@" <"$input" >"$stdout" 2>"$stderr" || got=$?
    [[ $got == "$wanted" ]] || fail "$* returned $got, expected $wanted"
}

expect_fixture() {
    local architecture=$1 argv0=$2
    printf '%s\n%s\n%s\n%s\n%s\n%s\n' "$architecture" "$argv0" '' '--arg with spaces *' \
        "$ARMBRIDGE_CLI_TEST" 'fixture stdin' >"$scratch/expected"
    cmp -s "$scratch/expected" "$stdout" || fail 'arguments, stdin, stdout, or environment changed'
    [[ $(cat "$stderr") == 'fixture stderr' ]] || fail 'guest stderr changed'
}

expect 0 "$runner" --check-arm "$arm"
[[ ! -s $stdout && ! -s $stderr ]] || fail 'preflight ran the guest'
expect 23 env HAO_FLAGS=u HAO_TEST_ONLY=reserved HAO_ARM_CLI_FD=0 "$runner" -- "$arm" '' '--arg with spaces *'
expect_fixture arm64 "$arm"
expect 23 "$runner" './ARM fixture' '' '--arg with spaces *'
expect_fixture arm64 './ARM fixture'
ln -s "$arm" "$scratch/other-bin/armbridge-cli-on-path"
expect 23 "$runner" armbridge-cli-on-path '' '--arg with spaces *'
expect_fixture arm64 armbridge-cli-on-path
expect 23 env PATH=:/usr/bin:/bin "$runner" 'ARM fixture' '' '--arg with spaces *'
expect_fixture arm64 'ARM fixture'
expect 23 "$runner" "$intel" '' '--arg with spaces *'
expect_fixture x86_64 "$intel"
expect 23 "$runner" "$universal" '' '--arg with spaces *'
expect_fixture x86_64 "$universal"
expect 0 "$runner" printf '%s\n' 'native path lookup'
[[ $(cat "$stdout") == 'native path lookup' ]] || fail 'native PATH lookup changed'

printf '#!/bin/sh\nprintf "%%s\\n" "$1"\nexit 42\n' >"$scratch/native script"
chmod +x "$scratch/native script"
expect 42 "$runner" "$scratch/native script" 'shebang argument'
[[ $(cat "$stdout") == 'shebang argument' ]] || fail 'native script argument changed'
expect 127 "$runner" "$scratch/missing"
printf 'plain text\n' >"$scratch/plain"
chmod +x "$scratch/plain"
expect 126 "$runner" "$scratch/plain"
echo 'PASS: ARM, Intel, Universal, shebang, argv, environment, stdio and status'

expect 0 bash "$manager" --runner "$runner" "$arm" armbridge-cli-fixture
[[ -L $HOME/.local/bin/armbridge-cli-fixture ]] || fail 'registration missing from the user bin'
expect 0 bash "$manager" --runner "$runner" "$arm" armbridge-cli-fixture
expect 23 armbridge-cli-fixture '' '--arg with spaces *'
expect_fixture arm64 armbridge-cli-fixture
expect 23 "$runner" armbridge-cli-fixture '' '--arg with spaces *'
expect_fixture arm64 armbridge-cli-fixture
expect 0 bash "$manager" --runner "$runner" "$arm" armbridge-cli-on-path
expect 23 armbridge-cli-on-path '' '--arg with spaces *'
expect_fixture arm64 armbridge-cli-on-path
expect 0 bash "$manager" --runner "$runner" --disable armbridge-cli-on-path
[[ $(readlink "$scratch/other-bin/armbridge-cli-on-path") == "$arm" ]] || fail 'removed the original PATH entry'

printf '#!/bin/sh\nexit 62\n' >"$scratch/other-bin/armbridge-cli-occupied"
chmod +x "$scratch/other-bin/armbridge-cli-occupied"
expect 73 bash "$manager" --runner "$runner" "$arm" armbridge-cli-occupied
expect 62 armbridge-cli-occupied
expect 73 bash "$manager" --runner "$runner" "$arm" printf
printf 'foreign symlink target\n' >"$scratch/other file"
ln -s "$scratch/other file" "$HOME/.local/bin/armbridge-cli-foreign"
expect 73 bash "$manager" --runner "$runner" "$arm" armbridge-cli-foreign
expect 73 bash "$manager" --runner "$runner" --disable armbridge-cli-foreign
[[ $(readlink "$HOME/.local/bin/armbridge-cli-foreign") == "$scratch/other file" ]] || fail 'foreign link changed'

mv "$arm" "$scratch/Original ARM fixture"
cp "$intel" "$arm"
expect 126 armbridge-cli-fixture '' '--arg with spaces *'
mv -f "$scratch/Original ARM fixture" "$arm"
xattr -w com.apple.quarantine '0081;00000001;ArmBridgeFixture;' "$arm"
expect 126 armbridge-cli-fixture '' '--arg with spaces *'
[[ $(xattr -p com.apple.quarantine "$arm") == '0081;00000001;ArmBridgeFixture;' ]] || fail 'alias dispatch changed quarantine'
xattr -d com.apple.quarantine "$arm"
expect 0 bash "$manager" --runner "$runner" --disable armbridge-cli-fixture
expect 0 bash "$manager" --runner "$runner" --disable armbridge-cli-fixture
[[ ! -L $HOME/.local/bin/armbridge-cli-fixture && -f $arm ]] || fail 'removal changed the original file'
echo 'PASS: user registration, automatic dispatch, collision handling and removal'

cp "$arm" "$scratch/Unsigned"
codesign --remove-signature "$scratch/Unsigned"
expect 126 env HAO_FLAGS=u "$runner" "$scratch/Unsigned"
[[ ! -s $stdout ]] || fail 'unsigned guest ran'
cp "$arm" "$scratch/Tampered"
printf '\377' | dd of="$scratch/Tampered" bs=1 seek=5000 conv=notrunc 2>/dev/null
expect 126 "$runner" --check-arm "$scratch/Tampered"
cp "$arm" "$scratch/SetID"
chmod u+s "$scratch/SetID"
expect 126 "$runner" --check-arm "$scratch/SetID"
cp "$arm" "$scratch/Hardened"
codesign --force --sign - --options runtime --timestamp=none "$scratch/Hardened"
expect 126 "$runner" --check-arm "$scratch/Hardened"

cat >"$scratch/entitlements.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>com.apple.security.app-sandbox</key><true/></dict></plist>
EOF
cp "$arm" "$scratch/Entitled"
codesign --force --sign - --timestamp=none --entitlements "$scratch/entitlements.plist" "$scratch/Entitled"
expect 126 "$runner" --check-arm "$scratch/Entitled"
mkdir -p "$scratch/Fixture.app/Contents/MacOS"
cp "$arm" "$scratch/Fixture.app/Contents/MacOS/CLI"
expect 126 "$runner" --check-arm "$scratch/Fixture.app/Contents/MacOS/CLI"
expect 126 /usr/bin/sandbox-exec -p '(version 1) (allow default)' "$runner" --check-arm "$arm"
grep -q 'sandboxed process' "$stderr" || fail 'sandbox refusal reason missing'

mkdir "$scratch/Downloaded"
cp "$arm" "$scratch/Downloaded/CLI"
xattr -w com.apple.quarantine '0081;00000001;ArmBridgeFixture;' "$scratch/Downloaded"
xattr -w com.apple.quarantine '0081;00000002;ArmBridgeFixture;' "$scratch/Downloaded/CLI"
expect 126 "$runner" --check-arm "$scratch/Downloaded/CLI"
[[ $(xattr -p com.apple.quarantine "$scratch/Downloaded/CLI") == '0081;00000002;ArmBridgeFixture;' ]] || fail 'file quarantine changed'
expect 126 bash "$manager" --runner "$runner" "$scratch/Downloaded/CLI" armbridge-cli-download
[[ ! -e $HOME/.local/bin/armbridge-cli-download ]] || fail 'registered quarantined executable'
cp "$arm" "$scratch/Downloaded/Unmarked"
expect 126 "$runner" --check-arm "$scratch/Downloaded/Unmarked"
[[ $(xattr -p com.apple.quarantine "$scratch/Downloaded") == '0081;00000001;ArmBridgeFixture;' ]] || fail 'directory quarantine changed'
echo 'PASS: refusal of unsigned, tampered, set-ID, hardened, entitled, app-bundled, sandboxed and quarantined ARM commands'
