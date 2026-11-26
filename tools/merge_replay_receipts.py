#!/usr/bin/env python3
"""Merge local, digest-pinned media receipts into a new private replay directory."""

import argparse
import hashlib
import json
import re
import subprocess
import sys
import tempfile
import time
from itertools import chain
from pathlib import Path

from image_recipe import MAX_IMAGE_RECIPE_BYTES, append_image_recipe
from mangekyou_p0 import ROOT, ProbeError, absolute, collision_key, read_bounded, safe_member_name, write_json

LIMIT = 32 * 1024 * 1024
RECIPE_LIMIT = MAX_IMAGE_RECIPE_BYTES
FIELDS = ("image_resources", "audio_resources", "wave_resources")
MEDIA_SUFFIXES = {".png", ".jpg", ".jpeg", ".bmp", ".ogg", ".ogv", ".wav", ".b"}
ASCII_FOLD = str.maketrans("ABCDEFGHIJKLMNOPQRSTUVWXYZ", "abcdefghijklmnopqrstuvwxyz")
SAVE_CLOCK_FIELDS = ("motion_layer_flags", "motion_clock_timelines")


def key(path):
    return safe_member_name(path).translate(ASCII_FOLD)


def load_replay(directory):
    summary = json.loads(read_bounded(directory / "summary.json", LIMIT))
    catalog = read_bounded(directory / "combined-catalog.json", LIMIT)
    if hashlib.sha256(catalog).hexdigest() != summary["corpus_report_sha256"]:
        raise ProbeError("replay_catalog_identity_mismatch")
    if any(not isinstance(summary.get(field), list) for field in FIELDS):
        raise ProbeError("replay_requires_structured_receipts")
    return summary, json.loads(catalog)


def recipe_groups(directory):
    groups = {}
    for entry in json.loads(read_bounded(directory / "image-recipe.json", RECIPE_LIMIT)):
        digest = entry["container_sha256"]
        if not re.fullmatch(r"[a-f0-9]{64}", digest):
            raise ProbeError("invalid_image_recipe_digest")
        groups.setdefault(digest, []).append(entry)
    return groups


def scoped_child_recipes(parent_digest, parent_rows, donor_groups):
    # The audit preserves each nested raster twice: once in the original
    # container's coordinates and once relative to its scoped child.
    parent_members = {(row["offset"], row["length"], row["sha256"], row["format"]) for row in parent_rows}
    result = {}
    pending = [(parent_digest, 0, None, slot, 1) for row in parent_rows
               for slot in row.get("direct_nested_motion_slots", {}).values()]
    visits = 0
    while pending:
        enclosing, base_offset, enclosing_length, slot, depth = pending.pop()
        visits += 1
        offset, length, digest = slot["offset"], slot["length"], slot["sha256"]
        if (visits > 128 or depth > 4 or slot["container_sha256"] != enclosing
                or not isinstance(offset, int) or not isinstance(length, int) or offset < 0 or length <= 0
                or enclosing_length is not None and offset + length > enclosing_length
                or not re.fullmatch(r"[a-f0-9]{64}", digest)):
            raise ProbeError("refresh_recipe_child_bounds")
        absolute_offset = base_offset + offset
        if group := donor_groups.get(digest):
            for row in group:
                start, size = row["offset"], row["length"]
                if (not 0 <= start < start + size <= length
                        or (absolute_offset + start, size, row["sha256"], row["format"]) not in parent_members):
                    raise ProbeError(f"refresh_recipe_child_member_identity: {digest}")
            result[digest] = group
        pending.extend((digest, absolute_offset, length, child, depth + 1)
                       for child in slot.get("nested_slots", {}).values())
    return result


def add_script_selections(summary, catalog, requested):
    if not requested:
        return 0
    by_source = {entry["source_file"]: entry for entry in catalog["items"]}
    if len(by_source) != len(catalog["items"]):
        raise ProbeError("duplicate_catalog_source")
    selections = summary["selected_sources"]
    selected = {key(by_source[row["source_file"]]["logical_path"]): row for row in selections}
    if len(selected) != len(selections):
        raise ProbeError("duplicate_script_selection")
    added = 0
    for source, digest in requested:
        source = safe_member_name(source)
        entry = by_source.get(source)
        if (Path(source).suffix.lower() != ".s" or not re.fullmatch(r"[a-f0-9]{64}", digest)
                or entry is None or entry["sha256"] != digest):
            raise ProbeError(f"script_selection_catalog_identity: {source}")
        logical = key(entry["logical_path"])
        choice = {"source_file": source, "sha256": digest}
        previous = selected.get(logical)
        if previous is not None:
            if previous["source_file"] != source or previous["sha256"] != digest:
                raise ProbeError(f"script_selection_conflict: {logical}")
            continue
        selected[logical] = choice
        selections.append(choice)
        added += 1
    return added


def donor_profile(base, donor):
    base_summary, _ = load_replay(base)
    donor_summary, _ = load_replay(donor)
    if base_summary["corpus_report_sha256"] != donor_summary["corpus_report_sha256"]:
        raise ProbeError("donor_profile_catalog_mismatch")
    base_recipes = recipe_groups(base)
    donor_recipes = recipe_groups(donor)
    if base_recipes.keys() != donor_recipes.keys():
        raise ProbeError("donor_profile_recipe_set_mismatch")
    refresh = [digest for digest, group in donor_recipes.items() if base_recipes[digest] != group]
    base_choices = {row["source_file"]: row["sha256"] for row in base_summary["selected_sources"]}
    selections = [(row["source_file"], row["sha256"]) for row in donor_summary["selected_sources"]
                  if base_choices.get(row["source_file"]) != row["sha256"]]
    return refresh, selections


def audit_save_clocks(recipes, catalog, assets, sources, copy_paths=None):
    by_source = {entry["source_file"]: entry["sha256"] for entry in catalog["items"]}
    refreshed = 0
    deadline = time.monotonic() + 60
    for source in dict.fromkeys(sources):
        source = safe_member_name(source)
        digest = by_source.get(source)
        if Path(source).suffix.lower() != ".b" or digest not in recipes:
            raise ProbeError(f"save_clock_container_not_in_replay: {source}")
        path = assets / (copy_paths[source] if copy_paths is not None else source)
        data = read_bounded(path, 32 * 1024 * 1024)
        if hashlib.sha256(data).hexdigest() != digest:
            raise ProbeError(f"save_clock_container_digest_mismatch: {source}")
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise ProbeError(f"save_clock_audit_time_limit: {source}")
        try:
            report = subprocess.run(
                [sys.executable, str(ROOT / "tools/abmp_probe.py"), "--input", str(path),
                 "--private-extended-values"],
                capture_output=True, check=True, timeout=min(25, remaining),
            )
        except (subprocess.SubprocessError, OSError) as exc:
            raise ProbeError(f"save_clock_container_audit_failed: {source}") from exc
        audit = json.loads(report.stdout)
        if audit["status"] != "verified":
            raise ProbeError(f"save_clock_container_audit_unsupported: {source}")
        generated = []
        append_image_recipe(generated, data, audit)
        current = recipes[digest]
        updated = False
        for field in SAVE_CLOCK_FIELDS:
            value = next((row[field] for row in generated
                          if row["container_sha256"] == digest and field in row), None)
            if value is None:
                raise ProbeError(f"save_clock_field_unavailable: {source} {field}")
            value = json.loads(json.dumps(value))
            existing = [row[field] for row in current if field in row]
            if any(prior != value for prior in existing):
                raise ProbeError(f"save_clock_field_conflict: {source} {field}")
            if not existing:
                current[0][field] = value
                updated = True
        refreshed += int(updated)
    return refreshed


def stage_save_clock_sources(game, assets, catalog, sources):
    by_source = {entry["source_file"]: entry["sha256"] for entry in catalog["items"]}
    groups = {}
    for source in dict.fromkeys(sources):
        source = safe_member_name(source)
        parts = source.split("/", 1)
        if len(parts) != 2 or not re.fullmatch(r"data[0-9]+\.pack", parts[0]) or Path(source).suffix.lower() != ".b":
            raise ProbeError(f"save_clock_archive_source_invalid: {source}")
        if source not in by_source:
            raise ProbeError(f"save_clock_container_not_in_replay: {source}")
        archive, member = parts
        groups.setdefault(archive, []).append((member, by_source[source]))
    deadline = time.monotonic() + 60
    copy_paths = {}
    for archive, entries in groups.items():
        command = [
            sys.executable, str(ROOT / "tools/sample_resources.py"), "--game-dir", str(game),
            "--upstream-source", str(ROOT / ".research/upstream/qlie-unpack"),
            "--output", str(assets), "--archive", f"GameData/{archive}",
        ]
        for member, _ in entries:
            command.extend(("--member", member))
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise ProbeError("save_clock_archive_time_limit")
        try:
            result = subprocess.run(command, capture_output=True, check=True, timeout=min(25, remaining))
        except (subprocess.SubprocessError, OSError) as exc:
            raise ProbeError(f"save_clock_archive_read_failed: {archive}") from exc
        report = json.loads(result.stdout)
        received = {collision_key(row["name"]): row for row in report["entries"] if row["status"] == "verified"}
        if report["status"] != "verified" or len(received) != len(entries):
            raise ProbeError(f"save_clock_archive_receipt_mismatch: {archive}")
        for member, digest in entries:
            row = received.get(collision_key(member))
            if row is None or row["sha256"] != digest:
                raise ProbeError(f"save_clock_archive_receipt_mismatch: {archive}/{member}")
            copy_paths[f"{archive}/{member}"] = safe_member_name(row["copy_path"])
    return len(groups), copy_paths


def merge(base, donors, output, refresh_digests=(), *, recipe_only=False, script_selections=(),
          assets=None, game=None, clock_sources=()):
    if (ROOT / "private" not in output.parents or output.exists() or output.is_symlink()
            or any(parent.is_symlink() for parent in output.parents)):
        raise ProbeError("replay_output_must_be_new_private_directory")
    if any(output == directory or directory in output.parents for directory in (base, *donors)):
        raise ProbeError("replay_output_overlaps_input")
    summary, catalog = load_replay(base)
    sources = () if recipe_only else chain((summary,), (load_replay(directory)[0] for directory in donors))
    indexed = {key(name) for name in catalog.get("indexedResourceNames", [])}
    by_logical = {}
    for entry in catalog["items"]:
        by_logical.setdefault(key(entry["logical_path"]), []).append(entry)
    merged = {field: [] for field in FIELDS}
    added = dict.fromkeys(FIELDS, 0)
    seen = {}
    for source_index, source in enumerate(sources):
        for field in FIELDS:
            for entry in source[field]:
                logical = key(entry["logical_path"])
                physical = safe_member_name(entry["source_file"])
                if Path(physical).suffix.lower() not in MEDIA_SUFFIXES:
                    raise ProbeError("invalid_resource_receipt_format")
                if not re.fullmatch(r"[a-f0-9]{64}", entry["sha256"]):
                    raise ProbeError("invalid_resource_receipt_digest")
                if logical in seen:
                    if entry != seen[logical]:
                        raise ProbeError(f"resource_receipt_conflict: {entry['logical_path']}")
                    continue
                if logical in by_logical:
                    if entry not in by_logical[logical]:
                        raise ProbeError(f"resource_catalog_conflict: {entry['logical_path']}")
                elif logical not in indexed:
                    raise ProbeError(f"resource_not_indexed: {entry['logical_path']}")
                seen[logical] = entry
                merged[field].append(entry)
                if source_index:
                    added[field] += 1
                if len(seen) > 50_000:
                    raise ProbeError("replay_receipt_count_limit")
    recipes = recipe_groups(base)
    base_digests = set(recipes)
    refresh_digests = set(refresh_digests)
    if not refresh_digests <= base_digests:
        raise ProbeError("refresh_recipe_not_in_base")
    refreshed = {}
    identity_fields = ("offset", "length", "sha256", "format")
    admitted_digests = {entry["sha256"] for entry in seen.values()}
    admitted_digests.update(entry["sha256"] for entry in catalog["items"])
    if recipe_only:
        admitted_digests.update(entry["sha256"] for field in FIELDS for entry in summary[field])
    retained = set()
    scoped_children = {}
    for directory in donors:
        donor_groups = recipe_groups(directory)
        for digest, group in donor_groups.items():
            if digest not in admitted_digests or (recipe_only and digest not in refresh_digests):
                continue
            if digest in refresh_digests:
                original = [tuple(entry.get(field) for field in identity_fields) for entry in recipes[digest]]
                replacement = [tuple(entry.get(field) for field in identity_fields) for entry in group]
                # Old receipts may omit slot metadata. A refresh can add it,
                # while existing slot assignments remain pinned.
                slots_match = all(
                    old.get("image_slot") is None or old.get("image_slot") == new.get("image_slot")
                    for old, new in zip(recipes[digest], group)
                )
                if original != replacement or not slots_match:
                    raise ProbeError(f"refresh_recipe_member_identity: {digest}")
                if digest in refreshed and refreshed[digest] != group:
                    raise ProbeError(f"image_recipe_conflict: {digest}")
                refreshed[digest] = group
                for child_digest, child in scoped_child_recipes(digest, group, donor_groups).items():
                    previous = scoped_children.get(child_digest, recipes.get(child_digest))
                    if previous is not None and previous != child:
                        raise ProbeError(f"image_recipe_conflict: {child_digest}")
                    scoped_children[child_digest] = child
                continue
            if digest in base_digests:
                if recipes[digest] != group:
                    retained.add(digest)
                continue
            if digest in recipes and recipes[digest] != group:
                raise ProbeError(f"image_recipe_conflict: {digest}")
            recipes[digest] = group
    if refresh_digests != refreshed.keys():
        raise ProbeError("refresh_recipe_missing_from_donors")
    recipes.update(refreshed)
    for digest, child in scoped_children.items():
        if digest in recipes and recipes[digest] != child:
            raise ProbeError(f"image_recipe_conflict: {digest}")
        recipes[digest] = child
    if clock_sources:
        input_directory = game if game is not None else assets
        if input_directory is None or output == input_directory or input_directory in output.parents:
            raise ProbeError("save_clock_output_overlaps_input")
        if game is None:
            added["audited_save_clock_containers"] = audit_save_clocks(recipes, catalog, assets, clock_sources)
        else:
            with tempfile.TemporaryDirectory(prefix="save-clock-input-", dir=ROOT / "private") as temporary:
                staged = Path(temporary)
                archive_count, copy_paths = stage_save_clock_sources(game, staged, catalog, clock_sources)
                added["read_save_clock_archives"] = archive_count
                added["audited_save_clock_containers"] = audit_save_clocks(
                    recipes, catalog, staged, clock_sources, copy_paths)
    recipe = list(chain.from_iterable(recipes.values()))
    # The runtime caps recipe bytes, not member count. Compact JSON leaves
    # space for verified timelines without changing the parsed recipe.
    recipe_indent = None
    if len(json.dumps(recipe, indent=recipe_indent, ensure_ascii=False).encode("utf-8")) + 1 > RECIPE_LIMIT:
        raise ProbeError("replay_image_recipe_size_limit")
    added["image_recipe_containers"] = len(recipes) - len(base_digests)
    if script_selections:
        added["script_selections"] = add_script_selections(summary, catalog, script_selections)
    write_json(output / "combined-catalog.json", catalog)
    if not recipe_only:
        summary.update(merged)
    summary["corpus_report_sha256"] = hashlib.sha256(
        read_bounded(output / "combined-catalog.json", LIMIT)
    ).hexdigest()
    write_json(output / "image-recipe.json", recipe, indent=recipe_indent)
    write_json(output / "summary.json", summary)
    return {"added": added, "retained_base_recipe_containers": len(retained), "refreshed_recipe_containers": len(refreshed)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", type=Path, required=True)
    parser.add_argument("--donor", type=Path, action="append", default=[])
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--refresh-recipe", action="append", default=[], metavar="SHA256",
                        help="Replace this base recipe using a donor with identical member ranges and digests")
    parser.add_argument("--recipe-only", action="store_true", help="Refresh selected recipes without merging donor resource receipts")
    parser.add_argument("--select-script", action="append", nargs=2, default=[], metavar=("SOURCE", "SHA256"),
                        help="Pin a script from the base catalog without overriding existing choices")
    parser.add_argument("--use-donor-profile", action="store_true",
                        help="Apply recipe differences and missing script choices from one same-catalog donor")
    audit_input = parser.add_mutually_exclusive_group()
    audit_input.add_argument("--assets-dir", type=Path, help="Local resource copies for direct save clock audits")
    audit_input.add_argument("--game-dir", type=Path, help="Read explicitly listed audit containers from local game archives")
    parser.add_argument("--audit-save-clock", action="append", default=[], metavar="SOURCE",
                        help="Recover missing save clock fields for this catalog container")
    args = parser.parse_args()
    if len(args.donor) > 32:
        parser.error("at most 32 donor replays are supported")
    if args.use_donor_profile and (len(args.donor) != 1 or args.refresh_recipe or args.select_script):
        parser.error("--use-donor-profile requires one donor and no explicit refresh or script selection")
    if args.recipe_only and not (args.use_donor_profile or args.refresh_recipe or args.select_script or args.audit_save_clock):
        parser.error("--recipe-only requires a recipe refresh, script selection, or save clock audit")
    if bool(args.assets_dir or args.game_dir) != bool(args.audit_save_clock) or len(args.audit_save_clock) > 16:
        parser.error("--assets-dir or --game-dir requires 1–16 --audit-save-clock sources")
    if not (args.donor or args.audit_save_clock or args.select_script):
        parser.error("supply a donor, script selection, or save clock audit")
    try:
        base = absolute(args.base)
        donors = [absolute(path) for path in args.donor]
        refresh, selections = (donor_profile(base, donors[0]) if args.use_donor_profile
                               else (args.refresh_recipe, args.select_script))
        if len(selections) > 128:
            raise ProbeError("script_selection_count_limit")
        result = merge(base, donors, absolute(args.output), refresh,
                       recipe_only=args.recipe_only or args.use_donor_profile, script_selections=selections,
                       assets=absolute(args.assets_dir) if args.assets_dir else None,
                       game=absolute(args.game_dir) if args.game_dir else None,
                       clock_sources=args.audit_save_clock)
    except (OSError, ValueError, KeyError, TypeError) as exc:
        parser.exit(1, f"{exc}\n")
    print(json.dumps(result))


if __name__ == "__main__":
    main()
