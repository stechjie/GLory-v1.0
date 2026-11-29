"""Exercise the LAN publisher against real Git objects and a separate Drive cache."""
import hashlib
import json
import subprocess
import tempfile
import unittest
from pathlib import Path

from glory_lan import publish


class LanPublishTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name).resolve()
        self.repo = root / "project"
        self.cache = root / "res/assets"
        self.state = root / ".glory-sync"
        self.current = self.state / "lan-public/current/assets"
        self.repo.mkdir()
        self.cache.mkdir(parents=True)
        self.state.mkdir()
        self.git("init", "-q")
        self.git("config", "user.name", "LAN test")
        self.git("config", "user.email", "test@example.invalid")
        self.git("config", "core.hooksPath", "/dev/null")
        self.git("config", "commit.gpgSign", "false")

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.repo), *args], text=True).strip()

    def commit_assets(self):
        self.git("add", "-A", "--", "assets")
        self.git("commit", "-qm", "Update test assets")
        return self.git("rev-parse", "HEAD")

    @staticmethod
    def write(root, name, data):
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
        return path

    def record_drive_sync(self, paths, state=None):
        state = state or self.state
        files = {}
        inventory = {}
        for name in paths:
            data = (self.cache / name).read_bytes()
            key = f"assets/{name}"
            record = {"id": f"drive-{key}", "size": len(data), "version": [1, 2]}
            inventory[key] = record
            digest = hashlib.sha256(data).hexdigest()
            files[key] = dict(record, sha256=digest, applied=True, last_synced_sha256=digest)
        run_id = "20261129-000000-000001"
        for filename, content in {
            "state.json": dict(folder_id="test-folder", files=files, last_run_id=run_id),
            "remote-inventory.json": dict(folder_id="test-folder", scope="resources",
                                          scanned_at=run_id, files=inventory),
            "last-run.json": dict(status="success", scope="resources", started_at=run_id, errors=[]),
        }.items():
            (state / filename).write_text(json.dumps(content), encoding="utf-8")

    def test_tracked_bytes_come_from_commit_and_untracked_bytes_from_drive(self):
        name = "ui/头像.png"
        local = self.write(self.repo / "assets", name, b"main art")
        revision = self.commit_assets()
        local.write_bytes(b"uncommitted art")
        self.write(self.cache, name, b"old art")
        self.write(self.cache, "audio/music.ogg", b"Drive music")
        self.write(self.cache, "audio/.DS_Store", b"Finder settings")
        self.write(self.cache, "leftover.png", b"removed from Drive")
        self.record_drive_sync([name, "audio/music.ogg", "audio/.DS_Store"])

        publish(self.repo, self.cache, self.state, revision)

        self.assertEqual((self.current / name).read_bytes(), b"main art")
        self.assertEqual((self.current / "audio/music.ogg").read_bytes(), b"Drive music")
        self.assertFalse((self.current / "audio/.DS_Store").exists())
        self.assertFalse((self.current / "leftover.png").exists())
        self.assertEqual(local.read_bytes(), b"uncommitted art")
        self.assertEqual((self.cache / name).read_bytes(), b"old art")

    def test_new_commit_updates_publication_and_drops_old_tracked_paths(self):
        assets = self.repo / "assets"
        self.write(assets, "hero.png", b"first")
        obsolete = self.write(assets, "retired.png", b"retired")
        self.write(self.cache, "retired.png", b"stale Drive copy")
        self.write(self.cache, "drive-only.png", b"keep")
        drive_paths = ["retired.png", "drive-only.png"]
        self.record_drive_sync(drive_paths)
        publish(self.repo, self.cache, self.state, self.commit_assets())
        self.assertEqual((self.current / "retired.png").read_bytes(), b"retired")

        obsolete.unlink()
        self.write(assets, "hero.png", b"updated")
        self.write(assets, "new.png", b"new")
        revision = self.commit_assets()
        publish(self.repo, self.cache, self.state, revision)

        self.assertEqual((self.current / "hero.png").read_bytes(), b"updated")
        self.assertEqual((self.current / "new.png").read_bytes(), b"new")
        self.assertEqual((self.current / "drive-only.png").read_bytes(), b"keep")
        self.assertFalse((self.current / "retired.png").exists())
        # First-time publication on a second host must honor deletions as well.
        fresh = self.state.parent / "fresh-state"
        fresh.mkdir()
        self.record_drive_sync(drive_paths, fresh)
        publish(self.repo, self.cache, fresh, revision)
        self.assertFalse((fresh / "lan-public/current/assets/retired.png").exists())

    def test_failed_publish_leaves_previous_publication_available(self):
        assets = self.repo / "assets"
        self.write(assets, "hero.png", b"published")
        self.write(self.cache, "audio/music.ogg", b"music")
        self.record_drive_sync(["audio/music.ogg"])
        publish(self.repo, self.cache, self.state, self.commit_assets())
        self.write(assets, "hero.png", b"next")
        revision = self.commit_assets()
        outside = self.write(self.repo.parent, "private.txt", b"private")
        (self.cache / "alias.png").symlink_to(outside)
        self.record_drive_sync(["audio/music.ogg", "alias.png"])

        with self.assertRaises((OSError, ValueError, RuntimeError, subprocess.CalledProcessError)):
            publish(self.repo, self.cache, self.state, revision)

        self.assertEqual((self.current / "hero.png").read_bytes(), b"published")
        self.assertFalse((self.current / "alias.png").exists())

    def test_cache_change_after_verified_drive_sync_does_not_replace_last_good_release(self):
        self.write(self.repo / "assets", "hero.png", b"hero")
        revision = self.commit_assets()
        music = self.write(self.cache, "music.ogg", b"catalogued version")
        self.record_drive_sync(["music.ogg"])
        publish(self.repo, self.cache, self.state, revision)
        music.write_bytes(b"edited in place")

        with self.assertRaises((OSError, ValueError, RuntimeError)):
            publish(self.repo, self.cache, self.state, revision)
        self.assertEqual((self.current / "music.ogg").read_bytes(), b"catalogued version")

    def test_drive_conflict_uses_verified_download_and_preserves_local_edits(self):
        self.write(self.repo / "assets", "hero.png", b"hero")
        revision = self.commit_assets()
        name = "audio/sfx/battle/drop.wav.import"
        local = self.write(self.cache, name, b"remote import")
        self.record_drive_sync([name])
        snapshot = self.state / "state.json"
        state = json.loads(snapshot.read_bytes())
        key = "assets/" + name
        copy = self.write(self.state / "conflicts" / state["last_run_id"], key, b"remote import")
        state["files"][key].update(applied=False, sync_status="local_preserved",
                                   local_preserved={"cloud_copy": str(copy)})
        snapshot.write_text(json.dumps(state), encoding="utf-8")
        local.write_bytes(b"local edit")

        publish(self.repo, self.cache, self.state, revision)

        self.assertEqual((self.current / name).read_bytes(), b"remote import")
        self.assertEqual(local.read_bytes(), b"local edit")

    def test_new_shared_drive_art_persists_and_historical_reupload_is_rejected(self):
        name = "ui/hero.png"
        tracked = self.write(self.repo / "assets", name, b"old art")
        self.commit_assets()
        tracked.write_bytes(b"current art")
        revision = self.commit_assets()
        drive = self.write(self.cache, name, b"current art")
        self.record_drive_sync([name])
        publish(self.repo, self.cache, self.state, revision)

        drive.write_bytes(b"new artist upload")
        self.record_drive_sync([name])
        publish(self.repo, self.cache, self.state, revision)
        self.assertEqual((self.current / name).read_bytes(), b"new artist upload")
        publish(self.repo, self.cache, self.state, revision)
        self.assertEqual((self.current / name).read_bytes(), b"new artist upload")
        self.write(self.repo / "assets", "unrelated.png", b"other")
        revision = self.commit_assets()
        publish(self.repo, self.cache, self.state, revision)
        self.assertEqual((self.current / name).read_bytes(), b"new artist upload")

        drive.write_bytes(b"old art")
        self.record_drive_sync([name])
        publish(self.repo, self.cache, self.state, revision)
        self.assertEqual((self.current / name).read_bytes(), b"new artist upload")
        publish(self.repo, self.cache, self.state, revision)
        self.assertEqual((self.current / name).read_bytes(), b"new artist upload")

        tracked.write_bytes(b"new artist upload")
        drive.write_bytes(b"new artist upload")
        self.record_drive_sync([name])
        revision = self.commit_assets()
        publish(self.repo, self.cache, self.state, revision)
        self.assertEqual((self.current / name).read_bytes(), b"new artist upload")

        tracked.write_bytes(b"updated in Git")
        drive.write_bytes(b"updated on Drive")
        self.record_drive_sync([name])
        publish(self.repo, self.cache, self.state, self.commit_assets())
        self.assertEqual((self.current / name).read_bytes(), b"updated in Git")


if __name__ == "__main__":
    unittest.main()
