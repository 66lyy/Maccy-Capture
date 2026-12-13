import base64
import hashlib
import json
import os
import pathlib
import plistlib
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

from generate_update_feed import SPARKLE, create_appcast, create_metadata


class UpdateFeedTests(unittest.TestCase):
    def run_stable(self, runs, *, download_failures=0, corrupt=False, scenario=''):
        tag = 'maccy-capture-v2.11.0'
        script = pathlib.Path(__file__).with_name('publish_stable.sh').resolve()
        for index, response in enumerate(runs, start=1):
            if response is not None:
                (self.root / f'run-{index}.json').write_text(json.dumps({'workflow_runs': response}))
        dist = self.root / 'dist'
        dist.mkdir()
        self.info['CFBundleShortVersionString'] = '2.11.0'
        self.save_info()
        self.archive = self.archive.rename(dist / self.archive.name.replace('2.8.0-', '2.11.0-'))
        disk_image = self.archive.with_suffix('.dmg')
        if scenario == 'mismatched-dmg':
            disk_image = disk_image.with_name(disk_image.name.replace('1042.1', '1043.1'))
        disk_image.write_bytes(b'synthetic disk image')
        (dist / 'BUILD-INFO.txt').write_text(f'Source revision: {self.revision}\nVersion: 2.11.0\nBuild version: 1042.1\n')
        metadata = self.metadata()
        if scenario == 'invalid-signature':
            metadata['signature'] = ''
        if scenario == 'wrong-archive-hash':
            metadata['sha256'] = '0' * 64
        (dist / 'UPDATE-METADATA.json').write_text(json.dumps(metadata))
        if scenario in ('appcast', 'changed-appcast'):
            (dist / 'capture-appcast.xml').write_text('<rss/>')
        checksums = ''.join(f'{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.name}\n'
                            for path in sorted(dist.iterdir()) if scenario != 'missing-dmg-hash' or path != disk_image)
        if scenario == 'duplicate':
            checksums += checksums.splitlines(keepends=True)[0]
        elif scenario == 'extra':
            checksums += f'{hashlib.sha256(b"other").hexdigest()}  other.txt\n'
            (dist / 'other.txt').write_bytes(b'other')
        elif scenario == 'malformed':
            checksums = checksums.replace('  ', ' ', 1)
        if scenario != 'missing-manifest':
            (dist / 'SHA256SUMS.txt').write_text(checksums)
        changed = {'changed-dmg': disk_image, 'changed-build': dist / 'BUILD-INFO.txt',
                   'changed-metadata': dist / 'UPDATE-METADATA.json', 'changed-appcast': dist / 'capture-appcast.xml'}
        if scenario in changed:
            with changed[scenario].open('ab') as target:
                target.write(b' ')
        if corrupt:
            self.archive.write_bytes(b'corrupt')

        mock = self.root / 'gh'
        mock.write_text(r'''#!/usr/bin/env bash
set -euo pipefail
log="$RUNNER_TEMP/commands"
echo "$1 $2" >> "$log"
case "$1:$2" in
  api:*/releases/tags/*)
    if [[ "$FIXTURE_SCENARIO" == lookup-error ]]; then echo 'HTTP 503' >&2; exit 1; fi
    echo 'HTTP 404: Not Found' >&2; exit 1;;
  api:*/releases\?per_page=100)
    [[ "$3" == --paginate ]]
    if [[ "$FIXTURE_SCENARIO" == list-error ]]; then exit 1; fi
    echo '[{"tag_name":"unrelated","draft":true}]';;
  api:https://api.github.com/repos/fixture/capture/releases/99)
    if [[ "${4:-}" == PATCH ]]; then
      echo 'release edit' >> "$log"
      [[ "$*" == *'-F draft=false -F prerelease=false -f make_latest=true'* ]]
      exit
    fi
    if [[ "$FIXTURE_SCENARIO" == missing-id || ( "$FIXTURE_SCENARIO" == delayed-id && ! -f "$RUNNER_TEMP/started" ) ]]; then
      touch "$RUNNER_TEMP/started"; echo 'HTTP 404: Not Found' >&2; exit 1
    fi
    if [[ "$FIXTURE_SCENARIO" == published ]]; then jq '.draft = false' "$RUNNER_TEMP/stable-release.json"; exit; fi
    cat "$RUNNER_TEMP/stable-release.json";;
  api:*/commits/tags/*)
    if [[ ( "$FIXTURE_SCENARIO" == moved-tag && -f "$RUNNER_TEMP/stable-release.json" ) ||
      ( "$FIXTURE_SCENARIO" == changed-before-creation && $(grep -c '^run download$' "$log") -gt 0 ) ]]; then
      echo "b${FIXTURE_SHA:1}"
    else echo "$FIXTURE_SHA"; fi;;
  api:*/compare/*) echo identical;;
  api:*/actions/workflows/*)
    [[ "$2" == "repos/fixture/capture/actions/workflows/build-capture.yml/runs?branch=master&event=push&head_sha=$FIXTURE_SHA&per_page=100" ]]
    attempt=$(grep -c '/actions/workflows/' "$log")
    if (( attempt > FIXTURE_RESPONSES )); then attempt=$FIXTURE_RESPONSES; fi
    [[ -f "$RUNNER_TEMP/run-$attempt.json" ]] || exit 1
    jq -r "$4" "$RUNNER_TEMP/run-$attempt.json";;
  run:download)
    [[ "$3 $4 $5 $6" == '21 -n Maccy-Capture-macOS-universal-8 -D' ]]
    mkdir -p "$7"
    if (( $(grep -c '^run download$' "$log") <= FIXTURE_DOWNLOAD_FAILURES )); then
      touch "$7/partial"; exit 1
    fi
    [[ ! -e "$7/partial" ]]
    cp "$RUNNER_TEMP/dist/"* "$7/";;
  api:repos/fixture/capture/releases)
    echo 'release create' >> "$log"
    [[ "$3 $4" == '--method POST' && "$*" == *"-f tag_name=$MACCY_RELEASE_TAG -f target_commitish=$FIXTURE_SHA"* ]]
    [[ "$*" == *'-F draft=true -F prerelease=false -f make_latest=false'* ]]
    target="$FIXTURE_SHA"
    if [[ "$FIXTURE_SCENARIO" == wrong-target ]]; then target="b${FIXTURE_SHA:1}"; fi
    printf '{"id":99,"tag_name":"%s","target_commitish":"%s","draft":true,"url":"https://api.github.com/repos/fixture/capture/releases/99","assets":[]}' "$MACCY_RELEASE_TAG" "$target" > "$RUNNER_TEMP/stable-release.json"
    case "$FIXTURE_SCENARIO" in
      wrong-id) jq '.id = 98' "$RUNNER_TEMP/stable-release.json";;
      wrong-repo) jq '.url = "https://api.github.com/repos/fixture/other/releases/99"' "$RUNNER_TEMP/stable-release.json";;
      wrong-tag) jq '.tag_name = "other"' "$RUNNER_TEMP/stable-release.json";;
      *) cat "$RUNNER_TEMP/stable-release.json";;
    esac;;
  api:https://uploads.github.com/repos/fixture/capture/releases/99/assets\?name=*)
    echo 'release upload' >> "$log"
    [[ "$3 $4 $5" == '--method POST --input' && "$6" == "${2##*=}" ]]
    name="$6"
    if [[ "$FIXTURE_SCENARIO" == incomplete && "$name" == SHA256SUMS.txt ]]; then exit 0; fi
    if [[ "$FIXTURE_SCENARIO" == replaced-during-upload && "$name" == *.dmg ]]; then
      echo 'changed' >> "$name"
      shasum -a 256 "${name%.dmg}.zip" "$name" BUILD-INFO.txt UPDATE-METADATA.json > SHA256SUMS.txt
    fi
    digest="sha256:$(shasum -a 256 "$name" | cut -d ' ' -f 1)"
    if [[ "$FIXTURE_SCENARIO" == wrong-upload && "$name" == SHA256SUMS.txt ]]; then digest='sha256:wrong'; fi
    if [[ "$FIXTURE_SCENARIO" == changed-during-upload && "$name" == *.dmg ]]; then echo 'changed' >> "$name"; fi
    jq --arg name "$name" --arg digest "$digest" '(.assets | length) as $n | .assets += [{"id": (123 + $n), "name": $name, "state": "uploaded", "digest": $digest}]' \
      "$RUNNER_TEMP/stable-release.json" > "$RUNNER_TEMP/stable-release.next.json"
    mv "$RUNNER_TEMP/stable-release.next.json" "$RUNNER_TEMP/stable-release.json";;
  *) exit 99;;
esac
''')
        mock.chmod(0o755)
        sleep = self.root / 'sleep'
        sleep.write_text('#!/bin/sh\necho "sleep $1" >> "$RUNNER_TEMP/commands"\n')
        sleep.chmod(0o755)
        environment = os.environ | {
            'PATH': f"{self.root}:{os.environ['PATH']}", 'RUNNER_TEMP': str(self.root),
            'GITHUB_ACTIONS': 'true', 'GITHUB_EVENT_NAME': 'push', 'GITHUB_REF': f'refs/tags/{tag}',
            'GH_REPO': 'fixture/capture', 'MACCY_DEFAULT_BRANCH': 'master', 'MACCY_RELEASE_TAG': tag,
            'FIXTURE_SHA': self.revision, 'FIXTURE_RESPONSES': str(len(runs)),
            'FIXTURE_DOWNLOAD_FAILURES': str(download_failures),
            'FIXTURE_SCENARIO': scenario,
        }
        result = subprocess.run(['bash', str(script)], env=environment, capture_output=True, text=True, timeout=30)
        return result, (self.root / 'commands').read_text().splitlines()

    def build_run(self, status='completed', conclusion='success'):
        return {'id': 21, 'run_number': 8, 'status': status, 'conclusion': conclusion}

    def test_stable_waits_for_exact_build_then_retries_clean_download(self):
        runs = [None, [], [self.build_run('queued', None)], [self.build_run('in_progress', None)],
                [self.build_run(conclusion='cancelled') | {'id': 22}, self.build_run()]]
        result, commands = self.run_stable(runs, download_failures=2)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(commands.count('sleep 60'), 4)
        self.assertEqual(commands.count('run download'), 3)
        self.assertEqual(commands.count('sleep 30'), 2)
        self.assertEqual(commands.count('release create'), 1)
        self.assertEqual(commands.count('release edit'), 1)
        self.assertEqual(result.stdout.count('BUILD-INFO.txt: OK'), 2)
        self.assertIn('capture-appcast.xml: OK', result.stdout)

    def test_stable_requires_the_original_manifest_before_creating_a_draft(self):
        for scenario in ('missing-manifest', 'duplicate', 'extra', 'malformed', 'changed-dmg',
                         'changed-build', 'changed-metadata', 'changed-appcast'):
            with self.subTest(scenario=scenario):
                fixture = UpdateFeedTests()
                fixture.setUp()
                self.addCleanup(fixture.doCleanups)
                result, commands = fixture.run_stable([[fixture.build_run()]], scenario=scenario)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn('release create', commands)
                self.assertNotIn('release upload', commands)
                self.assertNotIn('release edit', commands)

    def test_stable_rechecks_the_appcast_when_resuming(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='appcast')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.count('capture-appcast.xml: OK'), 2)
        self.assertIn('release edit', commands)

    def test_local_changes_during_upload_cannot_be_blessed_by_new_checksums(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='changed-during-upload')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(commands.count('release upload'), 4)
        self.assertNotIn('release edit', commands)

    def test_stable_keeps_verified_checksums_when_local_files_are_replaced(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='replaced-during-upload')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('.dmg: FAILED', result.stdout)
        self.assertEqual(commands.count('release upload'), 4)
        self.assertNotIn('release edit', commands)

    def test_stable_rejects_mismatched_uploaded_digests(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='wrong-upload')
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn('checksum mismatch for SHA256SUMS.txt', result.stderr)
        self.assertNotIn('release edit', commands)

    def test_stable_times_out_when_build_never_appears(self):
        result, commands = self.run_stable([[]])
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn('Timed out', result.stderr)
        self.assertEqual(commands.count('sleep 60'), 65)
        self.assertNotIn('run download', commands)
        self.assertNotIn('release create', commands)

    def test_stable_rejects_invalid_build_identifiers(self):
        result, commands = self.run_stable([[self.build_run() | {'run_number': 'invalid'}]])
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn('Invalid build-capture run identifiers', result.stderr)
        self.assertNotIn('run download', commands)

    def test_stable_aborts_after_download_retries(self):
        result, commands = self.run_stable([[self.build_run()]], download_failures=6)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn('after 6 attempts', result.stderr)
        self.assertEqual(commands.count('run download'), 6)
        self.assertNotIn('release create', commands)

    def test_release_lookup_failure_does_not_create_a_draft(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='lookup-error')
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('release create', commands)

    def test_failed_draft_pagination_does_not_create_a_release(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='list-error')
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('release create', commands)

    def test_mismatched_disk_image_is_not_uploaded(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='mismatched-dmg')
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertNotIn('release create', commands)

    def test_missing_disk_image_checksum_blocks_draft_creation(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='missing-dmg-hash')
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('release create', commands)

    def test_invalid_signature_blocks_draft_creation(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='invalid-signature')
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('release create', commands)

    def test_inconsistent_archive_digest_blocks_draft_creation(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='wrong-archive-hash')
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn('release create', commands)

    def test_draft_target_must_match_even_after_creation(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='wrong-target')
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn('does not match', result.stderr)
        self.assertNotIn('release upload', commands)

    def test_draft_creation_binds_the_response_id_even_when_the_release_list_is_stale(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='delayed-id')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(commands.count('api repos/fixture/capture/releases?per_page=100'), 1)
        self.assertEqual(commands.count('release create'), 1)
        self.assertEqual(commands.count('sleep 1'), 1)
        self.assertEqual(commands.count('release upload'), 6)
        self.assertEqual(commands.count('release edit'), 1)

    def test_unverified_draft_identity_cannot_receive_assets_or_be_published(self):
        for scenario in ('wrong-id', 'wrong-repo', 'wrong-tag', 'missing-id'):
            with self.subTest(scenario=scenario):
                fixture = UpdateFeedTests()
                fixture.setUp()
                self.addCleanup(fixture.doCleanups)
                result, commands = fixture.run_stable([[fixture.build_run()]], scenario=scenario)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertEqual(commands.count('release create'), 1)
                self.assertNotIn('release upload', commands)
                self.assertNotIn('release edit', commands)

    def test_stable_rechecks_the_tag_before_draft_creation(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='changed-before-creation')
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn('tag changed', result.stderr)
        self.assertNotIn('release create', commands)

    def test_stable_rechecks_draft_before_touching_assets(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='published')
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn('immutable', result.stderr)
        self.assertNotIn('release upload', commands)
        self.assertNotIn('release edit', commands)

    def test_stable_rejects_a_changed_tag_before_publishing(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='moved-tag')
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn('tag changed', result.stderr)
        self.assertNotIn('release edit', commands)

    def test_incomplete_asset_list_does_not_go_live(self):
        result, commands = self.run_stable([[self.build_run()]], scenario='incomplete')
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn('incomplete', result.stderr)
        self.assertNotIn('release edit', commands)

    def test_stable_resumes_an_existing_draft_after_an_interrupted_upload(self):
        repository_root = pathlib.Path(__file__).resolve().parent.parent
        script = repository_root / 'script/publish_stable.sh'
        tag = 'maccy-capture-v2.11.0'
        distribution = self.root / 'dist'
        distribution.mkdir()
        archive = distribution / f'Maccy-Capture-2.11.0-build1042.1-{self.revision[:12]}-universal.zip'
        archive.write_bytes(b'synthetic stable archive')
        disk_image = archive.with_suffix('.dmg')
        disk_image.write_bytes(b'synthetic disk image')
        self.info['CFBundleShortVersionString'] = '2.11.0'
        self.save_info()
        metadata = create_metadata(archive, self.app, self.signature, self.revision)
        (distribution / 'UPDATE-METADATA.json').write_text(json.dumps(metadata), encoding='utf-8')
        (distribution / 'BUILD-INFO.txt').write_text(
            f'Source revision: {self.revision}\nVersion: 2.11.0\nBuild version: 1042.1\n', encoding='utf-8')
        (distribution / 'SHA256SUMS.txt').write_text(''.join(
            f'{hashlib.sha256(path.read_bytes()).hexdigest()}  {path.name}\n'
            for path in sorted(distribution.iterdir())), encoding='utf-8')

        release_file = self.root / 'release.json'
        commands = self.root / 'commands.jsonl'
        mock_gh = self.root / 'gh'
        mock_gh.write_text(
            f'#!{sys.executable}\n'
            'import hashlib, json, os, pathlib, sys\n'
            'args = sys.argv[1:]\n'
            'log = pathlib.Path(os.environ["COMMAND_LOG"])\n'
            'log.open("a").write(json.dumps(args) + "\\n")\n'
            'state_path = pathlib.Path(os.environ["RELEASE_FILE"])\n'
            'url = "https://api.github.com/repos/fixture/capture/releases/99"\n'
            'state = json.loads(state_path.read_text()) if state_path.exists() else None\n'
            'if args[:2] == ["api", "repos/fixture/capture/releases/tags/" + os.environ["MACCY_RELEASE_TAG"]]:\n'
            '    sys.exit("HTTP 404: Not Found")\n'
            'elif args == ["api", "repos/fixture/capture/releases?per_page=100", "--paginate"]:\n'
            '    print(json.dumps([state] if state else []))\n'
            'elif args[:2] == ["api", "repos/fixture/capture/commits/heads/master"]:\n'
            '    print("b" * 40 if os.environ.get("RETRIED") else os.environ["FIXTURE_SHA"])\n'
            'elif args[:2] == ["api", "repos/fixture/capture/commits/tags/" + os.environ["MACCY_RELEASE_TAG"]]:\n'
            '    sys.exit("HTTP 422: No commit found")\n'
            'elif args[:2] == ["api", "repos/fixture/capture/git/ref/tags/" + os.environ["MACCY_RELEASE_TAG"]]:\n'
            '    sys.exit("HTTP 404: Not Found")\n'
            'elif args[:2] == ["api", "repos/fixture/capture/compare/" + os.environ["FIXTURE_SHA"] + "...master"]:\n'
            '    print("identical")\n'
            'elif args[0] == "api" and "/actions/workflows/" in args[1]:\n'
            '    print("21 8 completed success")\n'
            'elif args == ["api", url]:\n'
            '    if state is None: sys.exit("missing release")\n'
            '    print(json.dumps(state))\n'
            'elif args[:2] == ["run", "download"]:\n'
            '    target = pathlib.Path(args[args.index("-D") + 1])\n'
            '    target.mkdir(parents=True, exist_ok=True)\n'
            '    source = pathlib.Path(os.environ["RUNNER_TEMP"]) / "dist"\n'
            '    [pathlib.Path(__import__("shutil").copy(path, target)) for path in source.iterdir()]\n'
            'elif args[:4] == ["api", "repos/fixture/capture/releases", "--method", "POST"]:\n'
            '    fields = dict(arg.split("=", 1) for arg in args if "=" in arg)\n'
            '    assert fields["draft"] == "true" and fields["prerelease"] == "false"\n'
            '    state = {"id": 99, "tag_name": fields["tag_name"], "target_commitish": fields["target_commitish"],\n'
            '             "draft": True, "url": url, "assets": []}\n'
            '    state_path.write_text(json.dumps(state)); print(json.dumps(state))\n'
            'elif args[1].startswith("https://uploads.github.com/repos/fixture/capture/releases/99/assets?name="):\n'
            '    state = json.loads(state_path.read_text())\n'
            '    path = pathlib.Path(args[args.index("--input") + 1])\n'
            '    assert args[1].endswith("?name=" + path.name) and args[2:4] == ["--method", "POST"]\n'
            '    existing = next((asset for asset in state["assets"] if asset["name"] == path.name), None)\n'
            '    if existing: sys.exit("immutable asset exists")\n'
            '    asset = {"id": len(state["assets"]) + 1, "name": path.name, "state": "starter", "digest": None}\n'
            '    state["assets"].append(asset); state_path.write_text(json.dumps(state))\n'
            '    if path.name.endswith(".dmg") and not os.environ.get("RETRIED"):\n'
            '        sys.exit("simulated interrupted upload")\n'
            '    asset.update(state="uploaded", digest="sha256:" + hashlib.sha256(path.read_bytes()).hexdigest())\n'
            '    state_path.write_text(json.dumps(state))\n'
            'elif args[:4] == ["api", "repos/fixture/capture/releases/assets/2", "--method", "DELETE"]:\n'
            '    assert state["assets"][1]["state"] == "starter"\n'
            '    state["assets"] = [asset for asset in state["assets"] if asset["id"] != 2]\n'
            '    state_path.write_text(json.dumps(state))\n'
            'elif args[:4] == ["api", url, "--method", "PATCH"]:\n'
            '    assert "draft=false" in args and "prerelease=false" in args and "make_latest=true" in args\n'
            '    state["draft"] = False; state_path.write_text(json.dumps(state))\n'
            'else: sys.exit("unexpected gh command: " + repr(args))\n',
            encoding='utf-8')
        mock_gh.chmod(0o700)
        environment = os.environ | {
            'PATH': f'{self.root}{os.pathsep}{os.environ["PATH"]}',
            'RUNNER_TEMP': str(self.root), 'COMMAND_LOG': str(commands), 'RELEASE_FILE': str(release_file),
            'GH_REPO': 'fixture/capture', 'MACCY_DEFAULT_BRANCH': 'master', 'MACCY_RELEASE_TAG': tag,
            'GITHUB_ACTIONS': 'true', 'GITHUB_EVENT_NAME': 'workflow_dispatch',
            'GITHUB_REF': 'refs/heads/master', 'FIXTURE_SHA': self.revision,
        }
        first = subprocess.run(['bash', str(script)], env=environment, capture_output=True, text=True, timeout=30)
        self.assertNotEqual(first.returncode, 0)
        self.assertTrue(release_file.exists(), first.stderr)
        draft = json.loads(release_file.read_text())
        self.assertTrue(draft['draft'])
        self.assertEqual(draft['tag_name'], tag)

        second = subprocess.run(['bash', str(script)], env=environment | {'RETRIED': 'yes'},
                                capture_output=True, text=True, timeout=30)
        self.assertEqual(second.returncode, 0, second.stderr)
        self.assertFalse(json.loads(release_file.read_text())['draft'])
        recorded = [json.loads(line) for line in commands.read_text().splitlines()]
        self.assertEqual(sum(command[1] == 'repos/fixture/capture/releases' for command in recorded), 1)
        self.assertEqual(sum(command[1].endswith('commits/heads/master') for command in recorded), 1)
        self.assertTrue(any(command[1:4] == ['repos/fixture/capture/releases/assets/2', '--method', 'DELETE']
                            for command in recorded))

    def test_stable_does_not_retry_or_publish_corrupt_artifact(self):
        result, commands = self.run_stable([[self.build_run()]], corrupt=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(commands.count('run download'), 1)
        self.assertNotIn('release create', commands)

    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = pathlib.Path(self.temporary.name)
        self.app = self.root / "Generated.app"
        (self.app / "Contents").mkdir(parents=True)
        self.info = {
            "CFBundleIdentifier": "local.maccy.capture",
            "CFBundleVersion": "1042.1",
            "CFBundleShortVersionString": "2.8.0",
            "LSMinimumSystemVersion": "14.0",
        }
        self.save_info()
        self.revision = "a" * 40
        self.archive = self.root / f"Maccy-Capture-2.8.0-build1042.1-{self.revision[:12]}-universal.zip"
        self.archive.write_bytes(b"synthetic archive fixture")
        self.signature = base64.b64encode(b"x" * 64).decode("ascii")

    def save_info(self):
        with (self.app / "Contents" / "Info.plist").open("wb") as target:
            plistlib.dump(self.info, target)

    def metadata(self):
        return create_metadata(self.archive, self.app, self.signature, self.revision)

    def test_metadata_contains_only_public_build_fields(self):
        metadata = self.metadata()
        self.assertEqual(metadata["version"], "1042.1")
        self.assertEqual(metadata["length"], len(b"synthetic archive fixture"))
        self.assertNotIn("PRIVATE", json.dumps(metadata))
        self.assertNotIn(str(self.root), json.dumps(metadata))

    def test_appcast_uses_exact_repository_asset_and_signature(self):
        root = ET.fromstring(create_appcast(self.metadata(), "fixture/capture", 123, self.archive))
        item = root.find("channel/item")
        self.assertEqual(item.find(f"{{{SPARKLE}}}version").text, "1042.1")
        enclosure = item.find("enclosure")
        self.assertEqual(enclosure.get("url"), "https://api.github.com/repos/fixture/capture/releases/assets/123")
        self.assertEqual(enclosure.get(f"{{{SPARKLE}}}edSignature"), self.signature)
        self.assertEqual(enclosure.get(f"{{{SPARKLE}}}installationType"), "application")

    def test_changed_archive_is_not_published(self):
        metadata = self.metadata()
        self.archive.write_bytes(b"tampered archive")
        with self.assertRaises(ValueError):
            create_appcast(metadata, "fixture/capture", 123, self.archive)

    def test_archive_name_must_match_metadata_on_creation_and_publication(self):
        metadata = self.metadata()
        for key, value in [('version', '1043.1'), ('shortVersion', '2.8.1'), ('sourceRevision', 'b' * 40),
                           ('minimumSystemVersion', 'invalid'), ('length', 0)]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                create_appcast(metadata | {key: value}, 'fixture/capture', 123, self.archive)
        self.info['CFBundleVersion'] = '1043.1'
        self.save_info()
        with self.assertRaises(ValueError):
            self.metadata()

    def test_changed_archive_same_length_is_rejected(self):
        metadata = self.metadata()
        self.archive.write_bytes(b'X' * metadata['length'])
        with self.assertRaisesRegex(ValueError, 'checksum'):
            create_appcast(metadata, 'fixture/capture', 123, self.archive)

    def test_unsigned_metadata_is_rejected(self):
        with self.assertRaises(ValueError):
            create_metadata(self.archive, self.app, "", self.revision)
        metadata = self.metadata()
        metadata["signature"] = ""
        with self.assertRaises(ValueError):
            create_appcast(metadata, "fixture/capture", 123, self.archive)

    def test_upstream_identity_and_wrong_revision_are_rejected(self):
        self.info["CFBundleIdentifier"] = "fixture.original.app"
        self.save_info()
        with self.assertRaises(ValueError):
            self.metadata()
        self.info["CFBundleIdentifier"] = "local.maccy.capture"
        self.save_info()
        with self.assertRaises(ValueError):
            create_metadata(self.archive, self.app, self.signature, "b" * 40)

    def test_malformed_repository_and_version_are_rejected(self):
        metadata = self.metadata()
        for repository in ["fixture/capture?leak=true", "https://fixture.invalid", "fixture/capture/other"]:
            with self.assertRaises(ValueError):
                create_appcast(metadata, repository, 123, self.archive)
        self.info["CFBundleVersion"] = "arbitrary"
        self.save_info()
        with self.assertRaises(ValueError):
            self.metadata()

    def test_stable_tag_push_requires_a_successful_build_of_that_commit(self):
        script = pathlib.Path(__file__).resolve().with_name("publish_stable.sh")
        tag = "maccy-capture-v2.11.0"
        command_log = self.root / "stable-commands.log"
        mock_gh = self.root / "gh"
        mock_gh.write_text(
            "#!/bin/sh\n"
            'printf "%s\\n" "$2" >> "$COMMAND_LOG"\n'
            'case "$2" in\n'
            '  */releases/tags/*) exit 1 ;;\n'
            '  */commits/tags/*) [ "$TAG_EXISTS" = yes ] && printf "%s\\n" "$REVISION" ;;\n'
            '  */compare/*) printf "%s\\n" "$COMPARE_STATUS" ;;\n'
            '  */actions/workflows/*) echo "21 8 completed failure" ;;\n'
            "  *) exit 1 ;;\n"
            "esac\n",
            encoding="utf-8",
        )
        mock_gh.chmod(0o700)
        environment = os.environ | {
            "PATH": f"{self.root}{os.pathsep}{os.environ['PATH']}",
            "COMMAND_LOG": str(command_log),
            "REVISION": self.revision,
            "TAG_EXISTS": "yes",
            "COMPARE_STATUS": "ahead",
            "GH_REPO": "fixture/capture",
            "GITHUB_ACTIONS": "true",
            "GITHUB_REF": f"refs/tags/{tag}",
            "GITHUB_EVENT_NAME": "push",
            "MACCY_DEFAULT_BRANCH": "master",
            "MACCY_RELEASE_TAG": tag,
        }

        def run(**overrides):
            command_log.write_text("", encoding="utf-8")
            result = subprocess.run(
                ["bash", str(script)], env=environment | overrides, capture_output=True, text=True,
            )
            self.assertEqual(result.returncode, 2, result.stderr)
            return result.stderr, command_log.read_text().splitlines()

        stderr, commands = run()
        self.assertIn("finished with failure; not publishing", stderr)
        self.assertEqual(commands, [
            f"repos/fixture/capture/commits/tags/{tag}",
            f"repos/fixture/capture/compare/{self.revision}...master",
            "repos/fixture/capture/actions/workflows/build-capture.yml/"
            f"runs?branch=master&event=push&head_sha={self.revision}&per_page=100",
        ])
        stderr, commands = run(TAG_EXISTS="no")
        self.assertIn("Could not resolve the release tag", stderr)
        self.assertEqual(commands[-1], f"repos/fixture/capture/commits/tags/{tag}")
        stderr, commands = run(TAG_EXISTS="no", GITHUB_EVENT_NAME="workflow_dispatch", GITHUB_REF="refs/heads/master")
        self.assertIn("Could not resolve the release tag", stderr)
        self.assertEqual(commands, [f"repos/fixture/capture/commits/tags/{tag}"])
        stderr, commands = run(COMPARE_STATUS="diverged")
        self.assertIn("is not on master", stderr)
        self.assertEqual(commands[-1], f"repos/fixture/capture/compare/{self.revision}...master")
        for invalid in [
            {"GITHUB_REF": "refs/heads/master"},
            {"GITHUB_REF": "refs/tags/maccy-capture-v2.11.1"},
            {"MACCY_RELEASE_TAG": f"{tag}-build1120.1", "GITHUB_REF": f"refs/tags/{tag}-build1120.1"},
            {"MACCY_RELEASE_TAG": "capture-v2.11.0", "GITHUB_REF": "refs/tags/capture-v2.11.0"},
        ]:
            with self.subTest(invalid=invalid):
                _, commands = run(**invalid)
                self.assertEqual(commands, [])

    def test_publishing_uploads_packages_before_activating_the_feed(self):
        repository_root = pathlib.Path(__file__).resolve().parent.parent
        distribution = self.root / "dist"
        distribution.mkdir()
        archive = distribution / self.archive.name
        archive.write_bytes(self.archive.read_bytes())
        disk_image = archive.with_suffix(".dmg")
        disk_image.write_bytes(b"synthetic disk image")
        metadata = distribution / "UPDATE-METADATA.json"
        metadata.write_text(json.dumps(self.metadata()), encoding="utf-8")
        build_info = distribution / "BUILD-INFO.txt"
        build_info.write_text(f"Source revision: {self.revision}\nVersion: 2.8.0\nBuild version: 1042.1\n", encoding="utf-8")
        checksums = distribution / "SHA256SUMS.txt"
        checksums.write_text(
            "".join(
                f"{hashlib.sha256(source.read_bytes()).hexdigest()}  {source.name}\n"
                for source in [archive, disk_image, metadata, build_info]
            ),
            encoding="utf-8",
        )
        command_log = self.root / "commands.jsonl"
        asset_store = self.root / "assets.json"
        mock_gh = self.root / "gh"
        mock_gh.write_text(
            f"#!{sys.executable}\n"
            "import hashlib, json, os, pathlib, sys\n"
            "arguments = sys.argv[1:]\n"
            "store = pathlib.Path(os.environ['ASSET_STORE'])\n"
            "exists = store.exists()\n"
            "assets = json.loads(store.read_text()) if exists else {}\n"
            "release_file = pathlib.Path(os.environ['ASSET_STORE'] + '.release.json')\n"
            "url = 'https://api.github.com/repos/fixture/capture/releases/99'\n"
            "interrupted = pathlib.Path(os.environ['ASSET_STORE'] + '.interrupted')\n"
            "def snapshot():\n"
            "    store.write_text(json.dumps(assets))\n"
            "with open(os.environ['COMMAND_LOG'], 'a') as log:\n"
            "    log.write(json.dumps(arguments) + '\\n')\n"
            "if any('capture-latest' in arg for arg in arguments): sys.exit('rolling release must not be touched')\n"
            "if arguments[:2] == ['api', 'repos/fixture/capture/releases?per_page=30']:\n"
            "    print(json.dumps([\n"
            "        {'tag_name': 'maccy-capture-v2.7.0', 'draft': False, 'published_at': '2026-11-20T07:26:36Z'},\n"
            "        {'tag_name': 'maccy-capture-v2.8.0-build1041.1', 'draft': False, 'published_at': '2026-11-20T07:36:57Z'}]))\n"
            "elif arguments[0] == 'api' and '/compare/' in arguments[1]:\n"
            "    print(json.dumps({'commits': [\n"
            "        {'sha': 'b'*40, 'parents': [{}], 'commit': {'message': 'First change\\nbody'}},\n"
            "        {'sha': 'c'*40, 'parents': [{}, {}], 'commit': {'message': 'Merge omitted'}},\n"
            "        {'sha': 'a'*40, 'parents': [{}], 'commit': {'message': 'Newest change'}}],\n"
            "        'files': [{'patch': 'x' * 300000}]}))\n"
            "elif arguments == ['api', 'repos/fixture/capture/releases?per_page=100', '--paginate']:\n"
            "    print('[]')\n"
            "    if interrupted.exists(): print(json.dumps([json.loads(release_file.read_text())]))\n"
            "elif arguments[0] == 'api' and ('/releases/tags/' in arguments[1] or arguments == ['api', url]):\n"
            "    if not release_file.exists():\n"
            "        sys.exit('HTTP 404: Not Found')\n"
            "    release = json.loads(release_file.read_text())\n"
            "    if '/releases/tags/' in arguments[1] and release['draft']: sys.exit('HTTP 404: Not Found')\n"
            "    release['assets'] = list(assets.values())\n"
            "    print(json.dumps(release))\n"
            "elif arguments[1].startswith('https://uploads.github.com/repos/fixture/capture/releases/99/assets?name='):\n"
            "    path = pathlib.Path(arguments[arguments.index('--input') + 1])\n"
            "    assert arguments[1].endswith('?name=' + path.name) and arguments[2:4] == ['--method', 'POST']\n"
            "    assert 'Content-Type: application/octet-stream' in arguments\n"
            "    identifier = max([122] + [asset['id'] for asset in assets.values()]) + 1\n"
            "    if path.name in assets: sys.exit('cannot replace an immutable asset')\n"
            "    assets[path.name] = {'id': identifier, 'name': path.name, 'state': 'uploaded',\n"
            "        'created_at': '2026-11-20T02:00:00Z',\n"
            "        'digest': 'sha256:' + hashlib.sha256(path.read_bytes()).hexdigest()}\n"
            "    snapshot()\n"
            "    if path.name.endswith('.zip') and not interrupted.exists():\n"
            "        assets[path.name]['state'] = 'starter'; assets[path.name]['digest'] = None\n"
            "        snapshot(); interrupted.touch(); sys.exit('simulated interrupted upload')\n"
            "elif arguments[:4] == ['api', 'repos/fixture/capture/releases/assets/123', '--method', 'DELETE']:\n"
            "    name = next(name for name, asset in assets.items() if asset['id'] == 123)\n"
            "    assert assets[name]['state'] == 'starter'\n"
            "    del assets[name]\n"
            "    snapshot()\n"
            "elif arguments[:4] == ['api', 'repos/fixture/capture/releases', '--method', 'POST']:\n"
            "    assert not release_file.exists()\n"
            "    fields = dict(arg.split('=', 1) for arg in arguments if '=' in arg)\n"
            "    release = {'tag_name': fields['tag_name'], 'target_commitish': fields['target_commitish'],\n"
            "        'draft': True, 'id': 99, 'url': url, 'html_url': 'https://github.com/fixture/capture/releases/tag/untagged-abc'}\n"
            "    release_file.write_text(json.dumps(release)); print(json.dumps(release))\n"
            "    snapshot()\n"
            "elif arguments[:4] == ['api', url, '--method', 'PATCH']:\n"
            "    assert 'draft=false' in arguments and 'prerelease=true' in arguments and 'make_latest=false' in arguments\n"
            "    release = json.loads(release_file.read_text()); release['draft'] = False\n"
            "    release_file.write_text(json.dumps(release))\n"
            "else: sys.exit('unexpected gh command: ' + repr(arguments))\n"
            "for argument in arguments:\n"
            "    if argument.startswith('body=@'):\n"
            "        pathlib.Path(os.environ['NOTES_COPY']).write_text(pathlib.Path(argument[6:]).read_text())\n",
            encoding="utf-8",
        )
        mock_gh.chmod(0o700)
        environment = os.environ | {
            "PATH": f"{self.root}{os.pathsep}{os.environ['PATH']}",
            "COMMAND_LOG": str(command_log),
            "ASSET_STORE": str(asset_store),
            "NOTES_COPY": str(self.root / "notes.md"),
            "GH_REPO": "fixture/capture",
            "GITHUB_SHA": self.revision,
            "GITHUB_ACTIONS": "true",
            "GITHUB_REF": "refs/heads/master",
            "GITHUB_EVENT_NAME": "push",
            "MACCY_DEFAULT_BRANCH": "master",
            "MACCY_DIST_DIR": str(distribution),
        }
        first_attempt = subprocess.run(
            ["bash", str(repository_root / "script/publish_prerelease.sh")],
            env=environment,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(first_attempt.returncode, 0)
        self.assertIn('simulated interrupted upload', first_attempt.stderr)
        second_attempt = subprocess.run(
            ["bash", str(repository_root / "script/publish_prerelease.sh")],
            env=environment,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(second_attempt.returncode, 0, second_attempt.stderr)
        commands = [json.loads(line) for line in command_log.read_text().splitlines()]
        compares = [c for c in commands if c[0] == 'api' and '/compare/' in c[1]]
        self.assertEqual(compares, [
            ['api', f'repos/fixture/capture/compare/maccy-capture-v2.8.0-build1041.1...{self.revision}']
        ] * 2)
        tag = "maccy-capture-v2.8.0-build1042.1"
        creates = [c for c in commands if c[1:4] == ['repos/fixture/capture/releases', '--method', 'POST']]
        self.assertEqual(len(creates), 1)
        self.assertIn(f'tag_name={tag}', creates[0])
        self.assertIn('name=Maccy Capture 2.8.0 test build 1042.1', creates[0])
        for option in ['draft=true', 'prerelease=true', 'make_latest=false', f'target_commitish={self.revision}']:
            self.assertIn(option, creates[0])
        self.assertEqual(sum(c[1].endswith('releases?per_page=100') for c in commands), 2)
        build_uploads = [c for c in commands if c[1].startswith('https://uploads.github.com/')]
        self.assertEqual(len(build_uploads), 7, "retry deletes the incomplete starter and re-uploads it once")
        enclosure = ET.parse(distribution / "capture-appcast.xml").find("channel/item/enclosure")
        uploaded_zip = json.loads(asset_store.read_text())[archive.name]
        self.assertEqual(enclosure.get("url"),
                         f"https://api.github.com/repos/fixture/capture/releases/assets/{uploaded_zip['id']}")
        self.assertEqual(enclosure.get("length"), str(archive.stat().st_size))
        self.assertEqual(enclosure.get(f"{{{SPARKLE}}}edSignature"), self.signature)
        self.assertTrue(all('--clobber' not in c for c in build_uploads))
        self.assertEqual(commands[-1][1:4], ['https://api.github.com/repos/fixture/capture/releases/99', '--method', 'PATCH'])
        self.assertTrue(any(c[1:4] == ['repos/fixture/capture/releases/assets/123', '--method', 'DELETE'] for c in commands))
        notes = (self.root / "notes.md").read_text()
        self.assertIn("Changes / 更新内容", notes)
        self.assertLess(notes.index('Newest change'), notes.index('First change'))
        self.assertNotIn('Merge omitted', notes)
        build_store = asset_store
        published_assets = json.loads(build_store.read_text())
        published_assets[archive.name]['digest'] = 'sha256:wrong'
        build_store.write_text(json.dumps(published_assets))
        mismatch = subprocess.run(
            ['bash', str(repository_root / 'script/publish_prerelease.sh')],
            env=environment, capture_output=True, text=True, check=False,
        )
        self.assertNotEqual(mismatch.returncode, 0)
        self.assertIn('refusing to replace it', mismatch.stderr)
        commands = [json.loads(line) for line in command_log.read_text().splitlines()]
        self.assertFalse(any("capture-latest" in arg for command in commands for arg in command))


if __name__ == "__main__":
    unittest.main()
