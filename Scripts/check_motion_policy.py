#!/usr/bin/env python3
"""动效策略静态闸门。

在编译之前拦下三类问题，避免它们进入 R4 / 材质策略 / 构建流水线：

1. **裸动画参数**：源码中直接书写 `.spring(...)` / `.easeOut(...)` / `.easeInOut(...)`，
   或 `NSAnimationContext` 的 `duration =` 字面量。
   曲线与时长必须统一经 `WorkspaceMotion` 发起。

2. **绕过降级**：含动画的文件若既未引用 `WorkspaceMotion`，也未显式判断
   `reduceMotion`，则该文件的动效在「减少动态效果」开启时不会降级。

3. **裸系统降级来源**：直接读 `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`
   而不经 `WorkspaceEnvironment`。该来源不随 QA 强制模式变化，会让测试行为
   与生产行为分叉。

用法:
    python3 Scripts/check_motion_policy.py [--root <仓库根>] [--verbose]
退出码: 0 = 通过；1 = 存在违规
"""

import argparse
import re
import sys
from pathlib import Path

# --- 裸动画参数 -----------------------------------------------------------
# WorkspaceMotion.swift 自身是基元定义处，允许出现这些 token。
BARE_ANIMATION_PATTERNS = [
    (re.compile(r"\.spring\s*\("), "裸 .spring(...) 曲线"),
    (re.compile(r"\.easeOut\s*\("), "裸 .easeOut(...) 曲线"),
    (re.compile(r"\.easeInOut\s*\("), "裸 .easeInOut(...) 曲线"),
    (re.compile(r"\.linear\s*\("), "裸 .linear(...) 曲线"),
    (re.compile(r"\.smooth\s*\("), "裸 .smooth(...) 曲线"),
    (re.compile(r"\.snappy\s*\("), "裸 .snappy(...) 曲线"),
    (re.compile(r"\.bouncy\s*\("), "裸 .bouncy(...) 曲线"),
    (re.compile(r"\.timingCurve\s*\("), "裸 .timingCurve(...) 曲线"),
    (re.compile(r"ctx\.duration\s*=\s*[0-9]"), "NSAnimationContext 的字面量 duration"),
    (re.compile(r"animation\.duration\s*=\s*[0-9]"), "CAAnimation 的字面量 duration"),
]

# --- 降级相关标记 ---------------------------------------------------------
MOTION_MARKERS = (
    "WorkspaceMotion",
    "reduceMotion",
)

# 裸系统降级来源：必须经 WorkspaceEnvironment（\.workspaceAccessibility）。
BARE_REDUCE_SOURCE = re.compile(
    r"NSWorkspace\.shared\.accessibilityDisplayShouldReduceMotion"
)

# 这些文件是「平台降级来源的定义处」或「纯 AppKit 宿主」，豁免裸来源检查。
BARE_SOURCE_EXEMPT = {
    "WorkspaceEnvironment.swift",   # 定义处
    "WorkspaceMotion.swift",       # 基元定义处
}


def strip_comments_and_strings(text: str) -> str:
    """粗略去掉行注释与块注释，避免注释里的 token 造成误报。"""
    out = []
    i = 0
    n = len(text)
    in_line = False
    in_block = False
    while i < n:
        c = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if in_line:
            if c == "\n":
                in_line = False
                out.append(c)
            i += 1
            continue
        if in_block:
            if c == "*" and nxt == "/":
                in_block = False
                i += 2
                continue
            if c == "\n":
                out.append(c)
            i += 1
            continue
        if c == "/" and nxt == "/":
            in_line = True
            i += 2
            continue
        if c == "/" and nxt == "*":
            in_block = True
            i += 2
            continue
        out.append(c)
        i += 1
    return "".join(out)


def scan(root: Path, verbose: bool) -> list[str]:
    src = root / "Sources" / "Phos"
    if not src.is_dir():
        return [f"找不到源码目录: {src}"]

    violations: list[str] = []

    for path in sorted(src.glob("*.swift")):
        name = path.name
        raw = path.read_text(encoding="utf-8")
        text = strip_comments_and_strings(raw)
        lines = text.splitlines()

        # 1) 裸动画参数
        if name != "WorkspaceMotion.swift":
            for lineno, line in enumerate(lines, start=1):
                for pattern, label in BARE_ANIMATION_PATTERNS:
                    if pattern.search(line):
                        violations.append(
                            f"{name}:{lineno}  {label}：{line.strip()[:110]}"
                        )

        # 2) 含动画但未做降级处理
        has_animation = (
            ".animation(" in text
            or "withAnimation(" in text
            or ".transition(" in text
            or "animateFeedback(" in text
            or "CADisplayLink" in text
            or "CAKeyframeAnimation" in text
            or "NSAnimationContext" in text
        )
        if has_animation:
            joined = "".join(lines)
            if not any(marker in joined for marker in MOTION_MARKERS):
                violations.append(
                    f"{name}  含动画但未引用 WorkspaceMotion / reduceMotion，"
                    f"「减少动态效果」开启时不会降级"
                )

        # 3) 裸系统降级来源
        if name not in BARE_SOURCE_EXEMPT:
            for lineno, line in enumerate(lines, start=1):
                if BARE_REDUCE_SOURCE.search(line):
                    violations.append(
                        f"{name}:{lineno}  裸读 NSWorkspace 降级来源"
                        f"（应经 WorkspaceEnvironment 的 \\.workspaceAccessibility）："
                        f"{line.strip()[:100]}"
                    )

    if verbose:
        for v in violations:
            print("  " + v)
    return violations


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument(
        "--root",
        default=str(Path(__file__).resolve().parent.parent),
        help="仓库根目录（默认取脚本所在目录的上一级）",
    )
    ap.add_argument("--verbose", action="store_true", help="打印每条违规详情")
    args = ap.parse_args()

    root = Path(args.root).resolve()
    violations = scan(root, args.verbose)

    if violations:
        print(f"FAIL motion policy: {len(violations)} violations")
        for v in violations:
            print("  " + v)
        return 1

    print("PASS motion policy: no bare animation parameters, "
          "every animated file handles reduceMotion, "
          "no bare NSWorkspace reduce-motion source.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
