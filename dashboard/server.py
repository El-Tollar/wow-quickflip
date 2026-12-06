#!/usr/bin/env python3
"""QuickFlip Web Dashboard — Local analytics server for WoW QuickFlip SavedVariables."""

from __future__ import annotations

import argparse
import bisect
import glob
import json
import math
import mimetypes
import os
import re
import sys
import time
import urllib.parse
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any

STATIC_DIR = Path(__file__).resolve().parent / "static"
REPO_ROOT = Path(__file__).resolve().parent.parent


def detect_default_wow_dir() -> str:
    env_dir = os.environ.get("QUICKFLIP_WOW_DIR")
    if env_dir and os.path.isdir(env_dir):
        return env_dir
    # Auto-detect when placed inside <WoW>/_forever_/Interface/AddOns/QuickFlip/dashboard/
    parents = Path(__file__).resolve().parents
    if len(parents) >= 5 and (parents[4] / "WTF").is_dir():
        return str(parents[4])
    for drive in ("C:", "D:", "E:", "F:", "G:"):
        for sub in (
            "World of Warcraft\\_forever_",
            "Program Files (x86)\\World of Warcraft\\_forever_",
            "Program Files\\World of Warcraft\\_forever_",
            "Games\\World of Warcraft\\_forever_",
        ):
            cand = f"{drive}\\{sub}"
            if os.path.isdir(os.path.join(cand, "WTF")):
                return cand
    return r"E:\World of Warcraft\_forever_"


DEFAULT_WOW_DIR = detect_default_wow_dir()

# ---------------------------------------------------------------------------
# Fast Lua SavedVariables Parser
# ---------------------------------------------------------------------------
BS = "\\"
STR_PAT = r'"(?:[^"\\]|\\.)*"'
TOK_RE = re.compile(
    r"\s*(?:(--[^\n]*)|(\{)|(\})|(\[)|(\])|(=)|(,)|("
    + STR_PAT
    + r")|(-?(?:\d+\.?\d*(?:e[-+]?\d+)?|inf|nan))|(true|false|nil)|([A-Za-z_]\w*))",
    re.S,
)

ESC_MAP = {'"': '"', "\\": "\\", "n": "\n", "r": "\r", "t": "\t"}


def unescape_lua_str(raw: str) -> str:
    inner = raw[1:-1]
    if "\\" not in inner:
        return inner
    return re.sub(r"\\(.)", lambda m: ESC_MAP.get(m.group(1), m.group(1)), inner)


def parse_lua_savedvars(text: str) -> dict[str, Any]:
    """Parse a WoW SavedVariables Lua file containing one or more global assignments."""
    pos = 0
    length = len(text)

    def nxt():
        nonlocal pos
        while pos < length:
            m = TOK_RE.match(text, pos)
            if not m:
                if not text[pos:].strip():
                    pos = length
                    return None
                snippet = text[pos : pos + 60]
                raise ValueError(f"Lua parse error at byte {pos}: {snippet!r}")
            pos = m.end()
            if not m.group(1):  # skip comments
                return m
        return None

    def peek():
        nonlocal pos
        saved = pos
        m = nxt()
        pos = saved
        return m

    def parse_val():
        m = nxt()
        if m is None:
            raise ValueError("Unexpected EOF while parsing value")
        if m.group(2):  # '{'
            d: dict[Any, Any] = {}
            idx = 1
            while True:
                m2 = peek()
                if m2 is None:
                    break
                if m2.group(3):  # '}'
                    nxt()
                    break
                if m2.group(4):  # '['
                    nxt()
                    k = parse_val()
                    nxt()  # ']'
                    nxt()  # '='
                    d[k] = parse_val()
                else:
                    # Could be `ident = val` or positional `val`
                    if m2.group(11):
                        save_pos = pos
                        ident_tok = nxt()
                        eq_tok = peek()
                        if eq_tok and eq_tok.group(6):  # '='
                            nxt()
                            d[ident_tok.group(11)] = parse_val()
                        else:
                            pos = save_pos
                            d[idx] = parse_val()
                            idx += 1
                    else:
                        d[idx] = parse_val()
                        idx += 1
                m3 = peek()
                if m3 and m3.group(7):  # ','
                    nxt()
            return d
        if m.group(8):
            return unescape_lua_str(m.group(8))
        if m.group(9):
            t = m.group(9)
            return float(t) if ("." in t or "e" in t or "n" in t) else int(t)
        if m.group(10):
            return {"true": True, "false": False, "nil": None}[m.group(10)]
        raise ValueError(f"Unexpected token {m.group(0)!r} at {pos}")

    out: dict[str, Any] = {}
    while True:
        m = peek()
        if m is None:
            break
        if m.group(11):
            var_name = nxt().group(11)
            eq = nxt()
            if eq and eq.group(6):
                out[var_name] = parse_val()
        else:
            nxt()
    return out


def lua_list(tbl: Any) -> list[Any]:
    """Convert a parsed Lua sequence table {1: a, 2: b, ...} into a Python list."""
    if not isinstance(tbl, dict) or not tbl:
        return []
    int_keys = sorted(k for k in tbl.keys() if isinstance(k, int))
    return [tbl[k] for k in int_keys]


def median(values: list[float]) -> float | None:
    if not values:
        return None
    s = sorted(values)
    n = len(s)
    mid = n // 2
    return float(s[mid]) if n % 2 == 1 else (s[mid - 1] + s[mid]) / 2.0


# ---------------------------------------------------------------------------
# GoodScore replication (exact match with Core.lua GoodScore)
# ---------------------------------------------------------------------------
DUR_HOURS = {1: 2, 2: 8, 3: 24}


def compute_good_profile(
    name: str,
    item_id: int | None,
    r: dict[str, Any] | None,
    bans: dict[Any, Any],
    settings: dict[str, Any],
    now_ts: float,
) -> dict[str, Any]:
    is_banned = (item_id is not None and item_id in bans) or (name.lower() in bans)
    if r is None:
        return {
            "score": 60,
            "tier": "banned" if is_banned else "probe",
            "sizeMultPct": 0 if is_banned else 35,
            "extraMarginPct": 0.0,
            "coolHours": None,
            "decayed": None,
        }

    rec_fields = ["posts", "posted", "hours", "sold", "sales", "secs", "profit", "cost", "expired", "depLost", "postVal"]
    decayed = {k: float(r.get(k) or 0.0) for k in rec_fields}
    last_t = float(r.get("t") or now_ts)
    if now_ts - last_t > 3600:
        fade = 0.5 ** ((now_ts - last_t) / (7 * 86400))
        for k in rec_fields:
            decayed[k] *= fade

    raw_posts = int(r.get("rawPosts") or math.ceil(decayed["posts"] - 0.05))
    raw_sold = int(r.get("rawSold") or round(decayed["sold"]))
    dry_posts = int(r.get("dryPosts") or 0)
    raw_exp = int(r.get("rawExp") or round(decayed["expired"]))

    eff_posts = max(decayed["posts"], min(4.0, float(raw_posts)))
    sell_hours = float(settings.get("sellHours", 8))
    sold_per_hour = decayed["sold"] / decayed["hours"] if decayed["hours"] > 0 else 0.0
    decayed["soldPerHour"] = sold_per_hour
    decayed["typicalHours"] = (decayed["secs"] / decayed["sales"] / 3600.0) if decayed["sales"] >= 0.5 else None

    if eff_posts < 0.5:
        score = 60
    else:
        posts = max(1.0, decayed["posts"] or 1.0)
        mode = int(settings.get("mode", 1))
        flush_h = float(DUR_HOURS.get(mode, 2))
        lot = decayed["posted"] / posts
        demand = min(1.0, sold_per_hour * sell_hours / max(1.0, lot))

        speed = 0.0
        if decayed["sales"] >= 0.5:
            h = decayed["secs"] / decayed["sales"] / 3600.0
            speed = max(0.0, min(1.0, 1.0 - (h - flush_h) / max(flush_h, 12.0 - flush_h)))
        elif decayed["sold"] > 0:
            speed = 0.5

        dep_lost = decayed["depLost"]
        avg_lot_val = (decayed["postVal"] / posts) if decayed["postVal"] > 0 else max(1.0, decayed["cost"] or 10000.0)
        profit_score = 0.30
        if decayed["sold"] > 0 and decayed["cost"] > 0:
            m = (decayed["profit"] - dep_lost) / decayed["cost"]
            if m >= 0:
                profit_score = 0.5 + min(0.5, (m / 0.05) * 0.5)
            else:
                profit_score = 0.5 + max(-0.5, (m / 0.10) * 0.5)
        elif dep_lost > 0:
            bleed = dep_lost / max(1.0, avg_lot_val)
            profit_score = max(0.0, 0.35 - min(0.35, (bleed / 0.08) * 0.35))

        exp_rate = min(1.0, decayed["expired"] / posts)
        dep_drag = min(1.0, (dep_lost / max(1.0, avg_lot_val)) / 0.06)
        expiry = 1.0 - (0.35 * exp_rate + 0.65 * dep_drag)

        w_demand = float(settings.get("wDemand", 40))
        w_speed = float(settings.get("wSpeed", 25))
        w_profit = float(settings.get("wProfit", 25))
        w_expiry = float(settings.get("wExpiry", 10))
        wsum = max(1.0, w_demand + w_speed + w_profit + w_expiry)
        raw = (demand * w_demand + speed * w_speed + profit_score * w_profit + expiry * w_expiry) / wsum
        trust = eff_posts / (eff_posts + 4.0)
        score = int(math.floor((0.6 * (1.0 - trust) + raw * trust) * 100.0 + 0.5))

    if is_banned:
        return {
            "score": score,
            "tier": "banned",
            "sizeMultPct": 0,
            "extraMarginPct": 0.0,
            "coolHours": None,
            "rawPosts": raw_posts,
            "rawSold": raw_sold,
            "dryPosts": dry_posts,
            "rawExp": raw_exp,
            "depLost": round(decayed["depLost"]),
            "decayed": decayed,
        }

    score_min = float(settings.get("scoreMin", 40))
    cool_until = float(r.get("coolUntil") or 0)
    if cool_until <= now_ts:
        net_loss = decayed["profit"] <= decayed["depLost"]
        min_dry = 3 if decayed["depLost"] >= 50 else 5
        last_cool_exp = int(r.get("lastCoolExp") or 0)
        last_cool_post = int(r.get("lastCoolPost") or 0)
        trigger_exp = dry_posts >= min_dry and raw_exp >= 2 and raw_exp > last_cool_exp
        trigger_dry = dry_posts >= (min_dry + 1) and score < score_min and raw_posts >= last_cool_post + 2
        if net_loss and (raw_sold == 0 or score < score_min) and (trigger_exp or trigger_dry):
            hits = int(r.get("coolHits") or 0) + 1
            hrs = 18 if hits == 1 else (48 if hits == 2 else 96)
            last_post_ts = float(r.get("lastPost") or now_ts)
            cool_until = max(last_post_ts, now_ts - 3600) + hrs * 3600

    if cool_until > now_ts:
        left_h = round(max(0.1, (cool_until - now_ts) / 3600.0), 1)
        return {
            "score": score,
            "tier": "cooldown",
            "sizeMultPct": 0,
            "extraMarginPct": 15.0,
            "coolHours": left_h,
            "rawPosts": raw_posts,
            "rawSold": raw_sold,
            "dryPosts": dry_posts,
            "rawExp": raw_exp,
            "depLost": round(decayed["depLost"]),
            "decayed": decayed,
        }

    extra = min(18.0, (60.0 - score) * 0.45) if score < 60 else 0.0
    if dry_posts >= 2:
        extra = max(extra, min(15.0, (dry_posts - 1) * 4.0))
    extra = round(extra, 1)

    if raw_sold <= 0:
        tier = "probe"
        mult = 0.25 if raw_posts >= 1 else 0.35
    elif score >= 78 and raw_posts >= 2 and decayed["posted"] > 0 and (decayed["sold"] / decayed["posted"]) >= 0.75:
        tier = "boost"
        mult = 1.30
    elif score < 55 or dry_posts >= 2:
        tier = "cautious"
        mult = 0.20 + min(1.0, max(0.0, (score - 35.0) / 20.0)) * 0.50
    else:
        tier = "cruise"
        mult = 0.75 + ((score - 55.0) / 23.0) * 0.30

    return {
        "score": score,
        "tier": tier,
        "sizeMultPct": int(round(mult * 100)),
        "extraMarginPct": extra,
        "coolHours": None,
        "rawPosts": raw_posts,
        "rawSold": raw_sold,
        "dryPosts": dry_posts,
        "rawExp": raw_exp,
        "depLost": round(decayed["depLost"]),
        "decayed": decayed,
    }


# ---------------------------------------------------------------------------
# Data Store & Analytics Builder
# ---------------------------------------------------------------------------
class QuickFlipStore:
    def __init__(self, wow_dir: str, explicit_file: str | None = None):
        self.wow_dir = wow_dir
        self.explicit_file = explicit_file
        self._cache_key: tuple[str, float, int] | None = None
        self._parsed_db: dict[str, Any] = {}
        self._item_names: dict[int, str] = {}
        self._seed_names: dict[int, str] = self._load_seed_vendor_names()

    def _load_seed_vendor_names(self) -> dict[int, str]:
        names: dict[int, str] = {}
        candidates = [
            REPO_ROOT / "SeedData.lua",
            Path(self.wow_dir) / "Interface" / "AddOns" / "QuickFlip" / "SeedData.lua",
        ]
        pat = re.compile(r'V\[(\d+)\]\s*=\s*\{[^}]*name\s*=\s*"([^"]+)"')
        for p in candidates:
            if p.is_file():
                try:
                    txt = p.read_text(encoding="utf-8", errors="replace")
                    for m in pat.finditer(txt):
                        names[int(m.group(1))] = m.group(2)
                    break
                except OSError:
                    pass
        return names

    def discover_files(self) -> list[dict[str, Any]]:
        if self.explicit_file:
            p = Path(self.explicit_file)
            if p.is_file():
                st = p.stat()
                return [{"account": "Custom", "path": str(p), "mtime": st.st_mtime, "size": st.st_size}]
            return []

        pattern = os.path.join(self.wow_dir, "WTF", "Account", "*", "SavedVariables", "QuickFlip.lua")
        found = []
        for path_str in glob.glob(pattern):
            p = Path(path_str)
            try:
                st = p.stat()
                account = p.parent.parent.name
                found.append({"account": account, "path": str(p), "mtime": st.st_mtime, "size": st.st_size})
            except OSError:
                continue
        found.sort(key=lambda x: x["mtime"], reverse=True)
        return found

    def get_active_file(self, account: str | None = None) -> dict[str, Any] | None:
        files = self.discover_files()
        if not files:
            return None
        if account:
            for f in files:
                if f["account"] == account:
                    return f
        return files[0]

    def load_db(self, account: str | None = None) -> tuple[dict[str, Any], dict[str, Any]]:
        info = self.get_active_file(account)
        if not info:
            return {}, {"error": "Aucun fichier QuickFlip.lua trouvé."}

        key = (info["path"], info["mtime"], info["size"])
        if self._cache_key != key:
            raw = Path(info["path"]).read_text(encoding="utf-8", errors="replace")
            parsed = parse_lua_savedvars(raw)
            self._parsed_db = parsed.get("QuickFlipDB") or {}
            self._item_names = self._extract_item_names(self._parsed_db)
            self._cache_key = key
        return self._parsed_db, info

    def _extract_item_names(self, db: dict[str, Any]) -> dict[int, str]:
        names = dict(self._seed_names)
        for _, vmap in (db.get("vendors") or {}).items():
            if isinstance(vmap, dict):
                for iid, v in vmap.items():
                    if isinstance(iid, int) and isinstance(v, dict) and v.get("name"):
                        names[iid] = str(v["name"])
        for _, ch in (db.get("chars") or {}).items():
            if not isinstance(ch, dict):
                continue
            for iid, p in (ch.get("pos") or {}).items():
                if isinstance(iid, int) and isinstance(p, dict) and p.get("name"):
                    names[iid] = str(p["name"])
            for iid, npc in (ch.get("npcArm") or {}).items():
                if isinstance(iid, int) and isinstance(npc, dict) and npc.get("name"):
                    names[iid] = str(npc["name"])
            for iid, vd in (ch.get("vendor") or {}).items():
                if isinstance(iid, int) and isinstance(vd, dict) and vd.get("name"):
                    names[iid] = str(vd["name"])
            for sig in lua_list(ch.get("signals")):
                if isinstance(sig, dict) and isinstance(sig.get("id"), int) and sig.get("name"):
                    names[sig["id"]] = str(sig["name"])
        return names

    def build_dashboard_payload(self, account: str | None = None, char_key: str | None = None) -> dict[str, Any]:
        db, file_info = self.load_db(account)
        if not db:
            return {"ok": False, "error": file_info.get("error", "Données introuvables"), "accounts": []}

        accounts = self.discover_files()
        settings = db.get("settings") if isinstance(db.get("settings"), dict) else {}
        cut_pct = float(settings.get("cut", 5))
        cut_k = 1.0 - cut_pct / 100.0
        markup_pct = float(settings.get("markup", 10))

        chars_dict = db.get("chars") if isinstance(db.get("chars"), dict) else {}
        char_names = sorted(chars_dict.keys())
        if not char_names:
            return {"ok": False, "error": "Aucun personnage trouvé dans QuickFlipDB.", "accounts": accounts}

        # Pick character with most activity by default
        if not char_key or char_key not in chars_dict:
            char_key = max(
                char_names,
                key=lambda k: len(chars_dict[k].get("ledger") or {}) + len(chars_dict[k].get("pos") or {}),
            )

        me = chars_dict[char_key]
        # Reference clock: use the latest timestamp in the file or file mtime (handles server/client clock seamlessly)
        raw_ledger = lua_list(me.get("ledger"))
        latest_ts = max(
            [int(file_info["mtime"])]
            + [int(e.get(1) or 0) for e in raw_ledger if isinstance(e, dict)]
        )
        now_ts = latest_ts

        # Midnight relative to latest_ts local date
        lt = time.localtime(now_ts)
        midnight_ts = now_ts - (lt.tm_hour * 3600 + lt.tm_min * 60 + lt.tm_sec)

        # Latest market price per item (across factions, prefer Horde)
        hist_by_faction = db.get("hist") if isinstance(db.get("hist"), dict) else {}
        active_faction = "Horde" if "Horde" in hist_by_faction else (next(iter(hist_by_faction.keys()), "Horde"))
        f_hist = hist_by_faction.get(active_faction) if isinstance(hist_by_faction.get(active_faction), dict) else {}

        latest_market: dict[int, dict[str, Any]] = {}
        name_to_id: dict[str, int] = {v: k for k, v in self._item_names.items()}

        for iid, h in f_hist.items():
            if not isinstance(iid, int) or not isinstance(h, dict):
                continue
            ts_map = h.get("t") or {}
            n = len(ts_map)
            if n > 0:
                lo_map = h.get("lo") or {}
                hi_map = h.get("hi") or {}
                q_map = h.get("q") or {}
                s_map = h.get("s") or {}
                # Sum 24h sold volume & compute 24h / 72h medians for realistic valuation
                t_last = ts_map.get(n, 0)
                cut_24h = t_last - 86400
                cut_72h = t_last - 3 * 86400
                sold_24h = 0
                lo_24h = None
                hi_24h = None
                mids_24h: list[float] = []
                mids_72h: list[float] = []
                for i in range(n, 0, -1):
                    ti = ts_map.get(i, 0)
                    if ti < cut_72h:
                        break
                    loi = int(lo_map.get(i) or 0)
                    hii = int(hi_map.get(i) or 0)
                    mid_i = (loi + hii) * 0.5
                    mids_72h.append(mid_i)
                    if ti >= cut_24h:
                        sold_24h += int(s_map.get(i) or 0)
                        mids_24h.append(mid_i)
                        lo_24h = loi if lo_24h is None else min(lo_24h, loi)
                        hi_24h = hii if hi_24h is None else max(hi_24h, hii)
                med_24 = median(mids_24h)
                med_72 = median(mids_72h)
                latest_market[iid] = {
                    "id": iid,
                    "name": self._item_names.get(iid, f"Objet #{iid}"),
                    "hasName": iid in self._item_names,
                    "lastAt": t_last,
                    "minPrice": int(lo_map.get(n) or 0),
                    "maxPrice": int(hi_map.get(n) or 0),
                    "listed": int(q_map.get(n) or 0),
                    "buckets": n,
                    "sold24h": sold_24h,
                    "lo24h": lo_24h,
                    "hi24h": hi_24h,
                    "med24h": round(med_24) if med_24 is not None else None,
                    "med72h": round(med_72) if med_72 is not None else None,
                }

        # 1. Ledger processing, cumulative profit curve & daily buckets
        ledger_rows: list[dict[str, Any]] = []
        profit_curve: list[dict[str, Any]] = []
        daily_map: dict[str, dict[str, Any]] = {}
        hourly_profit = [0] * 24
        by_good_net: dict[str, dict[str, Any]] = {}

        running_profit = 0
        period_stats = {
            "today": {"cutoff": midnight_ts, "buys": 0, "buyUnits": 0, "spent": 0, "sales": 0, "saleUnits": 0, "income": 0, "posts": 0, "deposits": 0, "profit": 0, "vendProfit": 0},
            "d7": {"cutoff": now_ts - 7 * 86400, "buys": 0, "buyUnits": 0, "spent": 0, "sales": 0, "saleUnits": 0, "income": 0, "posts": 0, "deposits": 0, "profit": 0, "vendProfit": 0},
            "all": {"cutoff": 0, "buys": 0, "buyUnits": 0, "spent": 0, "sales": 0, "saleUnits": 0, "income": 0, "posts": 0, "deposits": 0, "profit": 0, "vendProfit": 0},
        }

        for idx, e in enumerate(raw_ledger):
            if not isinstance(e, dict):
                continue
            t = int(e.get(1) or 0)
            kind = str(e.get(2) or "?")
            name = str(e.get(3) or "?")
            qty = int(e.get(4) or 0)
            gold = int(e.get(5) or 0)
            prof_raw = e.get(6)
            has_profit = prof_raw is not False and prof_raw is not None
            prof = int(prof_raw) if has_profit else 0
            unit_raw = e.get(7)
            unit_price = int(unit_raw) if (unit_raw is not False and unit_raw is not None) else None
            sold_at_raw = e.get(8)
            sold_at = int(sold_at_raw) if (sold_at_raw is not False and sold_at_raw is not None) else None

            day_key = time.strftime("%Y-%m-%d", time.localtime(t)) if t > 0 else "Unknown"
            d_entry = daily_map.setdefault(
                day_key,
                {"date": day_key, "profit": 0, "spent": 0, "income": 0, "deposits": 0, "sales": 0, "buys": 0, "posts": 0},
            )

            is_buy = kind in ("buy", "buy (found in the mail)", "buy (npc)", "vendor buy")
            is_post = kind in ("post", "deposit")
            is_sale = kind in ("sale", "sale to vendor") or kind.startswith("sale (booked")
            is_vend_sale = kind == "vendor sale"

            if is_buy:
                d_entry["buys"] += 1
                d_entry["spent"] += -gold
            elif is_post:
                d_entry["posts"] += 1
                d_entry["deposits"] += -gold
            elif is_sale:
                d_entry["sales"] += 1
                d_entry["income"] += gold
            elif is_vend_sale:
                d_entry["sales"] += 1
                d_entry["income"] += gold

            if has_profit:
                running_profit += prof
                d_entry["profit"] += prof
                if t > 0:
                    hr = time.localtime(t).tm_hour
                    hourly_profit[hr] += prof
                profit_curve.append(
                    {
                        "t": t,
                        "cum": running_profit,
                        "delta": prof,
                        "kind": kind,
                        "name": name,
                        "qty": qty,
                    }
                )

                g = by_good_net.setdefault(
                    name,
                    {
                        "name": name,
                        "id": name_to_id.get(name),
                        "netProfit": 0,
                        "grossSaleProfit": 0,
                        "depositsPaid": 0,
                        "spent": 0,
                        "income": 0,
                        "unitsBought": 0,
                        "unitsSold": 0,
                        "posts": 0,
                        "salesCount": 0,
                    },
                )
                g["netProfit"] += prof
                if is_post:
                    g["depositsPaid"] += -prof
                    g["posts"] += 1
                elif is_sale or is_vend_sale:
                    g["grossSaleProfit"] += prof
                    g["income"] += gold
                    g["unitsSold"] += qty
                    g["salesCount"] += 1

            if is_buy:
                g = by_good_net.setdefault(
                    name,
                    {
                        "name": name,
                        "id": name_to_id.get(name),
                        "netProfit": 0,
                        "grossSaleProfit": 0,
                        "depositsPaid": 0,
                        "spent": 0,
                        "income": 0,
                        "unitsBought": 0,
                        "unitsSold": 0,
                        "posts": 0,
                        "salesCount": 0,
                    },
                )
                g["spent"] += -gold
                g["unitsBought"] += qty

            for pstat in period_stats.values():
                if t >= pstat["cutoff"]:
                    if is_buy and kind != "vendor buy":
                        pstat["buys"] += 1
                        pstat["buyUnits"] += qty
                        pstat["spent"] += -gold
                    elif is_post:
                        pstat["posts"] += 1
                        pstat["deposits"] += -gold
                        if has_profit:
                            pstat["profit"] += prof
                    elif is_sale:
                        pstat["sales"] += 1
                        pstat["saleUnits"] += qty
                        pstat["income"] += gold
                        pstat["profit"] += prof
                    elif is_vend_sale:
                        pstat["vendProfit"] += prof
                        pstat["profit"] += prof

            ledger_rows.append(
                {
                    "idx": idx + 1,
                    "t": t,
                    "kind": kind,
                    "name": name,
                    "id": name_to_id.get(name),
                    "qty": qty,
                    "gold": gold,
                    "profit": prof if has_profit else None,
                    "unitPrice": unit_price,
                    "soldAt": sold_at,
                }
            )

        ledger_rows.reverse()  # newest first for the table

        # Adjust profit_curve so its final value matches authoritative `me.profit` (in case >2000 older ledger rows were truncated)
        total_authoritative_profit = int(me.get("profit") or running_profit)
        offset_profit = total_authoritative_profit - running_profit
        if offset_profit != 0 and profit_curve:
            for pt in profit_curve:
                pt["cum"] += offset_profit

        # 2. Open Positions (Current Portfolio + Realistic Valuation)
        open_positions: list[dict[str, Any]] = []
        pos_dict = me.get("pos") if isinstance(me.get("pos"), dict) else {}
        has_exact_pending = int(me.get("wealthRev") or 0) >= 2 or isinstance(me.get("pendingById"), dict)
        pending_by_id = me.get("pendingById") if isinstance(me.get("pendingById"), dict) else {}
        exact_pending_gold = 0
        stock_cost_total = 0.0
        projected_net_profit = 0.0
        unrealized_market_profit = 0.0
        realistic_stock_total = 0.0
        floor_stock_total = 0.0
        target_stock_total = 0.0
        open_deposits_sunk = 0

        for iid, p in pos_dict.items():
            if not isinstance(iid, int) or not isinstance(p, dict):
                continue
            units = int(p.get("units") or 0)
            sold = int(p.get("sold") or 0)
            total_open_u = units - sold
            if total_open_u <= 0 or units <= 0:
                continue
            pb = pending_by_id.get(iid) if isinstance(pending_by_id.get(iid), dict) else None
            pend_u = 0
            pend_gold_item = 0
            if pb and int(pb.get("qty") or 0) > 0:
                sold_base = int(pb["soldBase"]) if pb.get("soldBase") is not None else sold
                booked_since = max(0, sold - sold_base)
                pend_u = min(total_open_u, max(0, int(pb["qty"]) - booked_since))
                if pend_u > 0:
                    pend_gold_item = round(float(pb.get("gold") or 0) * (pend_u / int(pb["qty"])))
            exact_pending_gold += pend_gold_item
            open_u = total_open_u - pend_u
            if open_u <= 0:
                continue
            cost = float(p.get("cost") or 0)
            unit_cost = cost / units
            open_cost = cost * open_u / units
            last_price = p.get("lastPrice")
            target = p.get("target") or math.ceil(unit_cost * (1.0 + markup_pct / 100.0))
            listed_unit_price = int(last_price or target)
            mkt = latest_market.get(iid)
            mkt_price = mkt["minPrice"] if mkt else None
            med_price = (mkt.get("med24h") or mkt.get("med72h") or mkt_price) if mkt else None

            dep_net = int((p.get("depPaid") or 0) - (p.get("depBack") or 0))
            opened_at = int(p.get("at") or now_ts)
            age_hours = max(0.0, (now_ts - opened_at) / 3600.0)
            exp_cnt = int(p.get("expired") or 0)

            target_val = open_u * listed_unit_price * cut_k
            floor_val = (open_u * mkt_price * cut_k) if mkt_price else (target_val * 0.85)

            # Realistic valuation model (weighs queue position, 24h median anchor, age & expiries)
            if not mkt_price:
                real_gross = listed_unit_price * 0.90
                val_basis = "Sans scan récent (-10%)"
                health = "neutral"
            elif mkt_price >= listed_unit_price:
                if exp_cnt <= 1 and age_hours < 24:
                    real_gross = float(listed_unit_price)
                    val_basis = "En tête de file HV"
                    health = "good"
                else:
                    haircut = min(0.25, max(0, exp_cnt - 1) * 0.06 + (0.06 if age_hours >= 24 else 0.0))
                    anchor = float(min(listed_unit_price, med_price or listed_unit_price))
                    real_gross = max(anchor, listed_unit_price * (1.0 - haircut))
                    val_basis = "En tête, vente lente"
                    health = "good" if real_gross * cut_k >= unit_cost else "warn"
            else:
                anchor = float(min(listed_unit_price, med_price or mkt_price))
                if age_hours < 12 and exp_cnt <= 1:
                    real_gross = 0.45 * mkt_price + 0.55 * anchor
                    val_basis = "Undercut récent (ancré méd. 24h)"
                elif age_hours < 30 and exp_cnt <= 2:
                    real_gross = 0.70 * mkt_price + 0.30 * anchor
                    val_basis = "Undercut persistant"
                else:
                    real_gross = 0.90 * mkt_price + 0.10 * anchor
                    val_basis = "Stagnant (>30h), prix min HV"
                health = "good" if real_gross * cut_k >= unit_cost else ("bad" if real_gross * cut_k < unit_cost * 0.80 else "warn")

            real_val = max(min(floor_val, target_val), min(max(floor_val, target_val), open_u * real_gross * cut_k))
            proj_profit = target_val - open_cost
            mkt_latent = floor_val - open_cost
            real_profit = real_val - open_cost

            kind = str(p.get("kind") or ("wall" if p.get("wall") else ("yolo" if p.get("yolo") else "range")))

            stock_cost_total += open_cost
            projected_net_profit += proj_profit
            unrealized_market_profit += mkt_latent
            realistic_stock_total += real_val
            floor_stock_total += floor_val
            target_stock_total += target_val
            open_deposits_sunk += max(0, dep_net)

            open_positions.append(
                {
                    "id": iid,
                    "name": str(p.get("name") or self._item_names.get(iid, f"Objet #{iid}")),
                    "kind": kind,
                    "unitsBought": units,
                    "unitsSold": sold,
                    "unitsPending": pend_u,
                    "unitsOpen": open_u,
                    "unitCost": round(unit_cost, 2),
                    "openCost": round(open_cost),
                    "targetPrice": int(target),
                    "lastListedPrice": int(last_price) if last_price else None,
                    "marketPrice": mkt_price,
                    "med24Price": med_price,
                    "floorValue": round(floor_val),
                    "realisticValue": round(real_val),
                    "targetValue": round(target_val),
                    "realisticUnitNet": round(real_val / open_u, 2),
                    "realisticProfit": round(real_profit),
                    "realisticRoiPct": round((real_profit / open_cost * 100.0), 1) if open_cost > 0 else 0.0,
                    "valuationBasis": val_basis,
                    "valuationHealth": health,
                    "projectedProfit": round(proj_profit),
                    "marketLatentProfit": round(mkt_latent),
                    "projectedRoiPct": round((proj_profit / open_cost * 100.0), 1) if open_cost > 0 else 0.0,
                    "realizedSoFar": round(float(p.get("proceeds") or 0) - (cost * sold / units)),
                    "depositsNet": dep_net,
                    "posts": int(p.get("posts") or 0),
                    "expired": exp_cnt,
                    "openedAt": opened_at,
                    "ageHours": round(age_hours, 1),
                }
            )

        open_positions.sort(key=lambda x: x["openCost"], reverse=True)

        # 3. Closed Flips & Strategy Breakdown
        closed_raw = lua_list(me.get("closed"))
        closed_flips: list[dict[str, Any]] = []
        strat_Order = ["wall", "npc", "range", "vendor", "session", "leftover", "manual", "yolo"]
        strat_map: dict[str, dict[str, Any]] = {
            k: {
                "kind": k,
                "flips": 0,
                "won": 0,
                "lost": 0,
                "cost": 0,
                "proceeds": 0,
                "deposits": 0,
                "profit": 0,
                "posts": 0,
                "expired": 0,
                "durationsH": [],
                "openCount": 0,
                "openCost": 0,
            }
            for k in strat_Order
        }

        for p in open_positions:
            sk = p["kind"] if p["kind"] in strat_map else "range"
            strat_map[sk]["openCount"] += 1
            strat_map[sk]["openCost"] += p["openCost"]

        # Add vendor deal stats if any
        vstats = me.get("vstats") if isinstance(me.get("vstats"), dict) else {}
        if int(vstats.get("made") or 0) > 0:
            strat_map["vendor"]["profit"] += int(vstats.get("made") or 0)
            strat_map["vendor"]["flips"] += max(1, int(vstats.get("sold") or 1))
            strat_map["vendor"]["won"] += max(1, int(vstats.get("sold") or 1))

        for idx, c in enumerate(closed_raw):
            if not isinstance(c, dict):
                continue
            dropped = bool(c.get("dropped"))
            kind = str(c.get("kind") or ("wall" if c.get("wall") else ("yolo" if c.get("yolo") else "range")))
            cost = int(c.get("cost") or 0)
            proceeds = int(c.get("proceeds") or 0)
            deposits = int(c.get("deposits") or 0)
            profit = int(c.get("profit") or 0)
            opened = int(c.get("opened") or 0)
            closed_at = int(c.get("at") or 0)
            first_post = int(c.get("firstPost") or opened)
            sold_at = int(c.get("soldAt") or closed_at)
            dur_h = max(0.0, (sold_at - first_post) / 3600.0) if (first_post and sold_at and sold_at >= first_post) else None
            roi = round((profit / cost * 100.0), 1) if cost > 0 else 0.0
            cname = str(c.get("name") or "?")

            closed_flips.append(
                {
                    "idx": idx + 1,
                    "name": cname,
                    "id": name_to_id.get(cname),
                    "kind": kind,
                    "dropped": dropped,
                    "unitsSold": int(c.get("units") or 0),
                    "unitsBought": int(c.get("bought") or c.get("units") or 0),
                    "cost": cost,
                    "proceeds": proceeds,
                    "deposits": deposits,
                    "profit": profit,
                    "roiPct": roi,
                    "target": int(c.get("target") or 0),
                    "posts": int(c.get("posts") or 0),
                    "expired": int(c.get("expired") or 0),
                    "openedAt": opened,
                    "closedAt": closed_at,
                    "durationHours": round(dur_h, 2) if dur_h is not None else None,
                }
            )

            if not dropped:
                sk = kind if kind in strat_map else "range"
                st = strat_map[sk]
                st["flips"] += 1
                if profit > 0:
                    st["won"] += 1
                else:
                    st["lost"] += 1
                st["cost"] += cost
                st["proceeds"] += proceeds
                st["deposits"] += deposits
                st["profit"] += profit
                st["posts"] += int(c.get("posts") or 0)
                st["expired"] += int(c.get("expired") or 0)
                if dur_h is not None:
                    st["durationsH"].append(dur_h)

        closed_flips.reverse()  # newest first

        strategies_out = []
        for k in strat_Order:
            st = strat_map[k]
            if st["flips"] == 0 and st["openCount"] == 0:
                continue
            med_h = median(st["durationsH"])
            total_h = sum(st["durationsH"])
            roi = round(st["profit"] / st["cost"] * 100.0, 1) if st["cost"] > 0 else None
            win_rate = round(st["won"] / st["flips"] * 100.0, 1) if st["flips"] > 0 else None
            exp_rate = round(st["expired"] / st["posts"] * 100.0, 1) if st["posts"] > 0 else 0.0
            gold_per_flip_h = round(st["profit"] / total_h) if total_h > 0.05 else None
            strategies_out.append(
                {
                    "kind": k,
                    "flips": st["flips"],
                    "won": st["won"],
                    "lost": st["lost"],
                    "winRatePct": win_rate,
                    "cost": st["cost"],
                    "proceeds": st["proceeds"],
                    "deposits": st["deposits"],
                    "profit": st["profit"],
                    "roiPct": roi,
                    "posts": st["posts"],
                    "expired": st["expired"],
                    "expiryRatePct": exp_rate,
                    "medianHours": round(med_h, 2) if med_h is not None else None,
                    "profitPerActiveHour": gold_per_flip_h,
                    "openCount": st["openCount"],
                    "openCost": st["openCost"],
                }
            )
        strategies_out.sort(key=lambda x: x["profit"], reverse=True)

        # 4. Track Record per item (GoodScore + Dynamic Profile) + Top/Flop Goods
        raw_rec_dict = me.get("rec") if isinstance(me.get("rec"), dict) else {}
        bans_dict = me.get("bans") if isinstance(me.get("bans"), dict) else {}
        # Mirror Core.lua recRev=2 backfill in-memory if QuickFlip.lua hasn't been /reloaded yet
        rec_dict: dict[str, dict[str, Any]] = {
            str(k): dict(v) for k, v in raw_rec_dict.items() if isinstance(v, dict)
        }
        if int(me.get("recRev") or 0) < 2:
            last_p: dict[str, int] = {}
            for r in rec_dict.values():
                r["rawPosts"] = 0
                r["rawSold"] = 0
                r["dryPosts"] = 0
                r["rawExp"] = int(round(float(r.get("expired") or 0)))
                r["depLost"] = float(r.get("depLost") or 0)
                r["postVal"] = float(r.get("postVal") or 0)
            for e in raw_ledger:
                if not isinstance(e, dict):
                    continue
                t_e = int(e.get(1) or 0)
                k_e = str(e.get(2) or "")
                n_e = str(e.get(3) or "")
                q_e = int(e.get(4) or 0)
                g_e = int(e.get(5) or 0)
                p_e = e.get(6)
                u_e = int(e.get(7) or 0) if (e.get(7) is not False and e.get(7) is not None) else 0
                r = rec_dict.get(n_e)
                if not r:
                    continue
                if k_e in ("post", "deposit"):
                    r["postVal"] += q_e * u_e
                    r["lastDep"] = max(0, -g_e)
                    if t_e - last_p.get(n_e, 0) > 600:
                        r["rawPosts"] += 1
                        r["dryPosts"] += 1
                        last_p[n_e] = t_e
                elif k_e in ("sale", "sale to vendor") or k_e.startswith("sale (booked"):
                    r["rawSold"] += q_e
                    if isinstance(p_e, (int, float)) and p_e > 0:
                        r["dryPosts"] = 0
            for c in closed_flips:
                r = rec_dict.get(c["name"])
                if r and c["deposits"] > 0:
                    r["depLost"] += c["deposits"]
            for p in open_positions:
                r = rec_dict.get(p["name"])
                if r and p["expired"] > 0 and p["posts"] > 0:
                    r["depLost"] += p["expired"] * (p["depositsNet"] / p["posts"])
            for r in rec_dict.values():
                r["rawPosts"] = max(r["rawPosts"], math.ceil(float(r.get("posts") or 0) - 0.05))
                r["rawSold"] = max(r["rawSold"], int(round(float(r.get("sold") or 0))))
                if r["rawExp"] > 0 and r["depLost"] == 0 and r.get("lastDep", 0) > 0:
                    r["depLost"] = r["rawExp"] * r["lastDep"]

        records_out = []
        profile_by_name: dict[str, dict[str, Any]] = {}
        for rname, rdata in rec_dict.items():
            iid = name_to_id.get(rname)
            prof = compute_good_profile(rname, iid, rdata, bans_dict, settings, now_ts)
            profile_by_name[rname] = prof
            dec = prof["decayed"]
            if not dec or (dec["posts"] < 0.25 and prof["rawPosts"] < 1):
                continue
            net_info = by_good_net.get(rname, {})
            records_out.append(
                {
                    "name": rname,
                    "id": iid,
                    "score": prof["score"],
                    "tier": prof["tier"],
                    "sizeMultPct": prof["sizeMultPct"],
                    "extraMarginPct": prof["extraMarginPct"],
                    "coolHours": prof["coolHours"],
                    "posts": round(dec["posts"], 1),
                    "rawPosts": prof["rawPosts"],
                    "dryPosts": prof["dryPosts"],
                    "posted": round(dec["posted"]),
                    "sold": round(dec["sold"]),
                    "sellThroughPct": round(dec["sold"] / dec["posted"] * 100.0, 1) if dec["posted"] > 0 else 0.0,
                    "expired": prof["rawExp"],
                    "depLost": prof["depLost"],
                    "recordProfit": round(dec["profit"]),
                    "netLedgerProfit": net_info.get("netProfit", round(dec["profit"] - prof["depLost"])),
                    "depositsPaid": net_info.get("depositsPaid", 0),
                    "soldPerHour": round(dec["soldPerHour"], 2),
                    "typicalHours": round(dec["typicalHours"], 2) if dec["typicalHours"] is not None else None,
                }
            )
        records_out.sort(key=lambda x: (x["score"], x["netLedgerProfit"]), reverse=True)

        goods_open_map = {p["name"]: p for p in open_positions}
        closed_by_good: dict[str, dict[str, int]] = {}
        for c in closed_flips:
            if c["dropped"]:
                continue
            cg = closed_by_good.setdefault(c["name"], {"flips": 0, "profit": 0, "cost": 0, "expired": 0, "posts": 0})
            cg["flips"] += 1
            cg["profit"] += c["profit"]
            cg["cost"] += c["cost"]
            cg["expired"] += c["expired"]
            cg["posts"] += c["posts"]

        for gname, cg in closed_by_good.items():
            if gname not in by_good_net:
                by_good_net[gname] = {
                    "name": gname,
                    "id": name_to_id.get(gname),
                    "netProfit": cg["profit"],
                    "grossSaleProfit": cg["profit"],
                    "depositsPaid": 0,
                    "spent": cg["cost"],
                    "income": cg["cost"] + cg["profit"],
                    "unitsBought": 0,
                    "unitsSold": 0,
                    "posts": cg["posts"],
                    "salesCount": cg["flips"],
                }

        goods_ranking = list(by_good_net.values())
        for g in goods_ranking:
            op = goods_open_map.get(g["name"])
            cg = closed_by_good.get(g["name"], {"flips": 0, "profit": 0, "cost": 0, "expired": 0, "posts": 0})
            prof = profile_by_name.get(g["name"]) or compute_good_profile(g["name"], g.get("id"), None, bans_dict, settings, now_ts)
            g["isOpen"] = op is not None
            g["openUnits"] = op["unitsOpen"] if op else 0
            g["openCost"] = op["openCost"] if op else 0
            g["closedFlips"] = cg["flips"]
            g["closedProfit"] = cg["profit"]
            g["closedExpired"] = cg["expired"] + (op["expired"] if op else 0)
            g["tier"] = prof["tier"]
            g["sizeMultPct"] = prof["sizeMultPct"]
            g["extraMarginPct"] = prof["extraMarginPct"]
            g["coolHours"] = prof["coolHours"]
            g["roiPct"] = round(g["netProfit"] / g["spent"] * 100.0, 1) if g["spent"] > 0 else None
            g["closedRoiPct"] = round(cg["profit"] / cg["cost"] * 100.0, 1) if cg["cost"] > 0 else None
        goods_ranking.sort(key=lambda x: x["netProfit"], reverse=True)

        # 5. Signals accuracy (Buy vs Held vs Wall)
        sig_agg: dict[str, dict[str, Any]] = {}
        for s in lua_list(me.get("signals")):
            if not isinstance(s, dict) or s.get("acted"):
                continue
            sk = str(s.get("kind") or "buy")
            res = s.get("res")
            bucket = sig_agg.setdefault(sk, {"kind": sk, "total": 0, "hit": 0, "miss": 0, "open": 0, "dts": []})
            if not res:
                bucket["open"] += 1
            elif res == "hit":
                bucket["total"] += 1
                bucket["hit"] += 1
                if s.get("dt") is not None:
                    bucket["dts"].append(float(s["dt"]) / 60.0)
            elif res == "miss":
                bucket["total"] += 1
                bucket["miss"] += 1

        signals_out = []
        for sk, b in sig_agg.items():
            med_m = median(b["dts"])
            signals_out.append(
                {
                    "kind": sk,
                    "resolved": b["total"],
                    "hit": b["hit"],
                    "miss": b["miss"],
                    "open": b["open"],
                    "hitRatePct": round(b["hit"] / b["total"] * 100.0, 1) if b["total"] > 0 else None,
                    "medianMinutes": round(med_m, 1) if med_m is not None else None,
                }
            )

        # 6. Market items catalog (sorted: items with known names & high volume first)
        traded_ids = {g["id"] for g in goods_ranking if g.get("id")} | {p["id"] for p in open_positions}
        market_items = []
        for iid, m in latest_market.items():
            m_copy = dict(m)
            m_copy["traded"] = iid in traded_ids
            market_items.append(m_copy)
        market_items.sort(key=lambda x: (x["traded"], x["hasName"], x["sold24h"] * x["minPrice"]), reverse=True)

        # 7. Diagnostics & Errors
        diag = db.get("diag") if isinstance(db.get("diag"), dict) else {}
        errors_list = [
            e for e in lua_list(db.get("errors")) if isinstance(e, dict)
        ]

        non_dropped = [c for c in closed_flips if not c["dropped"]]
        won_closed = sum(1 for c in non_dropped if c["profit"] > 0)
        closed_cost_sum = sum(c["cost"] for c in non_dropped)
        closed_profit_sum = sum(c["profit"] for c in non_dropped)
        closed_durs = [c["durationHours"] for c in non_dropped if c["durationHours"] is not None]

        daily_series = sorted(daily_map.values(), key=lambda x: x["date"])

        # 8. Realistic Stock Valuation & Hourly Historical Net-Wealth Reconstruction (Mark-to-Market)
        cash_saved = int(me.get("cash")) if isinstance(me.get("cash"), (int, float)) else None
        if cash_saved is not None:
            if has_exact_pending:
                pending_saved = exact_pending_gold
            else:
                raw_pend = int(me.get("pendingGold") or 0)
                pending_saved = round(raw_pend * cut_k)
                if pending_saved > 0 and realistic_stock_total > 0:
                    real_ov = min(realistic_stock_total, float(pending_saved))
                    share_ov = real_ov / realistic_stock_total
                    realistic_stock_total = max(0.0, realistic_stock_total - real_ov)
                    stock_cost_total = max(0.0, stock_cost_total * (1.0 - share_ov))
                    floor_stock_total = max(0.0, floor_stock_total * (1.0 - share_ov))
                    target_stock_total = max(0.0, target_stock_total * (1.0 - share_ov))
                    projected_net_profit = target_stock_total - stock_cost_total
                    unrealized_market_profit = floor_stock_total - stock_cost_total
        else:
            pending_saved = 0
        realistic_latent_profit = round(realistic_stock_total - stock_cost_total)
        realistic_net_worth_gain = total_authoritative_profit + realistic_latent_profit
        floor_net_worth_gain = total_authoritative_profit + round(unrealized_market_profit)

        # Pre-index price history for traded items so hourly mark-to-market is instantaneous
        item_series: dict[int, tuple[list[int], list[int], list[float]]] = {}
        for iid in traded_ids:
            h = f_hist.get(iid)
            if not isinstance(h, dict):
                continue
            tm, lom, him = h.get("t") or {}, h.get("lo") or {}, h.get("hi") or {}
            nh = len(tm)
            ts_l, lo_l, mid_l = [], [], []
            for i in range(1, nh + 1):
                ti = tm.get(i)
                if ti is not None:
                    loi = int(lom.get(i) or 0)
                    hii = int(him.get(i) or loi)
                    ts_l.append(int(ti))
                    lo_l.append(loi)
                    mid_l.append((loi + hii) * 0.5)
            if ts_l:
                item_series[iid] = (ts_l, lo_l, mid_l)

        def price_at(iid: int | None, ts_q: int) -> tuple[int | None, float | None]:
            if not iid or iid not in item_series:
                return None, None
            ts_l, lo_l, mid_l = item_series[iid]
            idx = bisect.bisect_right(ts_l, ts_q) - 1
            if idx < 0:
                return lo_l[0], mid_l[0]
            lo_now = lo_l[idx]
            start_24 = bisect.bisect_left(ts_l, ts_q - 86400)
            window = mid_l[start_24 : idx + 1] or [mid_l[idx]]
            return lo_now, median(window)

        chron_ledger = [e for e in reversed(ledger_rows) if e["t"] > 0]
        wealth_timeline: list[dict[str, Any]] = []
        if chron_ledger:
            t_first = chron_ledger[0]["t"]
            start_hr = t_first - (t_first % 3600)
            grid_ts = list(range(start_hr + 3600, now_ts, 3600))
            grid_ts.append(now_ts)
            if len(grid_ts) > 200:
                step_k = math.ceil(len(grid_ts) / 180)
                grid_ts = grid_ts[::step_k]
                if grid_ts[-1] != now_ts:
                    grid_ts.append(now_ts)

            held: dict[str, dict[str, Any]] = {}
            ev_i = 0
            n_ev = len(chron_ledger)
            cum_prof = offset_profit
            cum_flow = 0
            total_flow = sum(e["gold"] for e in chron_ledger)

            for snap_t in grid_ts:
                while ev_i < n_ev and chron_ledger[ev_i]["t"] <= snap_t:
                    ev = chron_ledger[ev_i]
                    ev_i += 1
                    cum_flow += ev["gold"]
                    if ev["profit"] is not None:
                        cum_prof += ev["profit"]
                    ek, ename, eqty = ev["kind"], ev["name"], ev["qty"]
                    if ek in ("buy", "buy (found in the mail)", "buy (npc)") and eqty > 0:
                        st_h = held.setdefault(
                            ename,
                            {"id": ev["id"], "qty": 0, "cost": 0.0, "listed": None, "openedAt": ev["t"]},
                        )
                        if st_h["qty"] <= 0:
                            st_h["openedAt"] = ev["t"]
                        st_h["qty"] += eqty
                        st_h["cost"] += max(0, -ev["gold"])
                    elif ek == "post" and ev["unitPrice"]:
                        if ename in held:
                            held[ename]["listed"] = ev["unitPrice"]
                    elif (ek in ("sale", "sale to vendor") or ek.startswith("sale (booked")) and eqty > 0:
                        st_h = held.get(ename)
                        if st_h and st_h["qty"] > 0:
                            take = min(st_h["qty"], eqty)
                            st_h["cost"] *= (st_h["qty"] - take) / st_h["qty"]
                            st_h["qty"] -= take

                if snap_t == now_ts:
                    s_cost = round(stock_cost_total)
                    s_real = round(realistic_stock_total)
                    s_floor = round(floor_stock_total)
                    s_target = round(target_stock_total)
                    r_prof = total_authoritative_profit
                else:
                    s_cost_f = s_real_f = s_floor_f = s_target_f = 0.0
                    for hinfo in held.values():
                        hq = hinfo["qty"]
                        if hq <= 0:
                            continue
                        hc = hinfo["cost"]
                        uc = hc / hq
                        lp = hinfo["listed"] or math.ceil(uc * (1.0 + markup_pct / 100.0))
                        mp, medp = price_at(hinfo["id"], snap_t)
                        t_val = hq * lp * cut_k
                        f_val = (hq * mp * cut_k) if mp else (t_val * 0.85)
                        age_h = max(0.0, (snap_t - hinfo["openedAt"]) / 3600.0)
                        if not mp:
                            rg = lp * 0.90
                        elif mp >= lp:
                            rg = lp * (0.94 if age_h >= 24 else 1.0)
                        else:
                            anc = min(lp, medp or mp)
                            w_m = 0.45 if age_h < 12 else (0.70 if age_h < 30 else 0.90)
                            rg = w_m * mp + (1.0 - w_m) * anc
                        rv = max(min(f_val, t_val), min(max(f_val, t_val), hq * rg * cut_k))
                        s_cost_f += hc
                        s_real_f += rv
                        s_floor_f += f_val
                        s_target_f += t_val
                    s_cost = round(s_cost_f)
                    s_real = round(s_real_f)
                    s_floor = round(s_floor_f)
                    s_target = round(s_target_f)
                    r_prof = round(cum_prof)

                est_cash = max(0, cash_saved - (total_flow - cum_flow)) if cash_saved is not None else None
                wealth_timeline.append(
                    {
                        "t": snap_t,
                        "realizedProfit": r_prof,
                        "realisticNetGain": r_prof + (s_real - s_cost),
                        "floorNetGain": r_prof + (s_floor - s_cost),
                        "stockCost": s_cost,
                        "stockRealistic": s_real,
                        "stockFloor": s_floor,
                        "stockTarget": s_target,
                        "estCash": est_cash,
                        "estTotalWealth": (est_cash + s_real + (pending_saved if snap_t == now_ts else 0)) if est_cash is not None else None,
                    }
                )

        # Override / enrich with exact saved wealth snapshots from Core.lua when present
        saved_snaps = []
        for ws in lua_list(me.get("wealth")):
            if isinstance(ws, dict) and ws.get(1):
                saved_snaps.append(
                    {
                        "t": int(ws.get(1) or 0),
                        "cash": int(ws.get(2) or 0),
                        "stockCost": int(ws.get(3) or 0),
                        "pending": int(ws.get(4) or 0),
                    }
                )

        wealth_summary = {
            "hasSavedCash": cash_saved is not None,
            "cash": cash_saved,
            "pendingGold": pending_saved,
            "stockCost": round(stock_cost_total),
            "stockFloor": round(floor_stock_total),
            "stockRealistic": round(realistic_stock_total),
            "stockTarget": round(target_stock_total),
            "realisticLatent": realistic_latent_profit,
            "floorLatent": round(unrealized_market_profit),
            "targetLatent": round(projected_net_profit),
            "realizedProfit": total_authoritative_profit,
            "realisticNetGain": realistic_net_worth_gain,
            "floorNetGain": floor_net_worth_gain,
            "totalRealisticWealth": (cash_saved + pending_saved + round(realistic_stock_total)) if cash_saved is not None else None,
            "totalFloorWealth": (cash_saved + pending_saved + round(floor_stock_total)) if cash_saved is not None else None,
            "totalTargetWealth": (cash_saved + pending_saved + round(target_stock_total)) if cash_saved is not None else None,
            "savedSnapshots": saved_snaps,
        }

        return {
            "ok": True,
            "file": {
                "path": file_info["path"],
                "account": file_info["account"],
                "mtime": file_info["mtime"],
                "size": file_info["size"],
            },
            "accounts": accounts,
            "characters": char_names,
            "activeChar": char_key,
            "activeFaction": active_faction,
            "referenceTime": now_ts,
            "settings": settings,
            "kpis": {
                "totalProfit": total_authoritative_profit,
                "todayProfit": period_stats["today"]["profit"],
                "weekProfit": period_stats["d7"]["profit"],
                "openStockCost": round(stock_cost_total),
                "realisticStockValue": round(realistic_stock_total),
                "realisticLatentProfit": realistic_latent_profit,
                "realisticNetGain": realistic_net_worth_gain,
                "openPositionsCount": len(open_positions),
                "projectedProfit": round(projected_net_profit),
                "marketLatentProfit": round(unrealized_market_profit),
                "openDepositsSunk": open_deposits_sunk,
                "closedCount": len(non_dropped),
                "closedWinRatePct": round(won_closed / len(non_dropped) * 100.0, 1) if non_dropped else None,
                "closedRoiPct": round(closed_profit_sum / closed_cost_sum * 100.0, 1) if closed_cost_sum > 0 else None,
                "medianSaleHours": round(median(closed_durs), 2) if closed_durs else None,
                "vendorDealsSeen": int(vstats.get("n") or 0),
                "vendorDealsPotential": int(vstats.get("profit") or 0),
                "vendorDealsMade": int(vstats.get("made") or 0),
                "trackedMarketItems": len(market_items),
            },
            "wealth": wealth_summary,
            "wealthTimeline": wealth_timeline,
            "periods": period_stats,
            "profitCurve": profit_curve,
            "dailySeries": daily_series,
            "hourlyProfit": hourly_profit,
            "strategies": strategies_out,
            "openPositions": open_positions,
            "closedFlips": closed_flips,
            "goodsRanking": goods_ranking,
            "records": records_out,
            "signals": signals_out,
            "marketItems": market_items,
            "ledger": ledger_rows,
            "diag": diag,
            "errors": errors_list,
        }

    def build_item_history(self, item_id: int, account: str | None = None, faction: str = "Horde") -> dict[str, Any]:
        db, _ = self.load_db(account)
        hist_all = db.get("hist") if isinstance(db.get("hist"), dict) else {}
        f_hist = hist_all.get(faction) or next(iter(hist_all.values()), {})
        h = f_hist.get(item_id) if isinstance(f_hist, dict) else None
        if not isinstance(h, dict):
            return {"ok": False, "id": item_id, "points": []}

        t_map = h.get("t") or {}
        lo_map = h.get("lo") or {}
        hi_map = h.get("hi") or {}
        q_map = h.get("q") or {}
        s_map = h.get("s") or {}
        n = len(t_map)
        points = []
        for i in range(1, n + 1):
            ti = t_map.get(i)
            if ti is None:
                continue
            points.append(
                {
                    "t": int(ti),
                    "lo": int(lo_map.get(i) or 0),
                    "hi": int(hi_map.get(i) or 0),
                    "q": int(q_map.get(i) or 0),
                    "s": int(s_map.get(i) or 0),
                }
            )

        vendors = ((db.get("vendors") or {}).get(faction) or {})
        v_info = vendors.get(item_id) if isinstance(vendors, dict) else None

        return {
            "ok": True,
            "id": item_id,
            "name": self._item_names.get(item_id, f"Objet #{item_id}"),
            "vendor": v_info if isinstance(v_info, dict) else None,
            "points": points,
        }


# ---------------------------------------------------------------------------
# HTTP Server
# ---------------------------------------------------------------------------
def make_handler(store: QuickFlipStore):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args: Any) -> None:
            # Keep console tidy: only log errors
            pass

        def _send_json(self, payload: Any, status: int = 200) -> None:
            body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(status)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def _send_static(self, rel_path: str) -> None:
            clean = rel_path.lstrip("/") or "index.html"
            target = (STATIC_DIR / clean).resolve()
            if not str(target).startswith(str(STATIC_DIR.resolve())) or not target.is_file():
                self.send_error(404, "File not found")
                return
            mime, _ = mimetypes.guess_type(str(target))
            if target.suffix == ".js":
                mime = "application/javascript; charset=utf-8"
            elif target.suffix == ".css":
                mime = "text/css; charset=utf-8"
            elif target.suffix == ".html":
                mime = "text/html; charset=utf-8"
            data = target.read_bytes()
            self.send_response(200)
            self.send_header("Content-Type", mime or "application/octet-stream")
            self.send_header("Cache-Control", "no-cache")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            qs = urllib.parse.parse_qs(parsed.query)
            account = qs.get("account", [None])[0]
            char_key = qs.get("char", [None])[0]

            try:
                if parsed.path == "/api/status":
                    info = store.get_active_file(account)
                    if not info:
                        self._send_json({"ok": False, "mtime": 0})
                    else:
                        self._send_json(
                            {
                                "ok": True,
                                "mtime": info["mtime"],
                                "size": info["size"],
                                "path": info["path"],
                                "account": info["account"],
                            }
                        )
                elif parsed.path == "/api/data":
                    payload = store.build_dashboard_payload(account=account, char_key=char_key)
                    self._send_json(payload)
                elif parsed.path == "/api/history":
                    item_id = int(qs.get("id", ["0"])[0])
                    faction = qs.get("faction", ["Horde"])[0]
                    self._send_json(store.build_item_history(item_id, account=account, faction=faction))
                elif parsed.path == "/" or parsed.path == "/index.html":
                    self._send_static("index.html")
                elif parsed.path.startswith("/static/"):
                    self._send_static(parsed.path[len("/static/") :])
                else:
                    self._send_static(parsed.path)
            except Exception as exc:
                self._send_json({"ok": False, "error": str(exc)}, status=500)

    return Handler


def main() -> None:
    parser = argparse.ArgumentParser(description="QuickFlip Local Web Dashboard")
    parser.add_argument("--wow-dir", default=DEFAULT_WOW_DIR, help="Chemin du dossier WoW _forever_")
    parser.add_argument("--file", default=None, help="Chemin direct vers QuickFlip.lua (optionnel)")
    parser.add_argument("--host", default="127.0.0.1", help="Adresse d'écoute (défaut: 127.0.0.1)")
    parser.add_argument("--port", type=int, default=8765, help="Port HTTP (défaut: 8765)")
    parser.add_argument("--no-browser", action="store_true", help="Ne pas ouvrir le navigateur au lancement")
    args = parser.parse_args()

    store = QuickFlipStore(wow_dir=args.wow_dir, explicit_file=args.file)
    active = store.get_active_file()

    url = f"http://{args.host}:{args.port}"
    try:
        server = ThreadingHTTPServer((args.host, args.port), make_handler(store))
    except OSError:
        print(f"Le serveur QuickFlip tourne déjà sur {url} !")
        if not args.no_browser:
            webbrowser.open(url)
        return

    print("=" * 64)
    print("  QuickFlip Gold Dashboard")
    print("=" * 64)
    print(f"  URL       : {url}")
    if active:
        print(f"  Fichier   : {active['path']}")
        print(f"  Compte    : {active['account']}")
    else:
        print(f"  Attention : Aucun QuickFlip.lua trouvé dans {args.wow_dir}")
    print("  Astuce    : Fais /reload en jeu pour rafraîchir les données !")
    print("  Arrêt     : Ctrl+C ou fermer cette fenêtre")
    print("=" * 64)

    if not args.no_browser:
        webbrowser.open(url)

    try:
        server.serve_forever()
    except KeyboardInterrupt:
        print("\nArrêt du serveur.")
        server.server_close()


if __name__ == "__main__":
    main()
