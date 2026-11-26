#!/usr/bin/env python3
"""Verify a retained Mac route log and its materialized resource receipts."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import time
from collections import Counter
from itertools import chain

from mangekyou_p0 import ROOT, ProbeError, absolute, safe_member_name, safe_open
from merge_replay_receipts import FIELDS, load_replay
from sample_resources import LARGE_MOVIE_LIMIT, MEMBER_LIMIT


def reference(row):
    logical = safe_member_name(row['logical_path'])
    physical = safe_member_name(row['source_file'])
    digest = row['sha256']
    if not re.fullmatch(r'[0-9a-f]{64}', digest):
        raise ProbeError('route_receipt_invalid_digest')
    return logical, physical, digest


def verify(log, assets, replay, expected_choices, expected_movies, expected_autosave=None):
    if any(ROOT / 'private' not in path.parents for path in (log, assets, replay)):
        raise ProbeError('route_evidence_must_be_private')
    summary, catalog = load_replay(replay)
    permitted = {reference(row) for row in chain(catalog['items'], *(summary[key] for key in FIELDS))}
    large = summary.get('large_movie_resource')
    large_reference = reference(large) if large is not None else None
    files = {}
    choice_frames = set()
    movies = []
    end_steps = []
    adopted_slots = []
    resolved_choices = []
    latest_frame = None
    gaps = 0
    with os.fdopen(safe_open(log), 'rb') as stream:
        if os.fstat(stream.fileno()).st_size > 96 * 1024**2:
            raise ProbeError('route_log_size_limit')
        for raw in stream:
            if not raw.endswith(b'\n'):
                raise ProbeError('route_log_incomplete_line')
            line = raw.decode('utf-8')
            if line.startswith(('player_stop=', 'player_error=', 'player_load_recovery_cause=')):
                raise ProbeError('route_log_reported_error')
            if line.startswith('supplied_resource='):
                entry = reference(json.loads(line.split('=', 1)[1]))
                if entry not in permitted or (entry[1] in files and files[entry[1]] != entry):
                    raise ProbeError('route_receipt_not_pinned')
                files[entry[1]] = entry
                if len(files) > 50_000:
                    raise ProbeError('route_receipt_count_limit')
            elif line.startswith('player_phase='):
                fields = dict(part.split('=', 1) for part in line.split() if '=' in part)
                latest_frame = (fields['player_phase'], int(fields['steps']), fields['title'])
                if int(fields['choices']):
                    choice_frames.add(latest_frame[1])
                gaps += int(fields['missing_layers']) > 0
            elif match := re.fullmatch(r'player_route_returned_to_title choices=(\d+) steps=(\d+)\n', line):
                if int(match[1]) != expected_choices:
                    raise ProbeError('route_return_choice_count_mismatch')
                end_steps.append(int(match[2]))
            elif match := re.fullmatch(r'player_movie_finished=([0-9a-f]{64}) duration_ms=(\d+)\n', line):
                movies.append(dict(sha256=match[1], duration_ms=int(match[2])))
            elif match := re.fullmatch(r'player_named_autosave_route_adopted=(AutoSaveData[0-4]\.svd)\n', line):
                adopted_slots.append(match[1])
            elif match := re.fullmatch(
                r'player_(?:first_choice_resolved|choices_resolved)=(\d+) steps=\d+ selected_index=(\d+)\n', line
            ):
                resolved_choices.append((int(match[1]), int(match[2])))
    if len(end_steps) != 1 or latest_frame != ('waitingForEvent', end_steps[0], 'true'):
        raise ProbeError('route_return_not_verified')
    if not set(expected_movies) <= {movie['sha256'] for movie in movies}:
        raise ProbeError('route_expected_movie_not_finished')
    if expected_autosave is None:
        if adopted_slots or len(choice_frames) != expected_choices:
            raise ProbeError('route_cold_start_choice_frames_mismatch')
        if not any(entry[1] == 'data0.pack/startup.s' for entry in files.values()):
            raise ProbeError('route_cold_start_receipt_missing')
    else:
        if adopted_slots != [expected_autosave]:
            raise ProbeError('route_autosave_adoption_not_verified')
        if len(resolved_choices) != expected_choices or resolved_choices != list(enumerate(summary['story_choices'], 1)):
            raise ProbeError('route_autosave_choices_not_verified')

    deadline = time.monotonic() + 90
    byte_count = 0
    counts = Counter()
    for name, entry in files.items():
        limit = LARGE_MOVIE_LIMIT if entry == large_reference else MEMBER_LIMIT
        digest = hashlib.sha256()
        with os.fdopen(safe_open(assets / name), 'rb') as stream:
            remaining = os.fstat(stream.fileno()).st_size
            if remaining > limit or byte_count + remaining > 8 * 1024**3:
                raise ProbeError('route_receipt_byte_limit')
            while chunk := stream.read(1024 * 1024):
                remaining -= len(chunk)
                if remaining < 0 or time.monotonic() > deadline:
                    raise ProbeError('route_receipt_read_limit')
                digest.update(chunk)
                byte_count += len(chunk)
        if remaining or digest.hexdigest() != entry[2]:
            raise ProbeError(f'route_receipt_digest_mismatch: {name}')
        counts[Path(name).suffix.lower()] += 1
    return dict(status='verified', scope='Retained Mac route return and supplied resource receipt bytes',
                adopted_autosave=expected_autosave,
                return_steps=end_steps[0], choice_frames=sorted(choice_frames), movies_finished=movies,
                materialized_files=len(files), materialized_bytes=byte_count, materialized_extensions=counts,
                frames_reporting_layer_gaps=gaps)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--log', required=True, type=Path)
    parser.add_argument('--assets-dir', required=True, type=Path)
    parser.add_argument('--replay-dir', required=True, type=Path)
    parser.add_argument('--expect-choices', required=True, type=int, choices=range(65), metavar='COUNT')
    parser.add_argument('--expect-movie', action='append', default=[], metavar='SHA256')
    parser.add_argument('--expect-autosave', choices=[f'AutoSaveData{i}.svd' for i in range(5)])
    args = parser.parse_args()
    try:
        if any(not re.fullmatch(r'[0-9a-f]{64}', digest) for digest in args.expect_movie):
            raise ProbeError('route_expected_movie_digest_invalid')
        result = verify(absolute(args.log), absolute(args.assets_dir), absolute(args.replay_dir),
                        args.expect_choices, args.expect_movie, args.expect_autosave)
    except (OSError, KeyError, ValueError, TypeError) as error:
        parser.exit(1, f'{error}\n')
    print(json.dumps(result, ensure_ascii=False))


if __name__ == '__main__':
    main()
