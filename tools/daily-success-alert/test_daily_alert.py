from __future__ import annotations

import copy
from contextlib import closing
from datetime import datetime
from decimal import Decimal
from contextlib import redirect_stdout
import io
import json
from pathlib import Path
import sqlite3
import tempfile
import unittest
from unittest.mock import patch

import daily_alert as alert


class StatisticsTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.db = self.root / "test.db"
        with closing(sqlite3.connect(self.db)) as connection:
            connection.execute("CREATE TABLE runs(transaction_code TEXT, status TEXT, finished_at TEXT, queued_at TEXT, run_type TEXT)")
            connection.commit()

    def insert(self, rows):
        with closing(sqlite3.connect(self.db)) as connection:
            connection.executemany("INSERT INTO runs VALUES(?,?,?,?,?)", rows)
            connection.commit()

    def test_today_counts_pending_and_children_but_not_parent_or_yesterday(self):
        self.insert([
            ("A", "success", "2026-12-02 01:00:00", "2026-12-01 23:50:00", "single"),
            ("A", "failed", "2026-12-02 02:00:00", "2026-12-02 01:30:00", "child"),
            ("B", "partial_failed", "2026-12-02 03:00:00", "2026-12-02 01:30:00", "single"),
            ("B", "running", "", "2026-12-02 07:00:00", "child"),
            ("B", "queued", "", "2026-12-02 07:05:00", "child"),
            ("B", "failed", "2026-12-02 03:00:00", "2026-12-02 01:30:00", "parent"),
            ("A", "success", "2026-12-01 03:00:00", "2026-12-01 01:30:00", "single"),
            ("A", "success", "2026-12-02 09:00:00", "2026-12-02 08:30:00", "single"),
        ])
        before = self.db.read_bytes()
        stats = alert.read_statistics(self.db, datetime(2026, 12, 2, 7, 30, tzinfo=alert.SHANGHAI))
        self.assertEqual((stats["total"], stats["success"], stats["failed"], stats["running"], stats["queued"]), (5, 1, 2, 1, 1))
        self.assertEqual(Decimal(stats["success_rate_percent"]), Decimal(20))
        self.assertEqual(self.db.read_bytes(), before)

    def test_timezone_uses_china_calendar_day(self):
        self.insert([("A", "success", "2026-12-02 00:01:00", "2026-12-02 00:00:00", "single")])
        from datetime import timezone
        stats = alert.read_statistics(self.db, datetime(2026, 12, 1, 16, 2, tzinfo=timezone.utc))
        self.assertEqual(stats["date"], "2026-12-02")
        self.assertEqual(stats["success"], 1)

    def test_empty_database_is_not_zero_percent_failure(self):
        stats = alert.read_statistics(self.db, datetime.now(alert.SHANGHAI))
        self.assertFalse(alert.below_threshold(stats, Decimal(85)))

    def test_missing_database_is_not_created(self):
        missing = self.root / "missing.db"
        with self.assertRaises(sqlite3.OperationalError):
            alert.read_statistics(missing, datetime.now(alert.SHANGHAI))
        self.assertFalse(missing.exists())

    def test_exact_threshold_and_above_do_not_alert(self):
        self.assertFalse(alert.below_threshold({"total": 100, "success": 85}, Decimal(85)))
        self.assertFalse(alert.below_threshold({"total": 100, "success": 86}, Decimal(85)))
        self.assertTrue(alert.below_threshold({"total": 100, "success": 84}, Decimal(85)))

    def test_compare_unrounded_ratio(self):
        self.assertTrue(alert.below_threshold({"total": 100000, "success": 84999}, Decimal(85)))


class DeliveryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.state = self.root / "2026-12-02.json"
        self.stats = {"date": "2026-12-02", "from": "2026-12-02 00:00:00", "to": "2026-12-02 07:30:00",
                      "total": 100, "success": 80, "failed": 19, "queued": 1, "running": 0,
                      "success_rate_percent": "80", "transactions": [{"tcode": "A", "failed": 19}]}
        self.config = {"threshold_percent": 85, "recipients": ["11464769", "11297146"]}

    def test_each_recipient_once_and_repeated_scheduled_call_does_not_resend(self):
        sent = []
        def sender(recipient, message):
            sent.append(recipient)
            self.assertIn("80.00%", message["markdown"])
            return {"status": "delivered", "task_id": recipient}
        alert.notify_recipients(self.stats, self.config, self.state, sender)
        again = alert.notify_recipients(self.stats, self.config, self.state, sender)
        self.assertEqual(sent, ["11464769", "11297146"])
        self.assertTrue(all(item["status"] == "already_attempted" for item in again))

    def test_first_recipient_failure_does_not_block_other(self):
        sent = []
        def sender(recipient, _message):
            sent.append(recipient)
            return {"status": "failed_before_send" if len(sent) == 1 else "accepted"}
        results = alert.notify_recipients(self.stats, self.config, self.state, sender)
        self.assertEqual(sent, ["11464769", "11297146"])
        self.assertEqual(results[1]["status"], "accepted")

    def test_reserved_or_ambiguous_send_does_not_retry_automatically(self):
        for status in ("submitting", "unknown", "accepted"):
            alert.write_json(self.state, {"date": self.stats["date"], "recipients": {
                recipient: {"status": status} for recipient in self.config["recipients"]}})
            results = alert.notify_recipients(self.stats, self.config, self.state,
                lambda *_args: self.fail("must not resend ambiguous/accepted notification"))
            self.assertEqual(len(results), 2)

    def test_exception_after_reserved_send_is_persisted_unknown(self):
        def sender(*_args):
            raise TimeoutError("transport timeout")
        results = alert.notify_recipients(self.stats, self.config, self.state, sender)
        self.assertTrue(all(item["status"] == "unknown" for item in results))
        state = json.loads(self.state.read_text(encoding="utf-8"))
        self.assertEqual(len(state["recipients"]), 2)

    def test_invalid_state_fails_closed(self):
        alert.write_json(self.state, {"date": "2026-12-01", "recipients": {}})
        with self.assertRaises(ValueError):
            alert.notify_recipients(self.stats, self.config, self.state, lambda *_: self.fail("bad state must not send"))

    def test_global_lock_prevents_parallel_manual_and_scheduled_send(self):
        with alert.exclusive_run(self.root):
            with self.assertRaises(RuntimeError):
                with alert.exclusive_run(self.root):
                    self.fail("second process should not get the lock")

    def run_main(self, success, hour=8, minute=0, dry_run=False, manual=False):
        stats = copy.deepcopy(self.stats)
        stats["success"] = success
        stats["failed"] = 100 - success
        stats["success_rate_percent"] = str(success)
        stats["to"] = f"2026-12-02 {hour:02d}:{minute:02d}:00"
        config = {**self.config, "earliest_time": "07:30", "database": "unused-test-path"}
        args = ["daily_alert.py"] + (["--dry-run"] if dry_run else []) + (["--manual"] if manual else [])
        with patch.object(alert, "HOME", self.root), patch.object(alert, "datetime") as clock, \
             patch.object(alert, "load_config", return_value=config), \
             patch.object(alert, "read_statistics", return_value=stats), \
             patch.object(alert, "bridge_sender", return_value={"status": "accepted"}) as sender, \
             patch.object(alert.sys, "argv", args), redirect_stdout(io.StringIO()):
            clock.now.return_value = datetime(2026, 12, 2, hour, minute, tzinfo=alert.SHANGHAI)
            result = alert.main()
        return result, sender.call_count

    def test_real_entrypoint_never_sends_at_or_above_85(self):
        for success in (85, 90, 100):
            self.assertEqual(self.run_main(success), (0, 0))

    def test_real_entrypoint_below_85_sends_once_per_recipient(self):
        self.assertEqual(self.run_main(84), (0, 2))
        self.assertEqual(self.run_main(84), (0, 0))

    def test_real_entrypoint_dry_run_and_before_0730_never_send(self):
        self.assertEqual(self.run_main(10, dry_run=True), (0, 0))
        self.assertEqual(self.run_main(10, hour=7, minute=29), (0, 0))
        self.assertEqual(self.run_main(10, hour=7, minute=30), (0, 2))

    def test_manual_repeated_calls_each_send_but_do_not_create_scheduled_state(self):
        self.assertEqual(self.run_main(10, manual=True), (0, 2))
        self.assertEqual(self.run_main(10, manual=True), (0, 2))
        self.assertFalse((self.root / "state" / "2026-12-02.json").exists())
        self.assertEqual(len(list((self.root / "state" / "manual").glob("*.json"))), 2)

    def test_manual_then_scheduled_do_not_suppress_each_other(self):
        self.assertEqual(self.run_main(10, manual=True), (0, 2))
        self.assertEqual(self.run_main(10), (0, 2))
        self.assertEqual(self.run_main(10), (0, 0))

    def test_scheduled_then_manual_preserves_scheduled_record(self):
        self.assertEqual(self.run_main(10), (0, 2))
        state_path = self.root / "state" / "2026-12-02.json"
        original_state = state_path.read_bytes()
        self.assertEqual(self.run_main(10, manual=True), (0, 2))
        self.assertEqual(self.run_main(10, manual=True), (0, 2))
        self.assertEqual(state_path.read_bytes(), original_state)
        self.assertEqual(self.run_main(10), (0, 0))

    def test_manual_still_obeys_threshold_and_time(self):
        for success in (85, 90, 100):
            self.assertEqual(self.run_main(success, manual=True), (0, 0))
        self.assertEqual(self.run_main(10, hour=7, minute=29, manual=True), (0, 0))

    def test_contending_entrypoints_wait_instead_of_overlapping(self):
        import threading
        import time

        acquired = threading.Event()
        errors = []
        def other_run():
            try:
                with alert.exclusive_run(self.root, wait_seconds=2):
                    acquired.set()
            except Exception as exc:
                errors.append(exc)
        with alert.exclusive_run(self.root):
            worker = threading.Thread(target=other_run)
            worker.start()
            time.sleep(0.15)
            self.assertFalse(acquired.is_set())
        worker.join(timeout=3)
        self.assertFalse(worker.is_alive())
        self.assertEqual(errors, [])
        self.assertTrue(acquired.is_set())


if __name__ == "__main__":
    unittest.main()
