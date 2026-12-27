import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from culler import actions


class TransferDurabilityTests(unittest.TestCase):
    def test_cross_volume_transfer_fsyncs_destination_before_removing_source(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            src_dir = root / "src"
            dst_dir = root / "dst"
            src_dir.mkdir()
            dst_dir.mkdir()
            src = src_dir / "IMG_9001.JPG"
            payload = b"photo-bytes" * 1024
            src.write_bytes(payload)

            order = []
            real_fsync = os.fsync
            real_remove = os.remove

            def fsync(fd):
                order.append("fsync")
                return real_fsync(fd)

            def remove(path):
                order.append("remove:" + os.path.basename(str(path)))
                return real_remove(path)

            with mock.patch.object(actions, "_same_volume", return_value=False), \
                    mock.patch.object(actions.os, "fsync", side_effect=fsync), \
                    mock.patch.object(actions.os, "remove", side_effect=remove):
                landed = actions.transfer_exact(str(src), str(dst_dir / src.name))

            self.assertEqual(Path(landed).read_bytes(), payload)
            self.assertFalse(src.exists())
            self.assertLess(order.index("fsync"), order.index("remove:" + src.name))

    def test_restore_copy_fsyncs_the_restored_file(self):
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            src_dir = root / "archive"
            dst_dir = root / "card"
            src_dir.mkdir()
            dst_dir.mkdir()
            src = src_dir / "IMG_9002.RAF"
            src.write_bytes(b"raw-bytes")

            with mock.patch.object(actions.os, "fsync") as fsync:
                landed = actions.copy_exact(str(src), str(dst_dir / src.name))

            self.assertEqual(Path(landed).read_bytes(), b"raw-bytes")
            self.assertTrue(src.exists())
            fsync.assert_called_once()


if __name__ == "__main__":
    unittest.main()
