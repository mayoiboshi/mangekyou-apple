import hashlib
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tools"))
from advance_cli import (direct_memory_route_allowed, parse_bounded_pointer_sample,
    effective_stop_callback_dispatch, muted_audio_observer_allowed, redact_summary_diagnostics,
    validate_post_menu_story_choice_scope,
    validate_replay_receipts_catalog)
from mangekyou_p0 import ProbeError


class SummaryPrivacyTests(unittest.TestCase):
    def test_public_stop_reasons_keep_only_codes(self):
        report = {"stop_reason": "script_error: private script text"}
        attempts = [
            {"stop_reason": "failure at a local path"},
            {"stop_reason": "unsupported_command"},
            {"stop_reason": None},
        ]
        report["attempts"] = attempts
        attempts[0]["replay_budget"] = {"samples": [{"issue": "local path details"}]}
        published = redact_summary_diagnostics(report)
        self.assertEqual(published["stop_reason"], "script_error")
        self.assertEqual([attempt["stop_reason"] for attempt in published["attempts"]],
                         ["runtime_error", "unsupported_command", None])
        self.assertEqual(published["attempts"][0]["replay_budget"]["samples"][0]["issue"],
                         "runtime_error")
        self.assertEqual(attempts[0]["replay_budget"]["samples"][0]["issue"], "local path details")


class ReplayReceiptBindingTests(unittest.TestCase):
    def test_replay_receipts_require_exact_loaded_catalog(self):
        catalog = b'{"items":[],"indexedResourceNames":null}\n'
        original = {
            "corpus_report_sha256": hashlib.sha256(catalog).hexdigest(),
            "source_cohort": "data8",
            "image_resources": [{"source_file": "data8.pack/image.png", "sha256": "1" * 64}],
        }

        self.assertIsNone(validate_replay_receipts_catalog(original, catalog))

    def test_replay_receipt_binding_rejects_invalid_inputs(self):
        with self.assertRaises(ProbeError):
            validate_replay_receipts_catalog([], b"catalog")
        with self.assertRaises(ProbeError):
            validate_replay_receipts_catalog({}, bytearray(b"catalog"))
        with self.assertRaises(ProbeError):
            validate_replay_receipts_catalog({"corpus_report_sha256": "0" * 64}, b"catalog")

    def test_title_menu_target_enables_stop_callback_dispatch(self):
        self.assertFalse(effective_stop_callback_dispatch(False, None))
        self.assertTrue(effective_stop_callback_dispatch(True, None))
        for target in ("album", "memory", "sound", "config"):
            with self.subTest(target=target):
                self.assertTrue(effective_stop_callback_dispatch(False, target))

    def test_muted_audio_observer_is_scoped_to_private_sound_route(self):
        common = dict(enabled=True, verify_route_return=True,
                      title_menu_target="sound", headless_movie_tools=Path("/tools"),
                      publish_summary=False)
        self.assertTrue(muted_audio_observer_allowed(**common))
        self.assertTrue(muted_audio_observer_allowed(**(common | {"enabled": False})))
        for change in (
            {"verify_route_return": False},
            {"title_menu_target": "album"},
            {"headless_movie_tools": None},
            {"publish_summary": True},
        ):
            with self.subTest(change=change):
                self.assertFalse(muted_audio_observer_allowed(**(common | change)))

    def test_post_menu_choices_are_limited_to_memory_route_followups(self):
        self.assertIsNone(validate_post_menu_story_choice_scope(
            [0], verify_route_return=True, title_menu_target="memory",
            subsequent_buttons=["PageButton:1"], publish_summary=False))
        for options in (
            dict(verify_route_return=False, title_menu_target="memory", subsequent_buttons=["ThumButton:0"], publish_summary=False),
            dict(verify_route_return=True, title_menu_target="album", subsequent_buttons=["ThumButton:0"], publish_summary=False),
            dict(verify_route_return=True, title_menu_target="memory", subsequent_buttons=[], publish_summary=False),
            dict(verify_route_return=True, title_menu_target="memory", subsequent_buttons=["ThumButton:0"], publish_summary=True),
        ):
            with self.subTest(options=options), self.assertRaises(ProbeError):
                validate_post_menu_story_choice_scope([0], **options)
        with self.assertRaises(ProbeError):
            validate_post_menu_story_choice_scope([6], verify_route_return=True,
                title_menu_target="memory", subsequent_buttons=["ThumButton:0"], publish_summary=False)


class PointerSampleTests(unittest.TestCase):
    def test_initial_pointer_sample_is_explicit_and_bounded(self):
        self.assertIsNone(parse_bounded_pointer_sample(None))
        self.assertEqual(parse_bounded_pointer_sample("0,720"), (0, 720))
        self.assertEqual(parse_bounded_pointer_sample("-32768,32767"), (-32768, 32767))

    def test_initial_pointer_sample_rejects_malformed_or_out_of_range_values(self):
        for value in ("1", "1,2,3", "x,2", "32768,0", "0,-32769"):
            with self.subTest(value=value), self.assertRaises(ProbeError):
                parse_bounded_pointer_sample(value)


class DirectMemoryRouteTests(unittest.TestCase):
    def test_direct_memory_route_requires_startup_and_readonly_mac_profile(self):
        arguments = dict(
            target="memory", verify_route_return=False, verify_story_route=False,
            script="data0.pack/startup.s", replay_dir=Path("private/replay"),
            save_dir=Path("private/mac-save"), game_dir=Path("/readonly/game"),
            system_file="SystemData.dat", system_exe="美少女万華鏡４.exe",
            dispatch_stop_callback=True, pointer="150,180", publish_summary=False,
        )
        self.assertTrue(direct_memory_route_allowed(**arguments))
        for change in (
            {"script": "data8.pack/script/memorymode/main.s"},
            {"replay_dir": None},
            {"save_dir": None},
            {"system_file": None},
            {"system_exe": None},
            {"verify_story_route": True},
            {"dispatch_stop_callback": False},
            {"pointer": None},
            {"publish_summary": True},
        ):
            with self.subTest(change=change):
                self.assertFalse(direct_memory_route_allowed(**(arguments | change)))


if __name__ == "__main__":
    unittest.main()
