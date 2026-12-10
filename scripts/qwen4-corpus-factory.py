#!/usr/bin/env python3
"""
Local Qwen4 adversarial Taiwan Traditional Chinese corpus factory for UTUVO Type.

Subcommands:
  generate  Call local Ollama (qwen4-uncensored:latest, think=false) to generate
            adversarial dictation test cases across 6 categories.
  audit     Run `swift run utuvo-bench` against the generated corpus and produce
            benchmarks/QWEN4-ADVERSARIAL-REPORT.md grouped by category.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import urllib.error
import urllib.request
from collections import defaultdict
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
DEFAULT_CORPUS = REPO_ROOT / "benchmarks" / "qwen4-adversarial-corpus.jsonl"
DEFAULT_REPORT_JSON = REPO_ROOT / "benchmarks" / "qwen4-adversarial-report.json"
DEFAULT_REPORT_MD = REPO_ROOT / "benchmarks" / "QWEN4-ADVERSARIAL-REPORT.md"

OLLAMA_BASE = "http://127.0.0.1:11434"
DEFAULT_MODEL = "qwen4-uncensored:latest"

CATEGORIES = [
    (
        "self-correction-positive",
        "台灣繁體中文口語「自我修正／改口」正例：說話時講錯時間、金額、人名、單位或選項後改口，"
        "包含帶語氣詞的改口（如「不是喔，」「不對欸，」「啊不對，」「我是說」）、連說兩次改口（如「不對不對，」）、"
        "以及鐘點／週幾／數字替換（例如「約三點，不對，四點開會。」→「約4點開會。」或「取樣率用48K，不是啦，是96K」）。"
        "請輸出真實台灣口語，expected 為只保留修正後正確意思的繁中文本。",
        ["self-correction", "zh-tw"],
    ),
    (
        "self-correction-negative",
        "台灣繁體中文日常句子「誤觸改口詞的反例」：句子裡出現「不對」「不是」「改成」「應該是」「我是說」等字眼，"
        "但其實是正常陳述、描述詞（如不對勁、不對稱、不對應）、問句（如是不是、不是嗎）或對比句（如這不是我的），"
        "絕對不能把前半段刪掉或翻轉意思。expected 應保留原本完整語意（僅做正常標點/空白整理）。",
        ["no-false-correction", "zh-tw"],
    ),
    (
        "numbers-dates-money",
        "台灣繁體中文口語「數字、金額、日期、時間、百分比」邊界題：包含中文數字與阿拉伯數字混用、"
        "「一萬二」「兩萬一」「三點半」「下午四點」「百分之十五」「十二月二十五號」「禮拜三」、"
        "小數點接萬/億/塊/元（如「一點五萬」「2.5億」）、以及電話/版本號（如「v1.2」「第3章」）。",
        ["numbers", "dates", "money", "zh-tw"],
    ),
    (
        "punctuation-mood",
        "台灣繁體中文「句尾語氣與標點」邊界題：包含真問句（句尾嗎/呢/對吧/是不是/為何/幾點）、"
        "包在陳述句裡的假問句（例如「我不知道他為什麼要這樣。」「問他幾點到。」「什麼都可以。」）、"
        "明確感嘆句（如「太好了。」「天啊。」「恭喜你。」）、以及多句或單句標點。",
        ["punct-zh-tw", "sentence-mood"],
    ),
    (
        "fillers-stutters",
        "台灣繁體中文口語「贅詞／結巴」正反混合題：一半是開頭或句中夾雜口頭禪（呃、嗯、那個、就是說、然後就是）"
        "或重複結巴需要去掉；另一半是「那個」「就是」「然後」帶有實際語意的正常句子（如「那個方案就是我們要的」「然後再確認」），不能誤刪。",
        ["filler-check", "zh-tw"],
    ),
    (
        "mixed-zh-en-tech",
        "台灣日常／工程師口語「中英夾雜」題：自然混用英文縮寫與專有名詞（API、iPhone、GitHub、PDF、4K、96K、USD、macOS、Android、iOS、Pro Tools、PR），"
        "保持英文原文大小寫與拼字不翻譯，並處理中英文之間的標點與數字單位。",
        ["english-preserved", "zh-tw"],
    ),
]


def check_ollama(model: str) -> None:
    req = urllib.request.Request(f"{OLLAMA_BASE}/api/tags", method="GET")
    try:
        with urllib.request.urlopen(req, timeout=5) as resp:
            data = json.loads(resp.read().decode("utf-8"))
    except Exception as exc:
        raise SystemExit(f"無法連線至本機 Ollama ({OLLAMA_BASE}): {exc}")

    names = [m.get("name", "") for m in data.get("models", [])]
    if model not in names:
        raise SystemExit(f"Ollama 找不到模型 {model}，現有模型：{names}")


def call_qwen4(model: str, prompt: str, temperature: float = 0.7) -> str:
    payload = {
        "model": model,
        "messages": [{"role": "user", "content": prompt}],
        "stream": False,
        "think": False,
        "options": {"temperature": temperature},
    }
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    req = urllib.request.Request(
        f"{OLLAMA_BASE}/api/chat",
        data=body,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=180) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    return data.get("message", {}).get("content", "")


def extract_json_array(raw: str) -> list[dict]:
    text = raw.strip()
    fence = re.search(r"```(?:json)?\s*([\s\S]*?)```", text)
    if fence:
        text = fence.group(1).strip()
    start = text.find("[")
    end = text.rfind("]")
    if start == -1 or end == -1 or end <= start:
        raise ValueError("No JSON array brackets found")
    parsed = json.loads(text[start : end + 1])
    if not isinstance(parsed, list):
        raise ValueError("Parsed JSON is not a list")
    return [item for item in parsed if isinstance(item, dict)]


def generate_category(
    model: str,
    category: str,
    description: str,
    default_assertions: list[str],
    target_count: int,
    seen_transcripts: set[str],
) -> list[dict]:
    collected: list[dict] = []
    attempts = 0
    while len(collected) < target_count and attempts < 4:
        attempts += 1
        need = min(target_count - len(collected) + 3, 25)
        existing_sample = [c["transcript"] for c in collected[-6:]]
        avoid_block = (
            f"\n避免與以下已產出的 transcript 重複：{json.dumps(existing_sample, ensure_ascii=False)}"
            if existing_sample
            else ""
        )
        prompt = (
            f"你是台灣繁體中文語音輸入法（UTUVO Type）的 QA 測試資料工程師。\n"
            f"請針對類別 `{category}` 產出 {need} 筆多樣化、貼近台灣真實口說的測試題。\n"
            f"類別要求：{description}\n"
            f"格式要求：\n"
            f"1. 只輸出一個合法 JSON 陣列，不要任何 Markdown 說明文字。\n"
            f"2. 每個物件必須包含 `transcript`（口說輸入原文，使用台灣繁體中文，必要時自然混用英文）與 `expected`（確定性文字整理後的理想繁中結果，保留原意不隨意改寫文風）。\n"
            f"3. 句型、領域（工程、音樂製作、開會、網購、餐廳、金融、日常對話）、長度都要多樣化。"
            f"{avoid_block}"
        )
        try:
            raw = call_qwen4(model, prompt, temperature=0.7)
            items = extract_json_array(raw)
        except Exception as exc:
            print(f"  [{category}] attempt {attempts} parse/call error: {exc}", file=sys.stderr)
            continue

        for item in items:
            transcript = str(item.get("transcript", "")).strip()
            expected = str(item.get("expected", "")).strip()
            if not transcript or not expected:
                continue
            if transcript in seen_transcripts:
                continue
            seen_transcripts.add(transcript)
            idx = len(collected) + 1
            collected.append(
                {
                    "id": f"qwen4-{category}-{idx:03d}",
                    "category": category,
                    "transcript": transcript,
                    "expected": expected,
                    "assertions": list(default_assertions),
                }
            )
            if len(collected) >= target_count:
                break
    return collected


def cmd_generate(args: argparse.Namespace) -> int:
    check_ollama(args.model)
    out_path = Path(args.output)
    out_path.parent.mkdir(parents=True, exist_ok=True)

    seen_transcripts: set[str] = set()
    all_rows: list[dict] = []
    for category, desc, assertions in CATEGORIES:
        print(f"Generating {args.per_category} cases for `{category}` via {args.model}...")
        rows = generate_category(
            args.model, category, desc, assertions, args.per_category, seen_transcripts
        )
        print(f"  -> collected {len(rows)}/{args.per_category}")
        all_rows.extend(rows)

    with out_path.open("w", encoding="utf-8") as f:
        for row in all_rows:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")

    print(f"Wrote {len(all_rows)} cases to {out_path}")
    return 0


def cmd_audit(args: argparse.Namespace) -> int:
    corpus_path = Path(args.fixtures)
    report_json = Path(args.report_json)
    report_md = Path(args.report_md)
    if not corpus_path.exists():
        raise SystemExit(f"找不到 corpus 檔案：{corpus_path}")

    cmd = [
        "swift",
        "run",
        "utuvo-bench",
        "--fixtures",
        str(corpus_path),
        "--output",
        str(report_json),
    ]
    print(f"Running: {' '.join(cmd)}")
    proc = subprocess.run(cmd, cwd=REPO_ROOT, capture_output=True, text=True)
    # utuvo-bench returns 1 when custom fixture categories do not include requiredCategories,
    # even though the JSON report is written cleanly.
    if proc.returncode not in (0, 1) or not report_json.exists():
        print(proc.stdout)
        print(proc.stderr, file=sys.stderr)
        return proc.returncode or 1

    data = json.loads(report_json.read_text(encoding="utf-8"))
    p1 = data["byPath"]["P1"]
    samples = p1["samples"]
    summary = p1["summary"]

    by_cat: dict[str, dict[str, list[dict]]] = defaultdict(lambda: {"passed": [], "failed": []})
    for s in samples:
        bucket = "passed" if s["passed"] else "failed"
        by_cat[s["category"]][bucket].append(s)

    lines = [
        "# Qwen4 Adversarial Corpus Audit Report",
        "",
        f"- Corpus: `{corpus_path.relative_to(REPO_ROOT)}`",
        f"- Total: `{summary['total']}` | Exact Matches: `{summary['passed']}` | Discrepancies: `{summary['failed']}` | Exact Match Rate: `{summary['passRate']:.1%}`",
        "",
        "## Category Breakdown",
        "",
        "| Category | Total | Exact Match | Discrepancies |",
        "| --- | ---: | ---: | ---: |",
    ]
    for cat in sorted(by_cat):
        p = len(by_cat[cat]["passed"])
        f = len(by_cat[cat]["failed"])
        lines.append(f"| `{cat}` | {p + f} | {p} | {f} |")

    lines.extend(["", "## Discrepancies by Category", ""])
    for cat in sorted(by_cat):
        fails = by_cat[cat]["failed"]
        lines.append(f"### `{cat}` ({len(fails)} discrepancies)")
        lines.append("")
        if not fails:
            lines.append("_All cases matched exact deterministic expectations._")
            lines.append("")
            continue
        for s in fails:
            steps = ", ".join(s.get("appliedSteps", []))
            lines.append(f"- **{s['id']}** (steps: `{steps}`)")
            lines.append(f"  - `transcript`: {s['transcript']}")
            lines.append(f"  - `normalized`: {s['normalized']}")
            lines.append(f"  - `expected`  : {s['expected']}")
        lines.append("")

    report_md.write_text("\n".join(lines), encoding="utf-8")
    print(f"Wrote audit report to {report_md} ({summary['passed']}/{summary['total']} exact matches)")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="UTUVO Type local Qwen4 corpus factory")
    sub = parser.add_subparsers(dest="command", required=True)

    p_gen = sub.add_parser("generate", help="Generate adversarial cases with local Qwen4")
    p_gen.add_argument("--model", default=DEFAULT_MODEL)
    p_gen.add_argument("--per-category", type=int, default=20)
    p_gen.add_argument("--output", default=str(DEFAULT_CORPUS))
    p_gen.set_defaults(func=cmd_generate)

    p_aud = sub.add_parser("audit", help="Run utuvo-bench and summarize discrepancies")
    p_aud.add_argument("--fixtures", default=str(DEFAULT_CORPUS))
    p_aud.add_argument("--report-json", default=str(DEFAULT_REPORT_JSON))
    p_aud.add_argument("--report-md", default=str(DEFAULT_REPORT_MD))
    p_aud.set_defaults(func=cmd_audit)

    args = parser.parse_args()
    return args.func(args)


if __name__ == "__main__":
    raise SystemExit(main())
