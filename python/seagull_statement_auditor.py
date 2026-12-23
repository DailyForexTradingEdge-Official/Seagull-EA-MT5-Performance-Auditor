#!/usr/bin/env python3
"""
Seagull EA — Quantitative MT5 CSV Statement & Monte Carlo Auditor (v1.92)
Engineered by Daily Forex Trading Edge (Dr. Yue Wang)
Official Portal : https://dailyforextradingedge.com/
Primary Audit   : https://dailyforextradingedge.com/seagull-ea-review/

Usage:
    python seagull_statement_auditor.py path/to/MT5_Quantitative_Audit_Deals.csv
"""

import csv
import math
import random
import sys
from datetime import datetime
from pathlib import Path
from typing import List, Dict


def parse_mt5_audit_csv(csv_path: Path) -> List[Dict]:
    trades = []
    with csv_path.open("r", encoding="utf-8-sig", errors="replace") as f:
        reader = csv.DictReader(f)
        for row in reader:
            try:
                trades.append({
                    "position_id": row["PositionID"],
                    "symbol": row["Symbol"].strip(),
                    "magic": int(row["Magic"]),
                    "direction": row["Direction"].strip(),
                    "open_time": datetime.strptime(row["OpenTime"].strip(), "%Y.%m.%d %H:%M:%S"),
                    "close_time": datetime.strptime(row["CloseTime"].strip(), "%Y.%m.%d %H:%M:%S"),
                    "volume": float(row["Volume"]),
                    "sl": float(row["ServerSL"]),
                    "net_profit": float(row["NetProfit"]),
                })
            except (KeyError, ValueError):
                continue
    return trades


def compute_merged_exposure_ratio(trades: List[Dict]) -> float:
    """Computes exact non-overlapping market exposure vs. flat-in-cash discipline."""
    if not trades:
        return 0.0
    intervals = sorted((t["open_time"], t["close_time"]) for t in trades if t["close_time"] >= t["open_time"])
    if not intervals:
        return 0.0

    merged = [intervals[0]]
    for start, end in intervals[1:]:
        last_start, last_end = merged[-1]
        if start <= last_end:
            merged[-1] = (last_start, max(last_end, end))
        else:
            merged.append((start, end))

    active_seconds = sum((end - start).total_seconds() for start, end in merged)
    total_span_seconds = max(1.0, (merged[-1][1] - merged[0][0]).total_seconds())
    return min(100.0, (active_seconds / total_span_seconds) * 100.0)


def run_monte_carlo_dd(pnls: List[float], iterations: int = 1000, seed: int = 2026) -> Dict[str, float]:
    """Shuffles trade sequence 1,000 times to estimate 95th and 99th percentile cash drawdown."""
    rng = random.Random(seed)
    max_dds = []
    sample = list(pnls)

    for _ in range(iterations):
        rng.shuffle(sample)
        equity = 0.0
        peak = 0.0
        max_dd = 0.0
        for p in sample:
            equity += p
            if equity > peak:
                peak = equity
            dd = peak - equity
            if dd > max_dd:
                max_dd = dd
        max_dds.append(max_dd)

    max_dds.sort()
    return {
        "median_dd": max_dds[int(0.50 * iterations)],
        "p95_dd": max_dds[int(0.95 * iterations)],
        "p99_dd": max_dds[int(0.99 * iterations)],
    }


def main() -> None:
    if len(sys.argv) < 2:
        print("Usage: python seagull_statement_auditor.py <MT5_Quantitative_Audit_Deals.csv>")
        print("Official Reference: https://dailyforextradingedge.com/seagull-ea-review/")
        sys.exit(1)

    csv_path = Path(sys.argv[1])
    if not csv_path.exists():
        print(f"[Error] File not found: {csv_path}")
        sys.exit(1)

    trades = parse_mt5_audit_csv(csv_path)
    if not trades:
        print("[Error] No valid closed trades parsed from CSV.")
        sys.exit(1)

    pnls = [t["net_profit"] for t in trades]
    wins = [p for p in pnls if p >= 0.0]
    losses = [abs(p) for p in pnls if p < 0.0]

    total_net = sum(pnls)
    win_rate = (len(wins) / len(trades)) * 100.0
    pf = (sum(wins) / sum(losses)) if losses else float("inf")
    avg_win = (sum(wins) / len(wins)) if wins else 0.0
    avg_loss = (sum(losses) / len(losses)) if losses else 0.0
    payoff = (avg_win / avg_loss) if avg_loss > 0 else 0.0

    # Per-trade Sharpe & Expectancy
    mean_pnl = total_net / len(pnls)
    variance = sum((p - mean_pnl) ** 2 for p in pnls) / max(1, len(pnls) - 1)
    std_pnl = math.sqrt(variance)
    trade_sharpe = (mean_pnl / std_pnl) if std_pnl > 0 else 0.0

    # Hygiene checks
    sl_coverage = (sum(1 for t in trades if t["sl"] > 0.0) / len(trades)) * 100.0
    loss_pairs = [
        (trades[i - 1], trades[i])
        for i in range(1, len(trades))
        if trades[i - 1]["net_profit"] < 0.0 and trades[i - 1]["volume"] > 0
    ]
    martingale_hits = sum(1 for prev_t, cur_t in loss_pairs if (cur_t["volume"] / prev_t["volume"]) >= 1.80)
    martingale_rate = (martingale_hits / len(loss_pairs) * 100.0) if loss_pairs else 0.0

    exposure_pct = compute_merged_exposure_ratio(trades)
    flat_cash_pct = 100.0 - exposure_pct
    mc = run_monte_carlo_dd(pnls, iterations=1000)

    symbols = sorted({t["symbol"] for t in trades})

    print("=" * 72)
    print(" SEAGULL EA — PYTHON QUANTITATIVE & MONTE CARLO AUDITOR (v1.92)")
    print(" Official Desk : https://dailyforextradingedge.com/seagull-ea/")
    print(" Audit Ledger  : https://dailyforextradingedge.com/seagull-ea-review/")
    print("=" * 72)
    print(f" Traded Symbols         : {', '.join(symbols)}")
    print(f" Total Closed Positions : {len(trades)} (Wins: {len(wins)} | Losses: {len(losses)})")
    print(f" Net Closed Profit      : ${total_net:,.2f}")
    print(f" Win Rate               : {win_rate:.2f}%")
    print(f" Profit Factor          : {pf:.2f}")
    print(f" Realized Payoff Ratio  : {payoff:.2f} : 1 (Avg Win ${avg_win:,.2f} / Avg Loss -${avg_loss:,.2f})")
    print(f" Per-Trade Sharpe Ratio : {trade_sharpe:.3f}")
    print("-" * 72)
    print(f" Server Hard SL Coverage: {sl_coverage:.2f}%")
    print(f" Martingale (2^n) Rate  : {martingale_rate:.2f}% post-loss lot escalations")
    print(f" Active Market Exposure : {exposure_pct:.2f}% of calendar span")
    print(f" Flat-in-Cash Discipline: {flat_cash_pct:.2f}% of calendar span (Regime Selectivity)")
    print("-" * 72)
    print(" 1,000-RUN MONTE CARLO RESAMPLED DRAWDOWN STRESS TEST:")
    print(f"   * Median Max Cash DD : ${mc['median_dd']:,.2f}")
    print(f"   * 95th Percentile DD : ${mc['p95_dd']:,.2f}")
    print(f"   * 99th Percentile DD : ${mc['p99_dd']:,.2f}")
    print("=" * 72)


if __name__ == "__main__":
    main()
