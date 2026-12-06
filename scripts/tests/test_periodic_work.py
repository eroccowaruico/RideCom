"""Regression cases for overlapping deadlines and missing acceptance records."""
import os
import subprocess
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest.mock import patch

from scripts import check_periodic_work as gate
from scripts.check_periodic_work import JST, due_rows


class PeriodicWorkTests(unittest.TestCase):
    def setUp(self) -> None:
        self.record = "header\n" + "".join(
            f"{kind}\t{point}\t完了\tdocs/report.md\t確認\n" for kind, point in (
                ("重要度", 60), ("バックログ", 60), ("Xcode", 60), ("コード整理", 60),
                ("コードと文書", 60), ("Archive", 60), ("全体監査", 100), ("資源と費用", 2026112418)))
        self.now = datetime(2026, 11, 24, 18, tzinfo=JST)

    def check(self, build: int, commits: int) -> dict[str, str]:
        return dict(due_rows(self.record, build, commits, self.now, lambda _: "## 確認"))

    def test_each_overlapping_requirement_remains_visible(self) -> None:
        self.assertEqual(self.check(60, 100).keys(), {"コードと文書@80", "コードと文書@100", "Archive@90"})
        self.record += "コードと文書\t100\t完了\tdocs/report.md\t確認\n"
        self.assertIn("コードと文書@80", self.check(61, 101))
        self.assertIn("Xcode@80", self.check(82, 101))
        self.assertIn("バックログ@80", self.check(82, 101))

    def test_time_advances_on_a_quiet_trunk(self) -> None:
        self.now = datetime(2026, 11, 25, 0, tzinfo=JST)
        self.assertIn("資源と費用@2026112500", self.check(60, 100))

    def test_resource_checks_keep_earlier_rounds_then_run_daily_at_midnight(self) -> None:
        self.record += "資源と費用\t2026120518\t完了\tdocs/report.md\t確認\n"
        self.now = gate.FIRST_DAILY_RESOURCE_CHECK.replace(hour=23)
        resource_due = {key for key in self.check(60, 100)
                        if key.startswith(("資源と費用@20261205", "資源と費用@20261206"))}
        self.assertEqual(resource_due, {"資源と費用@2026120500", "資源と費用@2026120506",
                                        "資源と費用@2026120512", "資源と費用@2026120600"})
        self.assertIn("資源と費用: 2026-12-07 00:00 JST", gate.upcoming(60, 100, self.now, (0, 0)))

    def test_missing_evidence_and_parallel_activity_fail(self) -> None:
        self.record = self.record.replace("完了", "進行中", 2)
        with self.assertRaises(ValueError):
            self.check(60, 100)
        self.record = self.record.replace("確認", "なし", 1)
        with self.assertRaises(ValueError):
            self.check(60, 100)

    def test_periodic_scope_requires_one_valid_declaration(self) -> None:
        active = "定期作業の実施範囲は「Archiveのみ」。\n"
        normal = "定期作業の実施範囲は「通常」。\n"
        self.assertTrue(gate.archive_only_scope(active))
        self.assertFalse(gate.archive_only_scope(normal))
        for invalid in ("", normal + active, normal.replace("通常", "不明")):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                gate.archive_only_scope(invalid)

    def test_archive_can_run_while_an_existing_round_is_on_hold(self) -> None:
        self.record = self.record.replace("重要度\t60\t完了", "重要度\t60\t進行中")
        self.record = self.record.replace("Archive\t60\t完了", "Archive\t60\t進行中")
        pending = dict(due_rows(self.record, 60, 100, self.now, lambda _: "## 確認", archive_only=True))
        self.assertEqual(pending["重要度@60"], "進行中")
        self.assertEqual(pending["Archive@60"], "進行中")

    def test_long_periodic_work_preserves_old_queue_without_generating_another_round(self) -> None:
        before = self.check(gate.CUTOVER_BUILD, gate.CUTOVER_COMMITS)
        after = dict(due_rows(self.record, gate.CUTOVER_BUILD + 90, gate.CUTOVER_COMMITS + 105,
                              self.now, lambda _: "## 確認", (90, 105)))
        self.assertEqual(after.keys() - before.keys(), {"全体監査@2600"})
        self.assertFalse(before.keys() - after.keys())
        ordinary = dict(due_rows(self.record, 2445, 2575, self.now, lambda _: "## 確認"))
        self.assertTrue({"バックログ@2445", "Xcode@2435", "Archive@2550", "コードと文書@2575"} <= ordinary.keys())
        self.assertNotIn("コード整理@2430", ordinary)

    def test_unshared_build_forecast_lists_every_crossed_round(self) -> None:
        self.assertEqual(gate.unshared_build_milestones(3410, 3433, 418),
                         ["Xcode@2995", "コード整理@3000", "重要度@3000", "バックログ@3005",
                          "重要度@3010", "Xcode@3015"])
        self.assertEqual(gate.unshared_build_milestones(3410, 3412, 418), [])

    def test_code_review_preserves_existing_rounds_then_uses_120_builds(self) -> None:
        self.assertEqual(gate.next_milestone("コード整理", 2940), 3000)
        self.assertEqual(gate.next_milestone("コード整理", 3000), 3120)
        self.assertEqual(gate.next_milestone("コード整理", 3120), 3240)
        self.assertIn("コード整理@3000", self.check(3119, 100))
        self.assertNotIn("コード整理@3060", self.check(3119, 100))
        self.assertNotIn("コード整理@3120", self.check(3119, 100))
        self.assertIn("コード整理@3120", self.check(3120, 100))

    def test_rebalanced_cadence_preserves_previous_rounds_and_staggers_new_ones(self) -> None:
        for name, before, last, first, following in (
            ("重要度", 3010, 3020, 3030, 3040),
            ("バックログ", 2985, 3005, 3025, 3065),
            ("Xcode", 2995, 3015, 3045, 3085),
            ("コードと文書", 2825, 2875, 2925, 2985),
            ("小規模バグ", 2880, 2910, 2945, 2975),
        ):
            with self.subTest(name=name):
                self.assertEqual(gate.next_milestone(name, before), last)
                self.assertEqual(gate.next_milestone(name, last), first)
                self.assertEqual(gate.next_milestone(name, first - 1), first)
                self.assertEqual(gate.next_milestone(name, first), following)

        keys = self.check(3050, 2945).keys()
        self.assertTrue({"重要度@3020", "重要度@3030", "重要度@3040", "バックログ@3005", "バックログ@3025",
                         "Xcode@2995", "Xcode@3015", "Xcode@3045", "コードと文書@2925",
                         "小規模バグ@2910", "小規模バグ@2945", "Archive@2940"} <= keys)
        self.assertFalse({"バックログ@3030", "Xcode@3035", "Xcode@3050", "小規模バグ@2940"} & keys)

    def test_forecast_on_boundary_uses_same_next_round_as_gate(self) -> None:
        now = self.now.replace(hour=23, minute=59)
        lines = gate.upcoming(2440, 2560, now, (5, 10))
        self.assertIn("Xcode: 通常換算 2455（あと 20 ビルド、実番号 2460）", lines)
        self.assertIn("Archive: 通常換算 2590（あと 40 コミット、実番号 2600）", lines)
        self.assertIn("全体監査: 実件数 2600（あと 40 コミット、実番号 2600）", lines)
        self.assertIn("資源と費用: 2026-11-25 00:00 JST", lines)
        due = dict(due_rows(self.record, 2460, 2600, now, lambda _: "## 確認", (5, 10)))
        self.assertTrue({"Xcode@2455", "Archive@2590", "全体監査@2600"} <= due.keys())

    def test_priority_round_blocks_start_without_its_own_independent_decision(self) -> None:
        point = gate.FIRST_INDEPENDENT_PRIORITY_ROUND
        entry = f"重要度\t{point}\t完了\tdocs/report.md\t今回\n"
        self.record += entry
        review = (
            f"| 独立着手判定 | {point} | 01a12345-6789-4abc-8def-0123456789ab "
            "| 進行可 | 待機の原因を照合し、先に状態を確かめる | 資格付きの状態照会 |"
        )
        key = f"重要度@{point}"

        def check(report: str) -> dict[str, str]:
            return dict(due_rows(self.record, point + 10, 100, self.now, lambda _: f"## 確認\n{report}"))

        for report in (
            "## 今回\n独立評価は進行可",
            f"## 今回\n## 別の回\n{review}",
            f"## 今回\n{review.replace('進行可', '再選択')}",
            f"## 今回\n{review.replace('資格付きの状態照会', '')}",
            f"## 今回\n{review.replace(str(point), str(point - 10))}",
        ):
            with self.subTest(report=report):
                self.assertEqual(check(report)[key], "独立着手判定待ち")
        self.assertNotIn(key, check(f"## 今回\n{review}"))
        self.record += f"重要度\t{point + 10}\t完了\tdocs/report.md\t次回\n"
        report = f"## 今回\n{review}\n## 次回\n{review.replace(str(point), str(point + 10))}"
        self.assertEqual(check(report)[f"重要度@{point + 10}"], "独立着手判定待ち")

    def test_priority_switch_record_is_required_only_when_selecting_work(self) -> None:
        point = gate.FIRST_PRIORITY_SWITCH_RECORD
        key = f"重要度@{point}"
        self.record += f"重要度\t{point}\t完了\tdocs/report.md\t今回\n"
        review = f"| 独立着手判定 | {point} | 01a12345-6789-4abc-8def-0123456789ab | 進行可 | 確認済み | 次の試験 |\n"

        def check(extra: str, selecting_work: bool = True) -> dict[str, str]:
            return dict(due_rows(self.record, point, 100, self.now,
                                 lambda _: f"## 確認\n## 今回\n{review}{extra}", selecting_work=selecting_work))

        waiting = "| 上位の扱い | 外部待ち | 通話の試験 | 試験アカウントの確認待ち | 資格付きの状態照会 |\n"
        for incomplete in ("", "| 上位の扱い | 確認済み |", waiting.replace("資格付きの状態照会", "")):
            self.assertEqual(check(incomplete)[key], "独立着手判定待ち")
        self.assertEqual(check(f"## 別の回\n{waiting}")[key], "独立着手判定待ち")
        self.assertNotIn(key, check(waiting))
        self.assertNotIn(key, check("| 上位の扱い | 上位なし |"))
        self.assertNotIn(key, check("", selecting_work=False))

    def test_small_bug_rounds_start_at_2730_and_count_only_ordinary_commits(self) -> None:
        def rounds(ordinary: int) -> list[str]:
            pending = due_rows(self.record, 2440, ordinary + 12, self.now, lambda _: "## 確認", (0, 12))
            return [key for key, _ in pending if key.startswith("小規模バグ@")]

        self.assertEqual(rounds(2729), [])
        self.assertEqual(rounds(2760), ["小規模バグ@2730", "小規模バグ@2760"])
        self.record += "小規模バグ\t2730\t完了\tdocs/report.md\t確認\n"
        self.assertEqual(rounds(2760), ["小規模バグ@2760"])

    def test_archive_keeps_existing_rounds_then_uses_twenty_commits(self) -> None:
        for current, target in ((2630, 2670), (2669, 2670), (2670, 2680), (2680, 2690),
                                (2980, 2990), (2990, 3000), (3000, 3020), (3019, 3020)):
            lines = gate.upcoming(2440, current + 12, self.now, (0, 12))
            self.assertIn(f"Archive: 通常換算 {target}（あと {target - current} コミット、実番号 {target + 12}）", lines)
        pending = due_rows(self.record, 2440, 2702, self.now, lambda _: "## 確認", (0, 12))
        self.assertEqual([key for key, _ in pending if key.startswith("Archive@") and int(key[8:]) >= 2630],
                         ["Archive@2630", "Archive@2670", "Archive@2680", "Archive@2690"])
        archive_due = [key for key in self.check(2440, 3020) if key.startswith("Archive@") and int(key[8:]) >= 2980]
        self.assertEqual(archive_due, ["Archive@2980", "Archive@2990", "Archive@3000", "Archive@3020"])

    def test_archive_needs_both_platforms_in_its_own_record(self) -> None:
        self.record += "Archive\t2990\t完了\tdocs/report.md\t確認\nArchive\t3000\t完了\tdocs/report.md\t今回\n"
        ios = "| iOS | 1.0 / 42 | 検証済み | `~/Library/Developer/Xcode/Archives/2026-12-06/Phone.xcarchive` | 未確認 |\n"
        mac = "| macOS | 1.0 / 43 | 検証済み | `~/Library/Developer/Xcode/Archives/2026-12-06/Mac.xcarchive` | 未確認 |\n"
        for evidence in (ios, ios + "## 別の回\n" + mac, ios + mac.replace("検証済み", "失敗"),
                         ios + mac.replace("Mac.xcarchive", "Phone.xcarchive"), ios + mac):
            with self.subTest(evidence=evidence):
                pending = dict(due_rows(self.record, 2440, 3000, self.now,
                                        lambda _, evidence=evidence: f"## 確認\n## 今回\n{evidence}"))
                self.assertNotIn("Archive@2990", pending)
                self.assertEqual("Archive@3000" in pending, evidence != ios + mac)

    def test_security_audit_keeps_existing_rounds_and_switches_to_200(self) -> None:
        previous = "全体監査\t2900\t完了\tdocs/report.md\t確認\n"
        self.record += previous
        self.assertIn("全体監査@2800", self.check(2440, 3099))
        self.assertNotIn("全体監査@2900", self.check(2440, 3099))
        self.assertNotIn("全体監査@3000", self.check(2440, 3099))
        self.assertNotIn("全体監査@3100", self.check(2440, 3099))
        self.assertIn("全体監査@3100", self.check(2440, 3100))
        self.assertIn("全体監査@3300", self.check(2440, 3300))
        lines = gate.upcoming(2440, 3000, self.now, (0, 15))
        self.assertIn("全体監査: 実件数 3100（あと 100 コミット、実番号 3100）", lines)

    def test_hook_counts_only_the_periodic_commit_and_its_builds(self) -> None:
        hook = Path(__file__).resolve().parents[2] / ".githooks/prepare-commit-msg"
        with tempfile.TemporaryDirectory() as tmp:
            def git(*args: str, mode: str = "") -> str:
                return subprocess.check_output(["git", *args], cwd=tmp, text=True,
                                               env={**os.environ, "RIDE_WORK": mode}).strip()
            git("init", "-q")
            git("config", "user.name", "test")
            git("config", "user.email", "test")
            git("config", "commit.gpgsign", "false")
            hooks = Path(tmp, ".git/hooks")
            local_hook = hooks / hook.name
            local_hook.write_bytes(hook.read_bytes())
            local_hook.chmod(0o755)
            git("config", "core.hooksPath", str(hooks))
            project = Path(tmp, gate.PROJECT)
            project.parent.mkdir()
            def commit(build: int, mode: str = "") -> None:
                project.write_text(f"CURRENT_PROJECT_VERSION = {build};\n" * 4)
                git("add", "--", gate.PROJECT)
                git("commit", "-qm", "fixture", mode=mode)
            ledger = Path(tmp, gate.LEDGER)
            ledger.parent.mkdir(parents=True)
            ledger.write_text(self.record)
            scope = Path(tmp, gate.PERIODIC_SCOPE)
            scope.parent.mkdir(parents=True, exist_ok=True)
            scope.write_text("定期作業の実施範囲は「通常」。\n")
            git("add", "--", gate.LEDGER, gate.PERIODIC_SCOPE)
            commit(100)
            base = git("rev-parse", "HEAD")
            commit(107, "コードと文書@2520")
            commit(109, "前件の共有")
            with patch.object(gate, "git", git), patch.object(gate, "CUTOVER", base):
                self.assertEqual(gate.periodic_overhead("HEAD"), (7, 1))
            self.assertEqual(git("status", "--porcelain"), "")

            # A newly due round blocks starting other work, but a verified change already
            # in progress can close without unstaging it or moving it to another tree.
            record_path = "docs/development/history/前件.md"
            record = Path(tmp, record_path)
            record.parent.mkdir(parents=True, exist_ok=True)
            record.write_text("## 前件の受入\n")
            project.write_text("CURRENT_PROJECT_VERSION = 110;\n")
            git("add", "--", record_path, gate.PROJECT)
            pending = [("コードと文書@2520", "進行中")]
            with patch.object(gate, "git", git), patch.object(gate, "periodic_overhead", return_value=(0, 0)), \
                 patch.object(gate, "due_rows", return_value=pending), \
                 patch("sys.argv", ["gate", "--commit"]):
                git("update-ref", "refs/remotes/origin/main", git("rev-parse", "HEAD"))
                with patch.dict(os.environ, {"RIDE_WORK": ""}):
                    self.assertEqual(gate.main(), 1)
                self.assertEqual(set(git("diff", "--cached", "--name-only", "-z").strip("\0").split("\0")),
                                 {record_path, gate.PROJECT})
                with patch.dict(os.environ, {"RIDE_WORK": "前件の共有", "RIDE_WORK_RECORD": "前件の受入"}):
                    self.assertEqual(gate.main(), 0)
                scope.write_text("定期作業の実施範囲は「Archiveのみ」。\n")
                git("commit", "-qm", "enable the hold", "--only", "--", gate.PERIODIC_SCOPE)
                git("update-ref", "refs/remotes/origin/main", git("rev-parse", "HEAD"))
                scope.write_text("定期作業の実施範囲は「通常」。\n")
                git("add", "--", gate.PERIODIC_SCOPE)
                with patch.dict(os.environ, {"RIDE_WORK": "コードと文書@2520"}):
                    self.assertEqual(gate.main(), 1)
                with patch.dict(os.environ, {"RIDE_WORK": ""}):
                    self.assertEqual(gate.main(), 0)
                pending.append(("Archive@2530", "進行中"))
                with patch.dict(os.environ, {"RIDE_WORK": ""}):
                    self.assertEqual(gate.main(), 1)
                with patch.dict(os.environ, {"RIDE_WORK": "Archive@2530"}):
                    self.assertEqual(gate.main(), 0)
                git("commit", "-qm", "resume periodic work", "--only", "--", gate.PERIODIC_SCOPE)
                git("update-ref", "refs/remotes/origin/main", git("rev-parse", "HEAD"))
                pending.pop()
                with patch.dict(os.environ, {"RIDE_WORK": "コードと文書@2520"}):
                    self.assertEqual(gate.main(), 0)
                git("commit", "-qm", "close the verified change", mode="前件の共有")
            project.write_text("CURRENT_PROJECT_VERSION = 133;\n")
            git("add", "--", gate.PROJECT)
            with patch.object(gate, "git", git), patch.object(gate, "periodic_overhead", return_value=(0, 0)), \
                 patch.object(gate, "due_rows", return_value=[]), patch("builtins.print") as output, \
                 patch("sys.argv", ["gate", "--commit"]), patch.dict(os.environ, {"RIDE_WORK": ""}):
                self.assertEqual(gate.main(), 0)
                self.assertIn("重要度@110", output.call_args_list[0].args[0])
                self.assertIn("重要度@130", output.call_args_list[0].args[0])
                self.assertIn("複数の重要度確認", output.call_args_list[1].args[0])
            git("commit", "-qm", "close with a forecast")
            self.assertEqual(git("status", "--porcelain"), "")
