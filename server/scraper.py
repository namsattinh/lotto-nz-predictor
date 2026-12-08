"""Tai ket qua Lotto NZ tu lotteryextreme.com (trang theo thang)."""
import datetime as dt
import re
import time
import urllib.parse
import urllib.request

URL = "https://www.lotteryextreme.com/newzealand/lotto-results"
UA = "Mozilla/5.0 (compatible; LottoStatsBot/1.0)"
PAT = re.compile(
    r"Lotto +(\d{2} \w{3} \d{4})[^(|]*\((\d+)\)\|.*?LOTTO \|(\d+)\|(\d+)\|(\d+)\|(\d+)\|(\d+)\|(\d+)"
    r"\|Bonus \|(\d+)\|Power ?ball \|(\d+)",
    re.I,
)


def _fetch(data=None, timeout=30, url=URL, tries=3):
    body = urllib.parse.urlencode(data).encode() if data else None
    for i in range(tries):
        try:
            req = urllib.request.Request(url, data=body, headers={"User-Agent": UA})
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return r.read().decode("utf-8", "ignore")
        except Exception:
            if i == tries - 1:
                raise
            time.sleep(5 * (i + 1))


def parse(html):
    t = re.sub(r"<script.*?</script>|<style.*?</style>", "", html, flags=re.S)
    t = re.sub(r"<[^>]+>", "|", t)
    t = re.sub(r"\|+\s*", "|", t).replace("&nbsp;", " ")
    out = {}
    for m in PAT.finditer(t):
        d = dt.datetime.strptime(m.group(1), "%d %b %Y").date().isoformat()
        nums = sorted(int(m.group(i)) for i in range(3, 9))
        if len(set(nums)) != 6 or not all(1 <= n <= 40 for n in nums):
            continue
        out[int(m.group(2))] = dict(draw=int(m.group(2)), date=d, nums=nums,
                                   bonus=int(m.group(9)), pb=int(m.group(10)))
    return list(out.values())


def fetch_month(year, month):
    return parse(_fetch({"_month": month, "_year": year, "tryb": "rokmsc"}))


def fetch_latest(months=2):
    """`months` thang gan nhat (mac dinh: thang nay + thang truoc)."""
    first = dt.date.today().replace(day=1)
    ym = []
    for _ in range(months):
        ym.append((first.year, first.month))
        first = (first - dt.timedelta(days=1)).replace(day=1)
    res = {}
    for y, m in reversed(ym):
        for d in fetch_month(y, m):
            res[d["draw"]] = d
        time.sleep(1)
    return list(res.values())


BACKUP_URL = "https://lotteryguru.com/new-zealand-lottery-results/nz-lotto/nz-lotto-results-history"
BACKUP_PAT = re.compile(r"(?:Saturday|Wednesday)\|(\d{1,2} \w{3})\|(\d{4})\|" + r"(\d+)\|" * 8)


def fetch_backup(last):
    """Nguon du phong (lotteryguru.com), dung khi nguon chinh chua co ky moi.
    Trang nay khong co so ky, nen chi nhan cac ky co ngay > ky cuoi va danh so tiep theo."""
    try:
        t = _fetch(url=BACKUP_URL, tries=2)
    except Exception:
        return []
    t = re.sub(r"<script.*?</script>|<style.*?</style>", "", t, flags=re.S)
    t = re.sub(r"<[^>]+>", "|", t)
    t = re.sub(r"\s*\|[\s|]*", "|", t)
    found = []
    for m in BACKUP_PAT.finditer(t):
        d = dt.datetime.strptime(f"{m.group(1)} {m.group(2)}", "%d %b %Y").date().isoformat()
        v = [int(m.group(i)) for i in range(3, 11)]
        nums = sorted(v[:6])
        if d > last["date"] and len(set(nums)) == 6 and all(1 <= n <= 40 for n in nums):
            found.append(dict(date=d, nums=nums, bonus=v[6], pb=v[7]))
    found = sorted({f["date"]: f for f in found}.values(), key=lambda f: f["date"])
    for i, f in enumerate(found, start=1):
        f["draw"] = last["draw"] + i
    return found


def fetch_range(start_year, end_year=None):
    end_year = end_year or dt.date.today().year
    res = {}
    for y in range(start_year, end_year + 1):
        for m in range(1, 13):
            if dt.date(y, m, 1) > dt.date.today():
                break
            for d in fetch_month(y, m):
                res[d["draw"]] = d
            time.sleep(1)
    return list(res.values())
