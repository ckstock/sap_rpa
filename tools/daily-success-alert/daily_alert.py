"""Read-only daily SAP execution alert; no changes to launcher or SAP tasks."""

from __future__ import annotations

import argparse
from collections import Counter
from contextlib import contextmanager
from datetime import datetime, time, timedelta, timezone
from decimal import Decimal
import json
import logging
from pathlib import Path
import re
import sqlite3
import subprocess
import sys
import time as wait_time
from typing import Callable
from uuid import uuid4

HOME = Path(__file__).resolve().parent
SHANGHAI = timezone(timedelta(hours=8))
STATUSES = ("success", "failed", "partial_failed", "queued", "running")
BLOCK_RESEND = {"submitting", "unknown", "accepted", "delivered"}


def load_config(path: Path) -> dict:
    config = json.loads(path.read_text(encoding="utf-8-sig"))
    threshold = Decimal(str(config["threshold_percent"]))
    if not 0 < threshold <= 100:
        raise ValueError("threshold_percent must be greater than 0 and at most 100")
    time.fromisoformat(config["earliest_time"])
    if not config.get("recipients") or any(
        not isinstance(item, str) or not re.fullmatch(r"\d{5,12}", item)
        for item in config["recipients"]
    ):
        raise ValueError("recipients must contain webpage personnel numbers")
    config["recipients"] = list(dict.fromkeys(config["recipients"]))
    return config


def read_statistics(database: Path, now: datetime) -> dict:
    """Use a consistent read snapshot; never create or migrate the live DB."""
    now = now.astimezone(SHANGHAI)
    low = now.strftime("%Y-%m-%d 00:00:00")
    high = now.strftime("%Y-%m-%d %H:%M:%S")
    placeholders = ",".join("?" for _ in STATUSES)
    connection = sqlite3.connect(database.resolve().as_uri() + "?mode=ro", uri=True, timeout=10)
    try:
        connection.execute("PRAGMA query_only=ON")
        rows = connection.execute(
            f"""SELECT transaction_code, status, COUNT(*)
                FROM runs
                WHERE COALESCE(NULLIF(finished_at, ''), queued_at) >= ?
                  AND COALESCE(NULLIF(finished_at, ''), queued_at) <= ?
                  AND COALESCE(NULLIF(run_type, ''), 'single') IN ('single', 'child')
                  AND status IN ({placeholders})
                GROUP BY transaction_code, status""",
            (low, high, *STATUSES),
        ).fetchall()
    finally:
        connection.close()
    counts: Counter = Counter()
    transactions: dict[str, Counter] = {}
    for tcode, status, count in rows:
        counts[status] += count
        transactions.setdefault(tcode, Counter())[status] += count
    total = sum(counts.values())
    return {
        "date": now.strftime("%Y-%m-%d"),
        "from": low,
        "to": high,
        "total": total,
        "success": counts["success"],
        "failed": counts["failed"] + counts["partial_failed"],
        "queued": counts["queued"],
        "running": counts["running"],
        "success_rate_percent": str(Decimal(100) * counts["success"] / total) if total else None,
        "transactions": [
            {"tcode": tcode, "failed": items["failed"] + items["partial_failed"]}
            for tcode, items in sorted(transactions.items())
            if items["failed"] + items["partial_failed"]
        ],
    }


def below_threshold(stats: dict, threshold: Decimal) -> bool:
    return stats["total"] > 0 and Decimal(100) * stats["success"] < threshold * stats["total"]


def build_message(stats: dict, threshold: Decimal) -> dict:
    rate = Decimal(stats["success_rate_percent"])
    lines = [
        "### SAP自动化当天成功率告警",
        f"- 统计日期：{stats['date']}（北京时间）",
        f"- 统计截至：{stats['to']}",
        f"- 成功率：**{rate:.2f}%**（低于 {threshold}%）",
        f"- 执行总次数：{stats['total']}",
        f"- 成功：{stats['success']}；失败/部分失败：{stats['failed']}",
        f"- 运行中：{stats['running']}；排队中：{stats['queued']}",
        "- 口径：成功÷总次数；运行中和排队中计入总数，批次父任务不重复计数。",
    ]
    if stats["transactions"]:
        lines += ["", "#### 失败事务"]
        lines += [f"- {item['tcode']}：{item['failed']} 次" for item in stats["transactions"]]
    lines += ["", "[查看任务执行统计报表](https://fi_automation.srv.lstech.com/rpa/)"]
    return {"title": f"SAP成功率告警 {stats['date']} {rate:.2f}%", "markdown": "\n".join(lines)}


def write_json(path: Path, value: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    temporary = path.with_suffix(path.suffix + ".tmp")
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2), encoding="utf-8")
    temporary.replace(path)


@contextmanager
def exclusive_run(home: Path, wait_seconds: float = 0):
    import msvcrt

    home.mkdir(parents=True, exist_ok=True)
    with (home / "run.lock").open("a+b") as handle:
        if handle.tell() == 0:
            handle.write(b"0")
            handle.flush()
        deadline = wait_time.monotonic() + wait_seconds
        while True:
            handle.seek(0)
            try:
                msvcrt.locking(handle.fileno(), msvcrt.LK_NBLCK, 1)
                break
            except OSError as exc:
                if wait_time.monotonic() >= deadline:
                    raise RuntimeError("Another alert check is already running") from exc
                wait_time.sleep(0.1)
        try:
            yield
        finally:
            handle.seek(0)
            msvcrt.locking(handle.fileno(), msvcrt.LK_UNLCK, 1)


def notify_recipients(
    stats: dict, config: dict, state_path: Path, sender: Callable[[str, dict], dict]
) -> list[dict]:
    state = json.loads(state_path.read_text(encoding="utf-8")) if state_path.exists() else {"date": stats["date"], "recipients": {}}
    if state.get("date") != stats["date"] or not isinstance(state.get("recipients"), dict):
        raise ValueError("Invalid daily state: refusing to resend")
    message = build_message(stats, Decimal(str(config["threshold_percent"])))
    results = []
    for recipient in config["recipients"]:
        previous = state["recipients"].get(recipient, {})
        if previous.get("status") in BLOCK_RESEND:
            results.append({"recipient": recipient, "status": "already_attempted", "previous": previous})
            continue
        # Reserve before the external call. A crash/timeout must not cause blind resends.
        state["recipients"][recipient] = {"status": "submitting", "at": stats["to"]}
        state["statistics"] = stats
        write_json(state_path, state)
        try:
            result = sender(recipient, message)
            if result.get("status") not in {"accepted", "delivered", "failed_before_send", "rejected", "unknown"}:
                result = {"status": "unknown", "reason": "Invalid sender result"}
        except Exception as exc:
            logging.error("Recipient %s transport ended unexpectedly: %s", recipient, type(exc).__name__)
            result = {"status": "unknown", "reason": "Sender interrupted; check delivery before retry"}
        state["recipients"][recipient] = result
        write_json(state_path, state)
        results.append({"recipient": recipient, **result})
    return results


def bridge_sender(config: dict, recipient: str, message: dict, verify_task: str = "") -> dict:
    message_path = HOME / "state" / f"message-{recipient}.json"
    output_path = HOME / "state" / f"delivery-{recipient}.json"
    write_json(message_path, message)
    if output_path.exists():
        output_path.unlink()
    bridge = HOME / "bridge" / "bin" / "Release" / "net8.0-windows" / "DailyAlertBridge.dll"
    command = [config["dotnet"], str(bridge), config["runtime_root"], recipient, str(message_path), str(output_path)]
    if verify_task:
        command += ["--verify", verify_task]
    # Never capture or log token-bearing URLs or native RFC diagnostic output.
    completed = subprocess.run(command, timeout=180, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if not output_path.exists():
        return {"status": "unknown", "reason": f"Sender exited without a result (exit={completed.returncode})"}
    return json.loads(output_path.read_text(encoding="utf-8"))


def main() -> int:
    parser = argparse.ArgumentParser(description="Daily SAP success-rate alert")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true", help="Read today's data without sending")
    mode.add_argument("--verify-delivery", action="store_true", help="Only query accepted scheduled task receipts; never resend")
    mode.add_argument("--manual", action="store_true", help="Allow a new manual alert without changing scheduled deduplication")
    args = parser.parse_args()
    (HOME / "logs").mkdir(exist_ok=True)
    logging.basicConfig(
        filename=HOME / "logs" / "daily-alert.log", level=logging.INFO,
        format="%(asctime)s %(levelname)s %(message)s", encoding="utf-8",
    )
    try:
        config = load_config(HOME / "config.json")
        with exclusive_run(HOME / "state", wait_seconds=180):
            now = datetime.now(SHANGHAI)
            if args.verify_delivery:
                if args.dry_run:
                    raise ValueError("Choose dry-run or verify-delivery, not both")
                state_path = HOME / "state" / f"{now:%Y-%m-%d}.json"
                state = json.loads(state_path.read_text(encoding="utf-8"))
                for recipient, item in state["recipients"].items():
                    if item.get("status") == "accepted" and item.get("task_id"):
                        result = bridge_sender(config, recipient, build_message(state["statistics"], Decimal(str(config["threshold_percent"]))), item["task_id"])
                        state["recipients"][recipient] = result
                        write_json(state_path, state)
                print(json.dumps(state["recipients"], ensure_ascii=False, indent=2))
                return 0
            stats = read_statistics(Path(config["database"]), now)
            threshold = Decimal(str(config["threshold_percent"]))
            should_send = below_threshold(stats, threshold)
            snapshot = {"statistics": stats, "below_threshold": should_send, "dry_run": args.dry_run,
                        "mode": "manual" if args.manual else "scheduled"}
            if args.dry_run:
                snapshot["decision"] = "dry_run"
            elif now.time() < time.fromisoformat(config["earliest_time"]):
                snapshot["decision"] = "before_0730"
            elif not should_send:
                snapshot["decision"] = "no_alert"
            else:
                snapshot["decision"] = "alert"
                state_path = HOME / "state" / f"{stats['date']}.json"
                if args.manual:
                    # Every explicit manual invocation has its own audit record.
                    state_path = HOME / "state" / "manual" / f"{now:%Y%m%d-%H%M%S}-{uuid4().hex}.json"
                snapshot["state_file"] = str(state_path)
                snapshot["deliveries"] = notify_recipients(
                    stats, config, state_path,
                    lambda recipient, message: bridge_sender(config, recipient, message),
                )
            write_json(HOME / "logs" / f"check-{now:%Y%m%d-%H%M%S-%f}.json", snapshot)
            logging.info("%s", json.dumps(snapshot, ensure_ascii=False))
            print(json.dumps(snapshot, ensure_ascii=False, indent=2))
            if args.manual:
                print("手动检查使用独立记录；未改变每日定时提醒的防重状态。")
            bad = {"failed_before_send", "rejected", "unknown", "submitting"}
            return int(any(
                item.get("status") in bad or item.get("previous", {}).get("status") in bad
                or item.get("delivery") == "failed" or item.get("previous", {}).get("delivery") == "failed"
                for item in snapshot.get("deliveries", [])
            ))
    except Exception:
        logging.exception("Daily alert check failed; no synthetic failure-rate alert will be sent")
        print("Alert check failed. See logs/daily-alert.log", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
