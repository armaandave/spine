"""Migration 0066 gives every stored profile picture a name no picture has had, keeping its bytes."""

import shutil
import tempfile
from importlib import import_module
from pathlib import Path

from django.contrib.auth import get_user_model
from django.db import connection
from django.db.migrations.executor import MigrationExecutor
from django.test import TestCase, override_settings

MIGRATION = "0066_profile_pictures_unique_names"
migration = import_module(f"users.migrations.{MIGRATION}")


class ProfilePictureNamesMigrationTests(TestCase):
    def setUp(self):
        self.media_root = tempfile.mkdtemp()
        self.override = override_settings(MEDIA_ROOT=self.media_root)
        self.override.enable()
        self.addCleanup(self.override.disable)
        self.addCleanup(lambda: shutil.rmtree(self.media_root, ignore_errors=True))
        (Path(self.media_root) / "profile_pictures").mkdir()

    def user_with_picture(self, username, name, data):
        if data is not None:
            (Path(self.media_root) / name).write_bytes(data)
        user = get_user_model().objects.create_user(username=username)
        get_user_model().objects.filter(pk=user.pk).update(profile_picture=name)
        return user

    def test_pictures_move_to_new_names_and_old_files_go(self):
        first = self.user_with_picture("first", "profile_pictures/avatar.jpeg", b"first")
        second = self.user_with_picture("second", "profile_pictures/avatar_Ab12Cd3.jpeg", b"second")
        missing = self.user_with_picture("missing", "profile_pictures/gone.jpeg", None)

        state = MigrationExecutor(connection).loader.project_state(("users", MIGRATION))
        with self.captureOnCommitCallbacks(execute=True):
            migration.give_pictures_new_names(state.apps, None)

        for user, old_name, data in ((first, "avatar.jpeg", b"first"), (second, "avatar_Ab12Cd3.jpeg", b"second")):
            user.refresh_from_db()
            self.assertNotEqual(user.profile_picture.name, f"profile_pictures/{old_name}")
            self.assertTrue(user.profile_picture.name.endswith(".jpeg"))
            self.assertEqual((Path(self.media_root) / user.profile_picture.name).read_bytes(), data)
            self.assertFalse((Path(self.media_root) / "profile_pictures" / old_name).exists())
        missing.refresh_from_db()
        self.assertEqual(missing.profile_picture.name, "profile_pictures/gone.jpeg")
