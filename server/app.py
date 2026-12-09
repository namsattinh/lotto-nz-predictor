"""Server Lotto NZ: tu dong cap nhat ket qua, du doan 2 day so, cham diem khi co ket qua.

Chay: uvicorn app:app --host 0.0.0.0 --port 8000
Bien moi truong:
  LOTTO_DB            duong dan SQLite (mac dinh ./lotto.db)
  LOTTO_POLL_MINUTES  chu ky kiem tra ket qua moi (mac dinh 20)
  LOTTO_BACKTEST      so ky kiem thu lai khi khoi tao (mac dinh 100)
  LOTTO_ADMIN_TOKEN   neu dat, cho phep POST /api/refresh?token=...
"""
import csv
import datetime as dt
import logging
import os
import sqlite3
import threading
from contextlib import asynccontextmanager
from pathlib import Path
from zoneinfo import ZoneInfo

from fastapi import FastAPI, HTTPException
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse

import predictor
import scraper

BASE = Path(__file__).parent
DB = os.environ.get("LOTTO_DB", str(BASE / "lotto.db"))
POLL = int(os.environ.get("LOTTO_POLL_MINUTES", "60"))
BACKTEST = int(os.environ.get("LOTTO_BACKTEST", "100"))
TOKEN = os.environ.get("LOTTO_ADMIN_TOKEN", "")
log = logging.getLogger("lotto")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
lock = threading.Lock()
state = {"last_check": None, "last_error": None}


def db():
    c = sqlite3.connect(DB, timeout=30)
    c.row_factory = sqlite3.Row
    return c


def init_db():
    with db() as c:
        c.executescript("""
        CREATE TABLE IF NOT EXISTS draws(draw INTEGER PRIMARY KEY, date TEXT,
            n1 INT,n2 INT,n3 INT,n4 INT,n5 INT,n6 INT, bonus INT, pb INT);
        CREATE TABLE IF NOT EXISTS predictions(target_draw INT, line INT, method TEXT,
            nums TEXT, pb INT, created_at TEXT, backtest INT DEFAULT 0,
            hits INT, bonus_hit INT, pb_hit INT, division INT,
            PRIMARY KEY(target_draw, line));
        """)


def save_draws(rows):
    with db() as c:
        before = c.execute("SELECT COUNT(*) FROM draws").fetchone()[0]
        c.executemany("INSERT OR IGNORE INTO draws VALUES(?,?,?,?,?,?,?,?,?,?)",
                      [(d["draw"], d["date"], *d["nums"], d["bonus"], d["pb"]) for d in rows])
        return c.execute("SELECT COUNT(*) FROM draws").fetchone()[0] - before


# Gia ve Lotto NZ (NZD). Sua o day khi Lotto NZ doi gia; day len GitHub thi VM tu cap nhat.
PRICE = dict(lotto=0.70, powerball=0.80, min_lines=4, currency="NZD", checked="2026-12-08")


def load_draws():
    with db() as c:
        return [dict(draw=r["draw"], date=r["date"], nums=[r[f"n{i}"] for i in range(1, 7)],
                     bonus=r["bonus"], pb=r["pb"]) for r in c.execute("SELECT * FROM draws ORDER BY draw")]


def make_prediction(draws, target, backtest=False):
    with db() as c:
        if c.execute("SELECT 1 FROM predictions WHERE target_draw=?", (target,)).fetchone():
            return
        now = dt.datetime.utcnow().isoformat(timespec="seconds") + "Z"
        for line, (name, nums, pb) in predictor.predict(draws, target).items():
            c.execute("INSERT INTO predictions(target_draw,line,method,nums,pb,created_at,backtest) "
                      "VALUES(?,?,?,?,?,?,?)", (target, line, name, ",".join(map(str, nums)), pb, now, int(backtest)))
    log.info("Du doan ky %s%s", target, " (kiem thu lai)" if backtest else "")


def make_coverage(draws, target, backtest=False):
    """Tao (hoac bo sung cho du) COVER_MAX day phu so. Day da luu khong bao gio bi sua.
    Khong bo sung cho ky 'that' da co ket qua (tranh viec 'du doan' sau khi biet ket qua)."""
    C0 = predictor.COVER_LINE0
    with db() as c:
        have = {r[0] for r in c.execute("SELECT line FROM predictions WHERE target_draw=? AND line>?", (target, C0))}
        if len(have) >= predictor.COVER_MAX - 2:   # bo mua = Day 1, 2 + toi da 18 day phu so
            return
        if have and not backtest and c.execute("SELECT 1 FROM draws WHERE draw=?", (target,)).fetchone():
            return
        now = dt.datetime.utcnow().isoformat(timespec="seconds") + "Z"
        base = [(list(map(int, r["nums"].split(","))), r["pb"]) for r in c.execute(
            "SELECT nums, pb FROM predictions WHERE target_draw=? AND line<=? ORDER BY line", (target, C0))]
        lines = predictor.coverage_lines(draws, target, n=predictor.COVER_MAX - len(base), base=base)
        for i, (nums, pb) in enumerate(lines, start=1):
            if C0 + i in have:
                continue
            c.execute("INSERT INTO predictions(target_draw,line,method,nums,pb,created_at,backtest) "
                      "VALUES(?,?,?,?,?,?,?)", (target, C0 + i, "cover",
                                               ",".join(map(str, nums)), pb, now, int(backtest)))


_odds_cache = {}  # key: ky + noi dung bo day


def cover_odds(target, lines):
    target = (target, repr(lines))
    if target not in _odds_cache:
        _odds_cache.clear()
        _odds_cache[target] = predictor.coverage_odds(lines, pm=max([14] + [b for _, b in lines]))
    return _odds_cache[target]


def score_predictions(draws):
    by = {d["draw"]: d for d in draws}
    with db() as c:
        # hits IS NULL: chua cham; dong cuoi: cham lai cac ky sau 13/9/2026 co the trung Giai 8 (moi them)
        for r in c.execute("SELECT * FROM predictions WHERE hits IS NULL OR "
                           "(hits=2 AND bonus_hit=1 AND pb_hit=1 AND division IS NULL)").fetchall():
            d = by.get(r["target_draw"])
            if d:
                hits, b, p, div = predictor.evaluate(list(map(int, r["nums"].split(","))), r["pb"], d)
                c.execute("UPDATE predictions SET hits=?,bonus_hit=?,pb_hit=?,division=? "
                          "WHERE target_draw=? AND line=?", (hits, b, p, div, r["target_draw"], r["line"]))
                log.info("Cham ky %s day %s: trung %s so", r["target_draw"], r["line"], hits)


def update_cycle(full=False, resync=False):
    with lock:
        try:
            if full:
                seed = BASE / "seed_results.csv"
                if seed.exists():
                    rows = [dict(draw=int(r["draw"]), date=r["date"],
                                 nums=[int(r[f"n{i}"]) for i in range(1, 7)],
                                 bonus=int(r["bonus"]), pb=int(r["powerball"])) for r in csv.DictReader(open(seed))]
                else:
                    rows = scraper.fetch_range(2016)
                save_draws(rows)
            n = save_draws(scraper.fetch_latest(months=3 if (full or resync) else 2))
            if n == 0:  # nguon chinh chua co ky moi -> thu nguon du phong
                n += save_draws(scraper.fetch_backup(load_draws()[-1]))
            draws = load_draws()
            if full:  # tao du doan kiem thu lai cho cac ky cu (chi dung du lieu truoc ky do)
                for i in range(max(300, len(draws) - BACKTEST), len(draws)):
                    make_prediction(draws[:i], draws[i]["draw"], backtest=True)
                    make_coverage(draws[:i], draws[i]["draw"], backtest=True)
            score_predictions(draws)
            make_prediction(draws, draws[-1]["draw"] + 1)
            make_coverage(draws, draws[-1]["draw"] + 1)
            state.update(last_check=dt.datetime.utcnow().isoformat(timespec="seconds") + "Z", last_error=None)
            log.info("Cap nhat xong: %s ky moi, ky cuoi %s", n, draws[-1]["draw"])
            return n
        except Exception as e:  # khong lam sap server
            state["last_error"] = f"{type(e).__name__}: {e}"
            log.exception("Loi cap nhat")
            return 0


try:
    NZ = ZoneInfo("Pacific/Auckland")
except Exception:  # may thieu du lieu mui gio -> dung NZDT co dinh
    NZ = dt.timezone(dt.timedelta(hours=13))


def next_wait_minutes():
    """Lich kiem tra theo gio New Zealand: Lotto quay toi thu 4 va thu 7 (~20:00).
    - Toi quay so (19:45-23:59): 5 phut/lan
    - Sang hom sau (00:00-12:00) neu chua co ket qua ky do: 15 phut/lan
    - Con lai: theo LOTTO_POLL_MINUTES (mac dinh 60)"""
    now = dt.datetime.now(NZ)
    draw_day = now.weekday() in (2, 5)
    if draw_day and (now.hour, now.minute) >= (19, 45):
        return 5
    yday = now - dt.timedelta(days=1)
    if yday.weekday() in (2, 5) and now.hour < 12:
        draws = load_draws()
        if draws and draws[-1]["date"] < yday.date().isoformat():
            return 15
    return POLL


def scheduler(stop):
    update_cycle(full=True)
    last_full = dt.date.today()
    while not stop.wait(next_wait_minutes() * 60):
        resync = dt.date.today() != last_full   # moi ngay 1 lan: dong bo lai 3 thang gan nhat
        update_cycle(resync=resync)
        if resync:
            last_full = dt.date.today()


@asynccontextmanager
async def lifespan(_):
    init_db()
    stop = threading.Event()
    threading.Thread(target=scheduler, args=(stop,), daemon=True).start()
    yield
    stop.set()


app = FastAPI(title="Lotto NZ Predictor", lifespan=lifespan)
app.add_middleware(CORSMiddleware, allow_origins=["*"], allow_methods=["GET"])


def next_draw_date(last_date):
    d = dt.date.fromisoformat(last_date) + dt.timedelta(days=1)
    while d.weekday() not in (2, 5):  # Thu 4, Thu 7
        d += dt.timedelta(days=1)
    return d.isoformat()


def _stats(rows):
    if not rows:
        return None
    n = len(rows); hits = sum(r["hits"] for r in rows)
    return dict(count=n, avg_hits=round(hits / n, 3), accuracy_pct=round(hits / (6 * n) * 100, 2),
                pb_hit_pct=round(sum(r["pb_hit"] for r in rows) / n * 100, 1),
                prizes=sum(1 for r in rows if r["division"]))


def _cover_stats(rows):
    """Thong ke that cua bo N day (Day 1, 2 + phu so): ty le ky co it nhat 1 day trung giai."""
    by = {}
    for r in rows:
        if r["hits"] is not None:
            by.setdefault(r["target_draw"], []).append(r)
    out = {}
    for k in range(1, predictor.COVER_MAX + 1):
        res = {"live": [], "backtest": []}
        for t, rs in by.items():
            rs = sorted(rs, key=lambda r: r["line"])
            if len(rs) < k:
                continue
            rs = rs[:k]
            res["backtest" if rs[0]["backtest"] else "live"].append(
                (max(r["hits"] for r in rs), any(r["division"] for r in rs)))
        out[k] = {kind: (dict(count=len(v), prize_pct=round(sum(p for _, p in v) / len(v) * 100, 1),
                              prizes=sum(p for _, p in v), avg_best=round(sum(h for h, _ in v) / len(v), 2))
                         if v else None) for kind, v in res.items()}
    return out


@app.get("/api/summary")
def summary():
    draws = load_draws()
    if not draws:
        raise HTTPException(503, "Dang tai du lieu, thu lai sau 1 phut")
    with db() as c:
        preds = [dict(r) for r in c.execute("SELECT * FROM predictions ORDER BY target_draw DESC, line")]
    last = draws[-1]
    C0 = predictor.COVER_LINE0
    cover_preds = [p for p in preds if p["line"] > C0]
    preds = [p for p in preds if p["line"] <= C0]
    nxt = [p for p in preds if p["target_draw"] == last["draw"] + 1]
    nxt_cover = sorted([p for p in cover_preds if p["target_draw"] == last["draw"] + 1], key=lambda p: p["line"])
    # Bo day mua = Day 1, Day 2 (du doan) + cac day phu so, tong toi da COVER_MAX
    buy = (sorted(nxt, key=lambda p: p["line"]) + nxt_cover)[:predictor.COVER_MAX]
    cover_lines = [(list(map(int, p["nums"].split(","))), p["pb"]) for p in buy]
    stats = {}
    for line in (1, 2):
        done = [p for p in preds if p["line"] == line and p["hits"] is not None]
        stats[line] = dict(method=predictor.METHODS[line][0],
                           live=_stats([p for p in done if not p["backtest"]]),
                           backtest=_stats([p for p in done if p["backtest"]]),
                           all=_stats(done))
    return dict(
        latest=last, total_draws=len(draws),
        next=dict(draw=last["draw"] + 1, date=next_draw_date(last["date"]), pb_max=predictor.pb_max(draws),
                  lines=[dict(line=p["line"], method=p["method"], nums=list(map(int, p["nums"].split(","))), pb=p["pb"])
                         for p in nxt]),
        stats=stats,
        cover=dict(max=predictor.COVER_MAX,
                   lines=[dict(nums=n, pb=b, method=p["method"]) for (n, b), p in zip(cover_lines, buy)],
                   odds=cover_odds(last["draw"] + 1, cover_lines) if cover_lines else None,
                   stats=_cover_stats(preds + cover_preds)),
        random_baseline=dict(avg_hits=0.9, accuracy_pct=15.0),
        price=PRICE,
        last_check=state["last_check"], last_error=state["last_error"],
    )


@app.get("/api/history")
def history(limit: int = 60):
    draws = {d["draw"]: d for d in load_draws()}
    with db() as c:
        targets = [r[0] for r in c.execute(
            "SELECT DISTINCT target_draw FROM predictions WHERE hits IS NOT NULL ORDER BY target_draw DESC LIMIT ?",
            (min(limit, 500),))]
        out = []
        for t in targets:
            allrows = c.execute("SELECT * FROM predictions WHERE target_draw=? ORDER BY line", (t,)).fetchall()
            rows = [r for r in allrows if r["line"] <= predictor.COVER_LINE0]
            cov = [r for r in allrows if r["line"] > predictor.COVER_LINE0]
            if not rows:
                continue
            cov = [r for r in allrows if r["hits"] is not None][:predictor.COVER_MAX]  # Day 1, 2 + phu so
            cover = [dict(best=max(r["hits"] for r in cov[:k]),
                          prizes=sum(1 for r in cov[:k] if r["division"]),
                          divs=sorted([dict(d=r["division"], pb=bool(r["pb_hit"])) for r in cov[:k] if r["division"]],
                                      key=lambda x: (x["d"], not x["pb"])))
                     for k in range(1, len(cov) + 1)] if cov else None   # cover[k-1] = ket qua khi mua k day
            out.append(dict(draw=t, date=draws[t]["date"], result=draws[t], backtest=bool(rows[0]["backtest"]), cover=cover,
                            lines=[dict(line=r["line"], method=r["method"], nums=list(map(int, r["nums"].split(","))),
                                        pb=r["pb"], hits=r["hits"], bonus_hit=bool(r["bonus_hit"]),
                                        pb_hit=bool(r["pb_hit"]), division=r["division"],
                                        pct=round(r["hits"] / 6 * 100, 1)) for r in rows]))
    return out


@app.get("/api/draws")
def draws_api(limit: int = 50):
    return load_draws()[-min(limit, 2000):][::-1]


@app.post("/api/refresh")
def refresh(token: str = ""):
    if not TOKEN or token != TOKEN:
        raise HTTPException(403, "Sai token")
    return {"new_draws": update_cycle()}


@app.get("/")
def index():
    return FileResponse(BASE / "static" / "index.html")


@app.get("/LottoNZ.apk")
def apk():
    f = BASE / "static" / "LottoNZ.apk"
    if not f.exists():
        raise HTTPException(404, "APK chua co")
    return FileResponse(f, media_type="application/vnd.android.package-archive", filename="LottoNZ.apk")
