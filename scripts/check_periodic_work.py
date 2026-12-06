"""List due RideCom milestones and guard a return to ordinary product work."""
from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from collections.abc import Callable
from datetime import datetime, timedelta, timezone
from functools import cache
from pathlib import Path

JST = timezone(timedelta(hours=9))
LEDGER = "docs/development/history/定期作業の受入.tsv"
PROJECT = "RideIntercom.xcodeproj/project.pbxproj"
PERIODIC_SCOPE = "docs/backlog/README.md"
# Historical intervals and measurement axes for the acceptance ledger.
RULES = {"重要度": ("build", 10), "バックログ": ("build", 20), "Xcode": ("build", 20),
         "コード整理": ("build", 30), "コードと文書": ("commit", 20),
         "小規模バグ": ("commit", 30), "Archive": ("commit", 30), "全体監査": ("commit", 100), "資源と費用": ("time", 6)}

# Existing obligations through this shared snapshot retain their original identifiers.
CUTOVER = "a0a6001a593139a0cfe687a05a483cceff40cde5"
CUTOVER_BUILD = 2427
CUTOVER_COMMITS = 2528
FIRST_SMALL_BUG_ROUND = 2730
LAST_100_COMMIT_AUDIT = 2900
# Earlier priority rounds keep their original evidence format.
FIRST_INDEPENDENT_PRIORITY_ROUND = 2960
FIRST_PRIORITY_SWITCH_RECORD = 2980
FIRST_DUAL_PLATFORM_ARCHIVE = 3000
FIRST_DAILY_RESOURCE_CHECK = datetime(2026, 12, 6, tzinfo=JST)
FIRST_SHIFTED_SMALL_BUG_ROUND = 2945
# Keep each previous interval, phase and last scheduled round readable in the ledger.
PREVIOUS_CADENCE = {"バックログ": (20, 5, 3005), "Xcode": (20, 15, 3015),
                    "コード整理": (60, 0, 3000), "コードと文書": (50, 25, 2875), "小規模バグ": (30, 0, 2910),
                    "Archive": (10, 0, 2990)}
CADENCE = {"重要度": (10, 0), "バックログ": (40, 25), "Xcode": (40, 5), "コード整理": (120, 0),
           "コードと文書": (60, 45), "小規模バグ": (30, 5), "Archive": (20, 0), "全体監査": (200, LAST_100_COMMIT_AUDIT)}


def git(*args: str) -> str:
    return subprocess.check_output(["git", *args]).decode()


def archive_only_scope(document: str) -> bool:
    values = re.findall(r"^定期作業の実施範囲は「([^」]+)」。$", document, re.MULTILINE)
    if values == ["Archiveのみ"]:
        return True
    if values == ["通常"]:
        return False
    raise ValueError("バックログの定期作業の実施範囲を確認してください")


def periodic_overhead(revision: str, *, explain: bool = False) -> tuple[int, int]:
    """Count marked first-parent commits and their own increases of the shared build number."""
    span = f"{CUTOVER}..{revision}"
    logs = git("log", "--first-parent", "--format=%H%x09%(trailers:key=Ride-Periodic,valueonly,separator=%x2C)", span)
    marked: dict[str, str] = {}
    for line in logs.splitlines():
        commit, _, label = line.partition("\t")
        if re.fullmatch("(?:" + "|".join(RULES) + r")@[0-9]+", label):
            marked[commit] = label
        elif label:
            print(f"{commit[:12]}: 定期作業の識別子が不正です。通常変更として数えます。", file=sys.stderr)
    if not marked:
        return 0, 0
    patches = git("log", "--first-parent", "--diff-merges=first-parent", "--format=%x00%H", "--patch",
                  "--unified=0", span, "--", PROJECT)
    increments: dict[str, int] = {}
    for patch in patches.split("\0")[1:]:
        commit, _, diff = patch.partition("\n")
        if commit not in marked:
            continue
        old, new = (set(map(int, re.findall(rf"^{prefix}\s*CURRENT_PROJECT_VERSION = (\d+);", diff, re.MULTILINE)))
                    for prefix in ("-", r"\+"))
        if old and new and max(new) > max(old):
            increments[commit] = max(new) - max(old)
    if explain:
        for commit, label in marked.items():
            print(f"除外 {commit[:12]}  {label}  ビルド +{increments.get(commit, 0)}、コミット +1")
    return sum(increments.values()), len(marked)


def next_point(current: int, interval: int, phase: int) -> int:
    return current + 1 + (phase - current - 1) % interval


def resource_check_interval(moment: datetime) -> int:
    return 24 if moment >= FIRST_DAILY_RESOURCE_CHECK else RULES["資源と費用"][1]


def next_milestone(name: str, current: int) -> int:
    if name == "小規模バグ" and current < FIRST_SMALL_BUG_ROUND:
        return FIRST_SMALL_BUG_ROUND
    # Keep the earliest Archive schedule through ordinary commit 2670.
    if name == "Archive" and current < 2670:
        return next_point(current, 40, 30)
    previous = PREVIOUS_CADENCE.get(name)
    if previous and current < previous[2]:
        return next_point(current, previous[0], previous[1])
    if name == "小規模バグ" and current < FIRST_SHIFTED_SMALL_BUG_ROUND:
        return FIRST_SHIFTED_SMALL_BUG_ROUND
    if name == "全体監査" and current < LAST_100_COMMIT_AUDIT:
        return next_point(current, RULES[name][1], 0)
    return next_point(current, *CADENCE[name])


def upcoming(build: int, commits: int, now: datetime, overhead: tuple[int, int]) -> list[str]:
    lines = [f"ビルド: 実番号 {build} − 定期作業 {overhead[0]} = 通常換算 {build - overhead[0]}",
             f"コミット: 実件数 {commits} − 定期作業 {overhead[1]} = 通常換算 {commits - overhead[1]}",
             "次回予定（実番号の最短見込みは、以降の定期作業によって後ろに動きます）"]
    for name in CADENCE:
        axis = RULES[name][0]
        raw, excluded, unit = ((build, overhead[0], "ビルド") if axis == "build" else
                               (commits, 0 if name == "全体監査" else overhead[1], "コミット"))
        current = raw - excluded
        target = next_milestone(name, current)
        basis = "実件数" if name == "全体監査" else "通常換算"
        lines.append(f"{name}: {basis} {target}（あと {target - current} {unit}、実番号 {target + excluded}）")
    local = now.astimezone(JST)
    step = resource_check_interval(local)
    next_time = local.replace(minute=0, second=0, microsecond=0) + timedelta(hours=step - local.hour % step)
    lines.append(f"資源と費用: {next_time:%Y-%m-%d %H:%M} JST")
    return lines


def unshared_build_milestones(shared_build: int, local_build: int, excluded: int) -> list[str]:
    """Preview build-based milestones without charging unshared builds to the ledger."""
    previous, current = shared_build - excluded, local_build - excluded
    milestones: list[tuple[int, str]] = []
    for name, (axis, _) in RULES.items():
        if axis != "build":
            continue
        point = next_milestone(name, previous)
        while point <= current:
            milestones.append((point, name))
            point = next_milestone(name, point)
    return [f"{name}@{point}" for point, name in sorted(milestones)]


def print_unshared_build_notice(shared_build: int, project: str, excluded: int) -> None:
    versions = set(re.findall(r"CURRENT_PROJECT_VERSION = (\d+);", project))
    if len(versions) != 1:
        return
    local_build = int(versions.pop())
    projected = unshared_build_milestones(shared_build, local_build, excluded)
    if projected:
        print(f"実Build {local_build} を通常作業として共有した場合に通過する節目: {'、'.join(projected)}")
    if sum(point.startswith("重要度@") for point in projected) > 1:
        print("複数の重要度確認を通過します。検証済みの単位を共有し、次に着手する前に全件を確認してください。")


def record_section(document: str, heading: str) -> list[str]:
    headings = list(re.finditer(r"^(#{1,6}) +(.+)$", document, re.MULTILINE))
    for index, match in enumerate(headings):
        if match[2] != heading:
            continue
        end = next((item.start() for item in headings[index + 1:] if len(item[1]) <= len(match[1])),
                   len(document))
        return document[match.end():end].splitlines()
    return []


def priority_review_id(document: str, heading: str, point: str, *, require_switch_record: bool = False) -> str | None:
    """Find the start decision inside this round's cited section."""
    section = record_section(document, heading)
    if section:
        rows = [line.strip().strip("|").split("|") for line in section if line.startswith("| 独立着手判定 |")]
        if len(rows) != 1:
            return None
        fields = [cell.strip() for cell in rows[0]]
        if (len(fields) == 6 and fields[1] == point and fields[3] == "進行可"
                and all(fields[4:]) and re.fullmatch(r"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}", fields[2])):
            if require_switch_record:
                switches = [[cell.strip() for cell in line.strip().strip("|").split("|")]
                            for line in section if line.startswith("| 上位の扱い |")]
                no_higher_work = switches == [["上位の扱い", "上位なし"]]
                all_waiting = switches and all(
                    len(row) == 5 and row[1] == "外部待ち" and all(row[2:]) for row in switches
                )
                if not (no_higher_work or all_waiting):
                    return None
            return fields[2]
        return None
    return None


def archives_verified(document: str, heading: str) -> bool:
    archives = {}
    for line in record_section(document, heading):
        if not line.startswith(("| iOS |", "| macOS |")):
            continue
        fields = [cell.strip() for cell in line.strip().strip("|").split("|")]
        if len(fields) != 5:
            return False
        platform, build, signing, path, organizer = fields
        path = path.strip("`")
        if (platform in archives or not build or signing != "検証済み" or not organizer
                or not path.startswith("~/Library/Developer/Xcode/Archives/") or not path.endswith(".xcarchive")):
            return False
        archives[platform] = path
    return archives.keys() == {"iOS", "macOS"} and len(set(archives.values())) == 2


def due_rows(record: str, build: int, commits: int, now: datetime,
             read_evidence: Callable[[str], str], overhead: tuple[int, int] = (0, 0), *,
             selecting_work: bool = True, archive_only: bool = False) -> list[tuple[str, str]]:
    """The first recorded boundary per activity is the reviewed migration baseline."""
    rows: dict[str, dict[str, str]] = {name: {} for name in RULES}
    priority_reviews: set[str] = set()
    for line in record.splitlines()[1:]:
        name, point, state, source, heading = line.split("\t")
        if name not in rows or point in rows[name] or state not in {"完了", "指定延期", "未完", "進行中"}:
            raise ValueError("定期作業の重複、種別、状態を確認してください")
        if state == "指定延期" and name != "Xcode":
            raise ValueError("画面確認の延期指定を確認してください")
        if not source.startswith("docs/") or ".." in Path(source).parts or not heading:
            raise ValueError("受入の根拠を指定してください")
        evidence = read_evidence(source)
        if not any(s.lstrip("# ") == heading for s in evidence.splitlines() if s.startswith("#")):
            raise ValueError(f"{name} {point}: 参照先の見出しを確認してください")
        if name == "重要度" and state == "完了" and int(point) >= FIRST_INDEPENDENT_PRIORITY_ROUND:
            review = priority_review_id(evidence, heading, point,
                                        require_switch_record=selecting_work and int(point) >= FIRST_PRIORITY_SWITCH_RECORD)
            if review is None or review in priority_reviews:
                state = "独立着手判定待ち"
            else:
                priority_reviews.add(review)
        if (name == "Archive" and state == "完了" and int(point) >= FIRST_DUAL_PLATFORM_ARCHIVE
                and not archives_verified(evidence, heading)):
            state = "iOS・macOSのArchive記録待ち"
        rows[name][point] = state
    pending = []
    for name, (axis, step) in RULES.items():
        if not rows[name] and name != "小規模バグ":
            raise ValueError(f"{name}: 初回の記録が必要です")
        if axis == "time":
            start = datetime.strptime(min(rows[name]), "%Y%m%d%H").replace(tzinfo=JST)
            if start.hour % resource_check_interval(start):
                raise ValueError("日本時間の資源と費用の節目を指定してください")
            points = []
            point_time = start
            while point_time <= now:
                points.append(point_time.strftime("%Y%m%d%H"))
                point_time += timedelta(hours=resource_check_interval(point_time))
        else:
            start = FIRST_SMALL_BUG_ROUND if name == "小規模バグ" else min(map(int, rows[name]))
            if start % step:
                raise ValueError(f"{name}: 倍数の節目を指定してください")
            limit, cut, excluded = ((build, CUTOVER_BUILD, overhead[0]) if axis == "build"
                                    else (commits, CUTOVER_COMMITS, 0 if name == "全体監査" else overhead[1]))
            points = [str(n) for n in range(start, min(cut, limit) + 1, step)]
            point = next_milestone(name, cut)
            while point <= limit - excluded:
                points.append(str(point))
                point = next_milestone(name, point)
        if rows[name].keys() - set(points):
            raise ValueError(f"{name}: 範囲外の節目です")
        for point in points:
            state = rows[name].get(point, "記録なし")
            if state not in {"完了", "指定延期"}:
                pending.append((f"{name}@{point}", state))
    if sum(state == "進行中" for key, state in pending if not archive_only or key.startswith("Archive@")) > 1:
        raise ValueError("進行中の定期作業は1件にしてください")
    return pending


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--commit", action="store_true")
    parser.add_argument("--explain", action="store_true", help="除外したコミット、対象回、ビルド増分を表示")
    args = parser.parse_args()
    shared = git("rev-parse", "origin/main").strip()
    # Use the actual commit index in the hook; at selection time use shared main.
    ref = "" if args.commit else shared
    @cache
    def read(path: str) -> str:
        return git("show", f"{ref}:{path}")
    versions = set(re.findall(r"CURRENT_PROJECT_VERSION = (\d+);", git("show", f"{shared}:{PROJECT}")))
    if len(versions) != 1:
        raise ValueError("全構成の共通ビルド番号を確認してください")
    if args.commit and LEDGER in git("ls-tree", "--name-only", "HEAD", LEDGER).splitlines():
        def keys(data: str) -> set[tuple[str, ...]]:
            return {tuple(line.split("\t")[:2]) for line in data.splitlines()[1:]}
        if keys(git("show", f"HEAD:{LEDGER}")) - keys(read(LEDGER)):
            raise ValueError("以前の節目の行を保持してください")
    build = int(versions.pop())
    commits = int(git("rev-list", "--first-parent", "--count", shared))
    now = datetime.now(JST)
    overhead = periodic_overhead(shared, explain=args.explain)
    archive_only = archive_only_scope(git("show", f"{shared}:{PERIODIC_SCOPE}"))
    if args.commit:
        archive_only_scope(read(PERIODIC_SCOPE))
    pending = due_rows(read(LEDGER), build, commits, now, read, overhead,
                       selecting_work=not args.commit, archive_only=archive_only)
    mode = os.environ.get("RIDE_WORK", "")
    if archive_only:
        if args.commit and mode.partition("@")[0] in RULES and not mode.startswith("Archive@"):
            print("共有mainの実施範囲では、定期Archiveだけを実施できます。")
            return 1
        if not args.commit:
            print("共有mainの実施範囲では、定期Archive以外は着手保留です。")
            for key, state in pending:
                if not key.startswith("Archive@"):
                    print(key, state, "一時保留")
        pending = [(key, state) for key, state in pending if key.startswith("Archive@")]
    if args.commit:
        if mode in {"", "前件の共有"} and git("diff", "--cached", "--diff-filter=AM", "--name-only", "--", PROJECT):
            print_unshared_build_notice(build, read(PROJECT), overhead[0])
    else:
        print(f"共有main {shared[:12]}（{now:%Y-%m-%d %H:%M} JST）")
        print(*upcoming(build, commits, now, overhead), sep="\n")
        local_project = Path(PROJECT)
        if local_project.is_file():
            print_unshared_build_notice(build, local_project.read_text(), overhead[0])
        print("到来済み・未完:" if pending else "到来済みの未完: なし")
    for key, state in pending:
        print(key, state)
    if not pending:
        return 0
    if args.commit:
        paths = git("diff", "--cached", "--no-renames", "--name-only", "-z").split("\0")[:-1]
        governance = {"AGENTS.md", "CLAUDE.md", ".github/copilot-instructions.md", "docs/development/開発環境.md", LEDGER, ".githooks/pre-commit", ".githooks/prepare-commit-msg", "scripts/check_periodic_work.py",
                      ".githooks/commit-msg", "scripts/tests/test_rule_review_hook.py",
                      "scripts/tests/test_periodic_work.py", "scripts/tests/test_language_lint.py",
                      "scripts/tests/test_security_audit.py"}
        if mode == "文書" and paths and all(p.startswith(("docs/policies/", "docs/backlog/", ".agents/skills/"))
                                           or p in governance for p in paths):
            return 0
        if mode in {key for key, state in pending if state == "進行中"}:
            return 0
        # Closing a round may remove it from the staged ledger. Match its prior active entry.
        if LEDGER in paths and mode:
            previous = git("show", f"HEAD:{LEDGER}").splitlines()[1:]
            if any(f"{r[0]}@{r[1]}" == mode and r[2] == "進行中" for r in (s.split("\t") for s in previous)):
                return 0
        if mode == "前件の共有" and os.environ.get("RIDE_WORK_RECORD") and any(
                p.startswith("docs/development/history/") for p in paths):
            note = os.environ["RIDE_WORK_RECORD"]
            if any(line.startswith("+#") and line.lstrip("+# ") == note for line in
                   git("diff", "--cached", "--unified=0", "--", "docs/development/history/").splitlines()):
                return 0
    print("定期作業が残っています。新規着手は停止します。着手済みの差分は開発方針の「前件の共有」で検証・コミット・pushしてから切り替えてください。")
    return 1


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, subprocess.CalledProcessError, ValueError) as error:
        sys.exit(f"節目を判定できません: {error}")
