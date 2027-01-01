import json
import runpy
import unittest
from pathlib import Path
from unittest.mock import Mock, patch


MODULE = runpy.run_path(str(Path(__file__).resolve().parents[1] / "token-expiration.py"))
lookup = MODULE["lookup"]
reminder = MODULE["reminder"]
DAY = MODULE["DAY"]
HOUR = MODULE["HOUR"]
EXPIRES = 2_000_000_000
TOKEN = "pst_" + "0" * 64


class TokenExpirationTests(unittest.TestCase):
    def test_look_up_expiration_without_sending_vault_key(self):
        api = Mock(side_effect=[
            (200, {"Session": {"SessionUID": "uid", "AccessToken": "access"}}),
            (200, {"PersonalAccessToken": {"ExpireTime": EXPIRES}}),
            (200, {}),
        ])
        with patch.dict(lookup.__globals__, {"request": api}):
            self.assertEqual(lookup(TOKEN + "::local-key"), EXPIRES)

        login, query, logout = [call.args for call in api.call_args_list]
        self.assertEqual(json.loads(login[3]), {"Token": TOKEN})
        self.assertEqual(query[:2], ("GET", MODULE["TOKEN_PATH"]))
        self.assertEqual(query[2], {"x-pm-uid": "uid", "Authorization": "Bearer access"})
        self.assertEqual(logout, ("DELETE", "/core/v4/auth", query[2]))

    def test_rejection_and_temporary_errors_are_distinct(self):
        with patch.dict(lookup.__globals__, {"request": Mock(return_value=(422, {
            "Error": "Invalid or expired personal access token",
        }))}):
            self.assertEqual(lookup(TOKEN + "::local-key"), "rejected")
        with patch.dict(lookup.__globals__, {"request": Mock(return_value=(503, {}))}):
            with self.assertRaises(MODULE["LookupUnavailable"]):
                lookup(TOKEN + "::local-key")

    def test_reminder_boundaries(self):
        self.assertIsNone(reminder(EXPIRES, EXPIRES - 30 * DAY - 1))
        for days in (30, 7, 6, 5, 4, 3, 2, 1):
            self.assertEqual(reminder(EXPIRES, EXPIRES - days * DAY)[0], ("upcoming", days))
        self.assertEqual(reminder(EXPIRES, EXPIRES - 1)[0], ("upcoming", 1))
        self.assertEqual(reminder(EXPIRES, EXPIRES)[0], ("expired", 0))
        self.assertEqual(reminder(EXPIRES, EXPIRES + HOUR - 1)[0], ("expired", 0))
        self.assertEqual(reminder(EXPIRES, EXPIRES + HOUR)[0], ("expired", 1))
