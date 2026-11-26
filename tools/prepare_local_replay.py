#!/usr/bin/env python3
"""Prepare a clean local Mac playback directory from a verified replay."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import time

from image_recipe import MAX_IMAGE_RECIPE_BYTES
from mangekyou_p0 import ROOT, ProbeError, absolute, read_bounded, safe_open, write_json
from merge_replay_receipts import FIELDS, LIMIT, load_replay

PROFILE_ROOT = ROOT / 'private/playback-profiles'
CONFIG = 'GameData/System/config.txt'
GAME_IDENTITY_FILES = (CONFIG, *(f'GameData/data{index}.pack' for index in range(9)))


def game_identity(game):
    deadline = time.monotonic() + 60
    total = 0
    files = {}
    for name in GAME_IDENTITY_FILES:
        with os.fdopen(safe_open(game / name), 'rb') as stream:
            original = os.fstat(stream.fileno())
            if original.st_size > 4 * 1024**3 or total + original.st_size > 8 * 1024**3:
                raise ProbeError('playback_identity_size_limit')
            digest = hashlib.sha256()
            consumed = 0
            while chunk := stream.read(1024 * 1024):
                consumed += len(chunk)
                if consumed > original.st_size or time.monotonic() > deadline:
                    raise ProbeError('playback_identity_read_limit')
                digest.update(chunk)
            current = os.fstat(stream.fileno())
            if consumed != original.st_size or current.st_mtime_ns != original.st_mtime_ns or current.st_size != original.st_size:
                raise ProbeError('playback_identity_file_changed')
            total += consumed
            files[name] = dict(sha256=digest.hexdigest(), size=consumed)
    identity = json.dumps(files, sort_keys=True).encode('utf-8')
    return hashlib.sha256(identity).hexdigest(), identity


def verified_profile(game, source):
    summary, catalog = load_replay(source)
    catalog_bytes = read_bounded(source / 'combined-catalog.json', LIMIT)
    if hashlib.sha256(catalog_bytes).hexdigest() != summary['corpus_report_sha256']:
        raise ProbeError('playback_input_catalog_changed')
    recipe = read_bounded(source / 'image-recipe.json', MAX_IMAGE_RECIPE_BYTES)
    if not isinstance(json.loads(recipe), list):
        raise ProbeError('playback_recipe_invalid')
    config = summary['configuration_source']
    if config['source_file'] != CONFIG:
        raise ProbeError('playback_configuration_reference_invalid')
    if hashlib.sha256(read_bounded(game / config['source_file'], 1024 * 1024)).hexdigest() != config['sha256']:
        raise ProbeError('playback_game_configuration_mismatch')
    if sum(row['source_file'] == 'data0.pack/startup.s' for row in catalog['items']) != 1:
        raise ProbeError('playback_startup_reference_invalid')
    required = ('corpus_report_sha256', 'configuration_source', 'selected_sources', 'story_choices', *FIELDS)
    playback = {field: summary[field] for field in required}
    playback['attempts'] = []
    for field in ('movie_resource', 'large_movie_resource', 'derived_host_selection'):
        if field in summary:
            playback[field] = summary[field]
    manifest = json.dumps(playback, ensure_ascii=False, separators=(',', ':')).encode('utf-8')
    if len(manifest) > LIMIT:
        raise ProbeError('playback_manifest_size_limit')
    return {'combined-catalog.json': catalog_bytes, 'summary.json': manifest, 'image-recipe.json': recipe}


def require_output_location(output, *sources):
    private = ROOT / 'private'
    if private not in output.parents or any(path.is_symlink() for path in (output, *output.parents)):
        raise ProbeError('playback_output_must_be_private')
    if any(output == directory or directory in output.parents or output in directory.parents
           for directory in sources):
        raise ProbeError('playback_output_overlaps_input')


def create_directory(output):
    parent = safe_open(output.parent, directory=True)
    try:
        os.mkdir(output.name, mode=0o700, dir_fd=parent)
    finally:
        os.close(parent)


def write_files(output, files):
    for name, data in files.items():
        with (output / name).open('xb') as stream:
            stream.write(data)


def register(game, source):
    files = verified_profile(game, source)
    key, identity = game_identity(game)
    output = PROFILE_ROOT / key
    require_output_location(output, game, source)
    PROFILE_ROOT.mkdir(mode=0o700, exist_ok=True)
    create_directory(output)
    try:
        write_files(output, {**files, 'game-identity.json': identity})
    except OSError:
        shutil.rmtree(output)
        raise
    return output


def registered_root(fingerprint):
    key, identity = fingerprint
    source = PROFILE_ROOT / key
    try:
        observed = read_bounded(source / 'game-identity.json', 8192)
    except FileNotFoundError as exc:
        raise ProbeError('playback_profile_not_registered') from exc
    if observed != identity:
        raise ProbeError('playback_profile_identity_mismatch')
    return source


def profile_revision(files):
    digests = {name: hashlib.sha256(data).hexdigest() for name, data in files.items()}
    return hashlib.sha256(json.dumps(digests, sort_keys=True).encode('utf-8')).hexdigest()


def update_profile(game, source):
    files = verified_profile(game, source)
    registered = registered_root(game_identity(game))
    revision = profile_revision(files)
    destination = registered / 'revisions' / revision
    if destination != source:
        require_output_location(destination, game, source)
    destination.parent.mkdir(mode=0o700, exist_ok=True)
    try:
        create_directory(destination)
    except FileExistsError:
        if any(read_bounded(destination / name, LIMIT) != data for name, data in files.items()):
            raise ProbeError('playback_profile_revision_conflict')
    else:
        try:
            write_files(destination, files)
        except OSError:
            shutil.rmtree(destination)
            raise
    write_json(registered / 'current.json', {'revision': revision})
    return destination


def registered_profile(fingerprint):
    registered = registered_root(fingerprint)
    try:
        pointer = json.loads(read_bounded(registered / 'current.json', 4096))
    except FileNotFoundError:
        return registered
    revision = pointer['revision']
    if not isinstance(revision, str) or not re.fullmatch(r'[a-f0-9]{64}', revision):
        raise ProbeError('playback_profile_revision_invalid')
    directory = registered / 'revisions' / revision
    files = {name: read_bounded(directory / name, LIMIT)
             for name in ('combined-catalog.json', 'summary.json', 'image-recipe.json')}
    if profile_revision(files) != revision:
        raise ProbeError('playback_profile_revision_changed')
    return directory


def launch_arguments(game, session):
    return ['--assets-dir', str(session / 'assets'), '--replay-dir', str(session / 'replay'),
            '--game-dir', str(game), '--save-dir', str(session / 'saves'),
            '--resource-provider', str(ROOT / 'tools/supply_replay_resource.py')]


def prepare(game, source, output, fingerprint=None):
    require_output_location(output, game, source)
    files = verified_profile(game, source)
    _, identity = fingerprint if fingerprint is not None else game_identity(game)
    create_directory(output)
    try:
        assets, saves, replay = (output / name for name in ('assets', 'saves', 'replay'))
        for directory in (assets, saves, replay):
            directory.mkdir(mode=0o700)
        write_files(replay, files)
        write_files(output, {'game-identity.json': identity})
    except OSError:
        shutil.rmtree(output)
        raise
    return launch_arguments(game, output)


def resume(game, session):
    require_output_location(session, game)
    expected = read_bounded(session / 'game-identity.json', 8192)
    if expected != game_identity(game)[1]:
        raise ProbeError('playback_session_game_identity_mismatch')
    for name in ('assets', 'saves', 'replay'):
        os.close(safe_open(session / name, directory=True))
    verified_profile(game, session / 'replay')
    return launch_arguments(game, session)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--game-dir', type=Path, required=True)
    parser.add_argument('--profile-dir', type=Path, help='Verified local replay, or use a registered profile')
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument('--output', type=Path, help='New directory under the project private directory')
    mode.add_argument('--register-profile', action='store_true', help='Register the specified profile for this exact game archive set')
    mode.add_argument('--update-profile', action='store_true', help='Keep the existing profile and select a new verified local revision')
    mode.add_argument('--resume', type=Path, help='Reopen a previously prepared session with its resource cache and saves')
    parser.add_argument('--player', type=Path, help='Explicit local Mac player executable to launch after preparation')
    parser.add_argument('--ffmpeg', type=Path, help='Optional path to the FFmpeg executable')
    args = parser.parse_args()
    if (args.register_profile or args.update_profile) and (not args.profile_dir or args.player or args.ffmpeg):
        parser.error('profile registration or update requires --profile-dir and does not launch the player')
    if args.resume and args.profile_dir:
        parser.error('--resume uses the session profile')
    try:
        game = absolute(args.game_dir)
        if args.register_profile:
            registered = register(game, absolute(args.profile_dir))
            print(json.dumps(dict(profile_dir=str(registered)), ensure_ascii=False))
            return
        if args.update_profile:
            selected = update_profile(game, absolute(args.profile_dir))
            print(json.dumps(dict(profile_dir=str(selected)), ensure_ascii=False))
            return
        player = absolute(args.player) if args.player else None
        if player and (not player.is_file() or not os.access(player, os.X_OK)):
            raise ProbeError('playback_player_not_executable')
        if args.resume:
            launch = resume(game, absolute(args.resume))
        else:
            fingerprint = None if args.profile_dir else game_identity(game)
            source = absolute(args.profile_dir) if args.profile_dir else registered_profile(fingerprint)
            launch = prepare(game, source, absolute(args.output), fingerprint)
        if args.ffmpeg:
            launch.extend(('--ffmpeg', str(absolute(args.ffmpeg))))
        if player:
            os.execv(player, [str(player), *launch])
    except (OSError, KeyError, ValueError, TypeError) as error:
        parser.exit(1, f'{error}\n')
    print(json.dumps(dict(arguments=launch), ensure_ascii=False))


if __name__ == '__main__':
    main()
