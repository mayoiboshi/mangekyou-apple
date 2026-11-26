#!/usr/bin/env python3
"""Supply one digest-pinned local replay resource for the native CLI."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

from mangekyou_p0 import ROOT, ProbeError, absolute, read_bounded, safe_member_name
from merge_replay_receipts import FIELDS, key, load_replay
from sample_resources import LARGE_MOVIE_LIMIT, MEMBER_LIMIT, copy_exclusive


def supply(request, replay, game, assets, pinned_digest=None):
    private = ROOT / 'private'
    if private not in assets.parents or any(path.is_symlink() for path in (assets, *assets.parents)):
        raise ProbeError('resource_output_must_be_private')
    if any(assets == source or assets in source.parents or source in assets.parents for source in (game, replay)):
        raise ProbeError('resource_output_overlaps_input')
    summary, catalog = load_replay(replay)
    matches = set()
    rows = catalog['items'] if pinned_digest else (entry for field in FIELDS for entry in summary[field])
    for row in rows:
        logical = safe_member_name(row['logical_path'])
        relative = safe_member_name(row['source_file'])
        identity = relative if pinned_digest else key(logical)
        if (hashlib.sha256(identity.encode('utf-8')).hexdigest() == request
                and (pinned_digest is None or row['sha256'] == pinned_digest)):
            matches.add((logical, relative, row['sha256']))
    if len(matches) != 1:
        raise ProbeError('resource_receipt_missing_or_ambiguous')
    logical, relative, expected = matches.pop()
    if not pinned_digest and key(logical) not in {key(name) for name in catalog.get('indexedResourceNames', [])}:
        raise ProbeError('resource_receipt_not_indexed')
    if not re.fullmatch(r'[a-f0-9]{64}', expected):
        raise ProbeError('resource_receipt_invalid_digest')
    archive, separator, member = relative.partition('/')
    extension = Path(member).suffix.lower()
    allowed = {'.png', '.jpg', '.jpeg', '.bmp', '.b', '.ogg', '.wav', '.ogv'}
    if pinned_digest:
        allowed.update({'.s', '.txt', '.dat'})
    if not separator or not re.fullmatch(r'data[0-9]+\.pack', archive) or extension not in allowed:
        raise ProbeError('resource_receipt_archive_path_invalid')
    reference = dict(logical_path=logical, source_file=relative, sha256=expected)
    large_movie = extension == '.ogv' and summary.get('large_movie_resource') == reference
    limit = LARGE_MOVIE_LIMIT if large_movie else MEMBER_LIMIT
    try:
        payload = read_bounded(assets / relative, limit)
    except FileNotFoundError:
        with tempfile.TemporaryDirectory(prefix='replay-resource-', dir=private) as folder:
            staging = Path(folder)
            command = [str(ROOT / '.venv/bin/python'), str(ROOT / 'tools/sample_resources.py'), '--game-dir', str(game),
                       '--upstream-source', str(ROOT / '.research/upstream/qlie-unpack'),
                       '--archive', f'GameData/{archive}', '--member', member, '--output', str(staging)]
            if large_movie:
                command.append('--large-movie')
            result = subprocess.run(command, capture_output=True, check=True, timeout=120)
            report = json.loads(result.stdout)
            entries = report['entries']
            if report['status'] != 'verified' or len(entries) != 1 or entries[0].get('sha256') != expected:
                raise ProbeError('resource_archive_receipt_mismatch')
            payload = read_bounded(staging / safe_member_name(entries[0]['copy_path']), limit)
        if hashlib.sha256(payload).hexdigest() != expected:
            raise ProbeError('resource_payload_digest_mismatch')
        copy_exclusive(assets, relative, payload)
    else:
        if hashlib.sha256(payload).hexdigest() != expected:
            raise ProbeError('resource_cache_digest_mismatch')
    return reference


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('key', help='SHA-256 of the logical path key or pinned physical path')
    parser.add_argument('pinned_digest', nargs='?', help='Required content digest for a pinned physical path')
    args = parser.parse_args()
    if any(not re.fullmatch(r'[a-f0-9]{64}', value) for value in (args.key, args.pinned_digest) if value is not None):
        parser.error('invalid resource digest')
    try:
        replay, game, assets = (absolute(os.environ[name]) for name in
                                ('MANGEKYOU_REPLAY_DIR', 'MANGEKYOU_GAME_DIR', 'MANGEKYOU_ASSETS_DIR'))
        receipt = supply(args.key, replay, game, assets, args.pinned_digest)
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as exc:
        parser.exit(1, f'{exc}\n')
    print(json.dumps(receipt, ensure_ascii=False))


if __name__ == '__main__':
    main()
