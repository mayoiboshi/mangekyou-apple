import hashlib
import base64
import unittest

from tools.image_recipe import append_image_recipe


class ImageRecipeTests(unittest.TestCase):
    def test_partial_abmp_adds_only_individually_verified_direct_rasters(self):
        png = base64.b64decode(
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/"
            "lXcAAAAASUVORK5CYII=")
        content = b"abmp12" + bytes(10) + png + b"unsupported-tail"
        root_sha = hashlib.sha256(content).hexdigest()
        offset = 16
        raster_sha = hashlib.sha256(png).hexdigest()
        audit = {
            "status": "unsupported",
            "signature": "abmp12",
            "container_sha256": root_sha,
            "errors": [{"category": "FormatError"}],
            "members": [
                {
                    "name": "known.png", "format": "PNG", "width": 1, "height": 1,
                    "content_decode_status": "verified",
                    "raw_bytes_reference": {
                        "container_sha256": root_sha, "offset": offset, "length": len(png),
                        "sha256": raster_sha,
                    },
                },
                {"name": "unknown.bin", "format": "Unknown", "content_decode_status": "unsupported"},
            ],
        }
        recipes = []
        result = append_image_recipe(recipes, content, audit)
        self.assertEqual(result["status"], "inferred")
        self.assertEqual(result["included_verified_direct_rasters"], 1)
        self.assertEqual(result["omitted_members"], 1)
        self.assertEqual(recipes, [{
            "container_sha256": root_sha, "offset": offset, "length": len(png),
            "sha256": raster_sha, "format": "PNG", "name": "known.png", "width": 1, "height": 1,
        }])

    def test_motion_metadata_without_motion_names_preserves_flags_and_clock_inputs(self):
        content = b"synthetic-raster"
        content_sha = hashlib.sha256(content).hexdigest()
        audit = {
            "status": "verified",
            "container_sha256": content_sha,
            "members": [
                {
                    "name": "data_000.bin",
                    "compressed": True,
                    "raw_bytes_reference": {
                        "container_sha256": content_sha,
                        "offset": 0,
                        "length": len(content),
                        "sha256": content_sha,
                    },
                    "motion_layer_layout_candidates": [
                        {
                            "motion_index": 0,
                            "layers": [
                                {
                                    "raw_layer_flag": 1,
                                    "key_time_values": [0],
                                    "key_image_fields": [
                                        {
                                            "type": 0,
                                            "offset": 0,
                                            "numbers": [0, 0],
                                            "time_control_inputs": [0, 0, 0, 0],
                                        }
                                    ],
                                }
                            ],
                        }
                    ],
                },
                {
                    "name": "frame.png",
                    "format": "PNG",
                    "content_decode_status": "verified",
                    "raw_bytes_reference": {
                        "container_sha256": content_sha,
                        "offset": 0,
                        "length": len(content),
                        "sha256": content_sha,
                    },
                },
            ],
        }

        recipes = []
        append_image_recipe(recipes, content, audit)

        self.assertEqual(len(recipes), 1)
        self.assertEqual(recipes[0]["motion_layer_flags"], {0: [1]})
        self.assertEqual(recipes[0]["motion_clock_timelines"][0][0][0]["time_control_inputs"],
                         [0, 0, 0, 0])


if __name__ == "__main__":
    unittest.main()
