#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PACKAGE_SCRIPT="$ROOT/Scripts/package_app.sh"
RELEASE_SCRIPT="$ROOT/Scripts/sign-and-notarize.sh"
FUNCTIONS_FILE=$(mktemp "${TMPDIR:-/tmp}/codexbar-package-signing-functions.XXXXXX")
trap 'rm -f "$FUNCTIONS_FILE"' EXIT

python3 - "$PACKAGE_SCRIPT" "$FUNCTIONS_FILE" <<'PY'
import sys
from pathlib import Path

script = Path(sys.argv[1]).read_text()
functions = []
for name in (
    'resolve_package_signing_mode',
    'verify_no_quarantine_attribute',
    'verify_packaged_app_integrity',
    'resign',
):
    start = script.index(f'{name}() {{')
    end = script.index('\n}\n', start) + 3
    functions.append(script[start:end])
Path(sys.argv[2]).write_text('\n\n'.join(functions))
PY

source "$FUNCTIONS_FILE"

unset CODEXBAR_SIGNING
SIGNING_MODE=
resolve_package_signing_mode
[[ "$SIGNING_MODE" == "adhoc" ]]

CODEXBAR_SIGNING=identity
resolve_package_signing_mode
[[ "$SIGNING_MODE" == "identity" ]]

CODEXBAR_SIGNING=invalid
if resolve_package_signing_mode 2>/dev/null; then
  echo "Invalid package signing mode unexpectedly succeeded" >&2
  exit 1
fi

grep -Fq 'CODEXBAR_SIGNING=identity ./Scripts/package_app.sh release' "$RELEASE_SCRIPT"
# Public package/artifact resolution must never fall back to an interactive
# macOS Keychain lookup during headless packaging.
grep -Fq -- '-packageAuthorizationProvider netrc' "$PACKAGE_SCRIPT"

TEMP_DIR=$(mktemp -d "${TMPDIR:-/tmp}/codexbar-package-signing.XXXXXX")
trap 'rm -f "$FUNCTIONS_FILE"; rm -rf "$TEMP_DIR"' EXIT
APP="$TEMP_DIR/CodexBar.app"
mkdir -p "$APP/Contents/Frameworks/Sparkle.framework"

xattr() {
  if [[ "${MOCK_QUARANTINE:-0}" == "1" ]]; then
    printf '0081;fake;Safari;https://example.invalid\n'
    return 0
  fi
  return 1
}

codesign() {
  return "${MOCK_CODESIGN_STATUS:-0}"
}

verify_packaged_app_integrity "$APP"

export MOCK_QUARANTINE=1
if verify_packaged_app_integrity "$APP" 2>/dev/null; then
  echo "Quarantined app unexpectedly passed integrity verification" >&2
  exit 1
fi
unset MOCK_QUARANTINE

export MOCK_CODESIGN_STATUS=1
if verify_packaged_app_integrity "$APP" 2>/dev/null; then
  echo "App with an invalid signature unexpectedly passed integrity verification" >&2
  exit 1
fi
unset MOCK_CODESIGN_STATUS

# A timestamp outage must retry every target, including calls without extra arguments.
(
  CODESIGN_ARGS=(--force --timestamp --options runtime --sign 'Fictional Developer ID')
  CODESIGN_ARGS_NO_TIMESTAMP=(--force --options runtime --sign 'Fictional Developer ID')
  calls="$TEMP_DIR/resign-calls"
  codesign() {
    printf 'CALL\0' >> "$calls"
    printf '%s\0' "$@" >> "$calls"
    for argument in "$@"; do
      [[ "$argument" != "--timestamp" ]] || return 1
    done
    return 0
  }
  resign "$TEMP_DIR/Fictional Framework"
  resign "$TEMP_DIR/Fictional CLI" --entitlements "$TEMP_DIR/Fictional CLI.entitlements"
  python3 - "$calls" "$TEMP_DIR" <<'PY'
import sys
from pathlib import Path
parts = Path(sys.argv[1]).read_bytes().decode().split('\0')
calls = []
for value in filter(None, parts):
    if value == 'CALL':
        calls.append([])
    else:
        calls[-1].append(value)
assert len(calls) == 4
for index, target in enumerate(['Fictional Framework', 'Fictional CLI']):
    first, retry = calls[index * 2:index * 2 + 2]
    assert Path(first[-1]) == Path(retry[-1]) == Path(sys.argv[2]) / target
    assert '--timestamp' in first and '--timestamp' not in retry
    assert [value for value in first if value != '--timestamp'] == retry
    assert ('--entitlements' in retry) == (index == 1)
print('Timestamp retry preserves target and optional entitlements.')
PY
)

python3 - "$PACKAGE_SCRIPT" <<'PY'
import itertools
import os
import plistlib
import subprocess
import sys
import tempfile
from datetime import datetime
from pathlib import Path

source = Path(sys.argv[1]).read_text()
start = source.index('BUNDLE_ID="com.audichuang.codexbar"')
end = source.index('BUILD_TIMESTAMP=', start)
generation = source[start:end]
assert source.index('validate_cloudkit_profile.py') < source.index('  swift build'), 'profile must be checked before compilation'
start = source.index('# Validate the CloudKit provisioning profile before compiling anything.')
end = source.index('\nfi', start) + len('\nfi')
validation = source[start:end]
start = source.index('# Embed provisioning profile')
end = source.index('\nfi', start) + len('\nfi')
embedding = source[start:end]

profile_cases = ['production', 'missing-push', 'development', 'expired', 'wrong-app', 'wrong-team',
                 'no-cloudkit', 'wrong-container', 'wrong-environment', 'corrupt']
for configuration, signing, profile_present, allow_lldb, profile_case in itertools.product(
    ['release', 'debug'], ['identity', 'adhoc'], [False, True], ['0', '1'], profile_cases,
):
    with tempfile.TemporaryDirectory(prefix='codexbar-entitlement-test-') as directory:
        root = Path(directory)
        app = root / 'CodexBar.app'
        (app / 'Contents').mkdir(parents=True)
        (root / 'Scripts').mkdir()
        validator = Path(sys.argv[1]).parent / 'validate_cloudkit_profile.py'
        if validator.exists():
            (root / 'Scripts/validate_cloudkit_profile.py').write_bytes(validator.read_bytes())
        mock_bin = root / 'bin'
        mock_bin.mkdir()
        security = mock_bin / 'security'
        security.write_text('#!/bin/bash\n[[ "$1 $2 $3" == "cms -D -i" ]] || exit 99\ncat "$4"\n')
        security.chmod(0o755)
        profile = root / 'Provisioning/CodexBar_Dev.provisionprofile'
        if profile_present:
            profile.parent.mkdir(parents=True)
            entitlements = {
                'com.apple.application-identifier': '37HFR5V2JJ.com.audichuang.codexbar',
                'com.apple.developer.team-identifier': '37HFR5V2JJ',
                'com.apple.developer.aps-environment': 'production',
                'com.apple.developer.icloud-services': '*',
                'com.apple.developer.icloud-container-identifiers': ['iCloud.com.audichuang.codexbar'],
                'com.apple.developer.icloud-container-environment': 'Production',
            }
            overrides = {
                'development': ('com.apple.developer.aps-environment', 'development'),
                'wrong-app': ('com.apple.application-identifier', '37HFR5V2JJ.com.example.other'),
                'wrong-team': ('com.apple.developer.team-identifier', 'TESTTEAM01'),
                'no-cloudkit': ('com.apple.developer.icloud-services', ['CloudDocuments']),
                'wrong-container': ('com.apple.developer.icloud-container-identifiers', ['iCloud.example.other']),
                'wrong-environment': ('com.apple.developer.icloud-container-environment', 'Development'),
            }
            if profile_case in overrides:
                key, value = overrides[profile_case]
                entitlements[key] = value
            if profile_case == 'missing-push':
                del entitlements['com.apple.developer.aps-environment']
            expiry = datetime(2000 if profile_case == 'expired' else 2099, 1, 1)
            profile.write_bytes(plistlib.dumps({'Entitlements': entitlements, 'ExpirationDate': expiry}))
            if profile_case == 'corrupt':
                profile.write_text('invalid profile')
        # An upstream profile must never satisfy the fork's provisioning requirement.
        upstream = root / 'Scripts/profiles/CodexBar-DeveloperID.provisionprofile'
        upstream.parent.mkdir(parents=True)
        upstream.write_text('incompatible upstream profile marker\n')
        env = dict(os.environ, ROOT=str(root), APP=str(app), APP_TEAM_ID='37HFR5V2JJ',
                   CODEXBAR_PRODUCTIVITY_PROFILE='',
                   CONF=configuration, LOWER_CONF=configuration, SIGNING_MODE=signing, ALLOW_LLDB=allow_lldb,
                   PATH=str(mock_bin) + os.pathsep + os.environ['PATH'])
        result = subprocess.run(['bash', '-eu', '-c', validation + '\n' + generation + '\n' + embedding],
                                env=env, capture_output=True, text=True)
        release_identity = configuration == 'release' and signing == 'identity'
        if allow_lldb == '1' and configuration != 'debug':
            assert result.returncode != 0, (configuration, signing, profile_present, allow_lldb)
            continue
        if release_identity and not profile_present:
            assert result.returncode != 0 and 'not found' in result.stderr, result.stderr
            continue
        if release_identity and profile_case != 'production':
            assert result.returncode != 0, f'{profile_case} profile unexpectedly accepted'
            assert 'Push Notifications' in result.stderr and str(profile) in result.stderr, result.stderr
            continue
        assert result.returncode == 0, result.stderr
        app_entitlements = plistlib.loads((root / '.build/entitlements/CodexBar.entitlements').read_bytes())
        widget_entitlements = plistlib.loads((root / '.build/entitlements/CodexBarWidget.entitlements').read_bytes())
        cli_entitlements = plistlib.loads((root / '.build/entitlements/CodexBarCLI.entitlements').read_bytes())
        assert app_entitlements['com.apple.security.automation.apple-events'] is True
        cloudkit = signing == 'identity'
        if cloudkit:
            assert app_entitlements['com.apple.developer.team-identifier'] == '37HFR5V2JJ'
            assert app_entitlements['com.apple.developer.icloud-container-environment'] == 'Production'
            assert app_entitlements['com.apple.developer.icloud-container-identifiers'] == ['iCloud.com.audichuang.codexbar']
            group = '37HFR5V2JJ.com.steipete.codexbar' + ('.debug' if configuration == 'debug' else '')
            assert app_entitlements['com.apple.security.application-groups'] == [group]
            assert widget_entitlements['com.apple.security.application-groups'] == [group]
            assert cli_entitlements['com.apple.security.application-groups'] == [group]
            assert 'com.apple.developer.icloud-services' not in widget_entitlements
            assert 'com.apple.developer.icloud-services' not in cli_entitlements
            if release_identity:
                assert app_entitlements['com.apple.developer.aps-environment'] == 'production'
            else:
                assert 'com.apple.developer.aps-environment' not in app_entitlements
        else:
            assert 'com.apple.developer.icloud-services' not in app_entitlements
            assert 'com.apple.developer.aps-environment' not in app_entitlements
            assert 'com.apple.security.application-groups' not in cli_entitlements
        assert widget_entitlements['com.apple.security.app-sandbox'] is True
        assert 'com.apple.security.automation.apple-events' not in widget_entitlements
        embedded = app / 'Contents/embedded.provisionprofile'
        assert embedded.exists() == profile_present
        if embedded.exists():
            assert embedded.read_bytes() == profile.read_bytes()
print(f'{16 * len(profile_cases)} entitlement/profile configuration cases passed.')

legacy = 'iCloud.com.audichuang.codexbar'
productivity = 'iCloud.com.o1xhack.productivity'
start = source.index('sign_main_app() {')
sign_main_app = source[start:source.index('\n}\n', start) + 3]
start = source.index('# Finally sign the app bundle itself')
sign_and_stage = source[start:source.index('\nfi', start) + 3]
for case in ['valid', 'wrong-leaf', 'legacy', 'no-legacy', 'development', 'wrong-app', 'expired', 'adhoc', 'debug']:
    with tempfile.TemporaryDirectory(prefix='codexbar-productivity-signing-') as directory:
        root = Path(directory)
        app = root / 'Test.app'
        (app / 'Contents').mkdir(parents=True)
        profile = root / 'successor.provisionprofile'
        ids = [legacy] if case == 'legacy' else [productivity] if case == 'no-legacy' else [legacy, productivity]
        profile.write_bytes(plistlib.dumps({
            'Platform': ['OSX'], 'ProvisionsAllDevices': True,
            'DeveloperCertificates': [b'retired-test-leaf', b'current-test-leaf'],
            'ExpirationDate': datetime(2000 if case == 'expired' else 2099, 1, 1),
            'Entitlements': {
                'com.apple.application-identifier': '37HFR5V2JJ.com.audichuang.codexbar' + ('.mobile' if case == 'wrong-app' else ''),
                'com.apple.developer.team-identifier': '37HFR5V2JJ',
                'com.apple.developer.ubiquity-kvstore-identifier': '37HFR5V2JJ.*',
                'com.apple.developer.icloud-services': '*',
                'com.apple.developer.icloud-container-environment': 'Development' if case == 'development' else 'Production',
                'com.apple.developer.icloud-container-identifiers': ids,
            },
        }))
        env = dict(os.environ, ROOT=str(root), APP=str(app), APP_TEAM_ID='37HFR5V2JJ', ALLOW_LLDB='0',
                   LOWER_CONF='debug' if case == 'debug' else 'release', SIGNING_MODE='adhoc' if case == 'adhoc' else 'identity',
                   CODEXBAR_PRODUCTIVITY_PROFILE=str(profile), STAGED_APP_PATH=str(root / 'stage-marker'),
                   PATH=str(root) + os.pathsep + os.environ['PATH'],
                   TEST_LEAF='unrelated-test-leaf' if case == 'wrong-leaf' else 'current-test-leaf')
        # Stub the OS signing tools; entitlement generation, profile embedding and leaf comparison run unmodified.
        (root / 'security').write_text('#!/bin/bash\n[[ "$1 $2 $3" == "cms -D -i" ]] || exit 1\ncat "$4"\n')
        (root / 'codesign').write_text('''#!/bin/bash
set -eu
case "$1" in
  --force) touch "$ROOT/mock-sealed" ;;
  --verify) [[ -f "$ROOT/mock-sealed" && "$2" == --strict && "$3" == *1.2.840.113635.100.6.1.13* && "$4" == "$APP" ]] ;;
  -d) [[ "$2" == --extract-certificates=* && "$3" == "$APP" ]]; printf %s "$TEST_LEAF" > "${2#*=}0" ;;
  *) exit 1 ;;
esac
''')
        for tool in ['security', 'codesign']:
            (root / tool).chmod(0o700)
        stage_stubs = 'CODESIGN_ARGS=(--force)\ncopy_app_bundle() { touch "$2"; }\nseal_app_bundle_copy() { :; }'
        result = subprocess.run(['bash', '-euo', 'pipefail', '-c', '\n'.join((generation, embedding, sign_main_app,
                                                                             stage_stubs, sign_and_stage))],
                                env=env, capture_output=True, text=True)
        if case == 'wrong-leaf':
            assert result.returncode != 0 and 'does not authorize the signed app leaf' in result.stderr, result.stderr
            assert (root / 'mock-sealed').exists() and not (root / 'stage-marker').exists()
            continue
        if case != 'valid':
            assert result.returncode != 0 and not (app / 'Contents/embedded.provisionprofile').exists(), case
            continue
        assert result.returncode == 0, result.stderr
        assert (root / 'stage-marker').exists()
        assert (app / 'Contents/embedded.provisionprofile').read_bytes() == profile.read_bytes()
        key = 'com.apple.developer.icloud-container-identifiers'
        ents = root / '.build/entitlements'
        assert plistlib.loads((ents / 'CodexBar.entitlements').read_bytes())[key] == [legacy, productivity]
        for name in ['CodexBarWidget', 'CodexBarCLI']:
            assert key not in plistlib.loads((ents / (name + '.entitlements')).read_bytes())
print('9 opt-in Productivity successor profile cases passed (including signed leaf mismatch before staging).')
PY

echo "Package signing tests passed."
