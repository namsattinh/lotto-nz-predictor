"""Tao 2 day so cho ky tiep theo.

Day 1 - "Mo hinh tong hop": ket hop xep hang tu 5 phuong phap
        (tan suat toan bo, so nong 50 ky, chuoi Markov, so lau chua ra, hoi quy logistic).
Day 2 - "Ngau nhien it nguoi chon": ngau nhien, loc bo cac mau nhieu nguoi hay danh
        (ngay sinh 1-31, so lien tiep...) -> neu trung thi it phai chia giai.

Ghi chu trung thuc: kiem dinh tren 1.141 ky cho thay cac ky quay doc lap va
khong phuong phap nao trung nhieu hon chon ngau nhien (ky vong 0,9 so/ky).
App hien ty le dung thuc te de nguoi dung tu thay dieu do.
"""
import numpy as np

try:
    from sklearn.linear_model import LogisticRegression
except ImportError:  # van chay duoc neu thieu sklearn
    LogisticRegression = None


def _matrix(draws):
    M = np.zeros((len(draws), 40), bool)
    for i, d in enumerate(draws):
        M[i, np.array(d["nums"]) - 1] = True
    return M


def _gaps(M):
    t = len(M)
    return np.array([t - 1 - np.where(M[:, j])[0].max() if M[:, j].any() else t for j in range(40)])


def _feats(M, t):
    h = M[:t]
    return np.column_stack([h[-10:].mean(0), h[-30:].mean(0), h[-100:].mean(0), h.mean(0),
                            np.minimum(_gaps(h), 60) / 60, h[-1]])


def _rank(score):
    """Chuyen diem -> hang 0..1 (1 = tot nhat)."""
    return np.argsort(np.argsort(score)) / 39.0


def pb_max(draws):
    recent = [d["pb"] for d in draws[-60:]]
    return 14 if max(recent) > 10 else 10


def ensemble_line(draws, seed):
    rng = np.random.default_rng(seed)
    M = _matrix(draws)
    t = len(M)
    scores = [
        M.mean(0),                                   # tan suat toan bo
        M[-50:].mean(0),                             # so nong 50 ky
        M[-1].astype(int) @ (M[:-1].astype(int).T @ M[1:].astype(int)),  # Markov
        _gaps(M).astype(float),                      # lau chua ra
    ]
    if LogisticRegression is not None and t > 160:
        X = np.vstack([_feats(M, u) for u in range(60, t)])
        y = np.concatenate([M[u] for u in range(60, t)])
        model = LogisticRegression(max_iter=500).fit(X, y)
        scores.append(model.predict_proba(_feats(M, t))[:, 1])
    total = sum(_rank(s) for s in scores) + rng.random(40) * 1e-3
    nums = sorted((np.argsort(-total)[:6] + 1).tolist())
    # Powerball: so ra nhieu nhat trong giai doan luat hien tai (100 ky gan nhat)
    pm = pb_max(draws)
    recent = [d["pb"] for d in draws[-100:] if d["pb"] <= pm]
    cnt = np.bincount(recent, minlength=pm + 1)[1:].astype(float) + rng.random(pm) * 1e-3
    return nums, int(np.argmax(cnt) + 1)


def random_line(draws, seed):
    rng = np.random.default_rng(seed + 7_000_000)
    while True:
        c = np.sort(rng.choice(40, 6, replace=False) + 1)
        if ((c > 31).sum() >= 2 and not (np.diff(c) == 1).any()
                and 100 <= c.sum() <= 150 and 2 <= (c % 2).sum() <= 4):
            return c.tolist(), int(rng.integers(1, pb_max(draws) + 1))


# key duoc web/app dich sang Tieng Viet / English
METHODS = {1: ("ensemble", ensemble_line), 2: ("random_unpopular", random_line)}


def predict(draws, target_draw):
    """draws: danh sach ky (tang dan), chi gom cac ky TRUOC target_draw."""
    return {line: (name, *fn(draws, target_draw)) for line, (name, fn) in METHODS.items()}


DIVISIONS = [  # (so trung, can bonus) -> hang giai Lotto NZ (1..7)
    (6, False, 1), (5, True, 2), (5, False, 3), (4, True, 4), (4, False, 5), (3, True, 6), (3, False, 7),
]


DIV8_FROM = "2026-09-13"  # tu ngay nay Lotto NZ them Giai 8 Powerball: 2 so + Bonus + Powerball


def evaluate(nums, pb, draw):
    hits = len(set(nums) & set(draw["nums"]))
    bonus = draw["bonus"] in nums
    pb_hit = pb == draw["pb"]
    div = next((name for h, nb, name in DIVISIONS if hits == h and (bonus or not nb)), None)
    if div is None and hits == 2 and bonus and pb_hit and str(draw.get("date", "")) >= DIV8_FROM:
        div = 8
    return hits, int(bonus), int(pb_hit), div


# ---------------- N day phu so (coverage) ----------------
COVER_MAX = 20     # nguoi dung nhap N = 1..20, mac dinh 1
COVER_LINE0 = 100  # day phu so duoc luu voi line = 101..120


def coverage_lines(draws, seed, n=COVER_MAX, base=()):
    """n day it trung nhau nhat: 6 day dau khong trung so nao (phu 36 so), day 7 lay not 4 so con lai,
    cac day sau chon sao cho trung it nhat voi cac day truoc. Uu tien so it nguoi chon (>31),
    tranh nhieu so lien tiep. Powerball cac day khac nhau (xoay vong).
    base: cac day da co (Day 1, 2 du doan) -> day phu so tranh trung so va Powerball voi chung.
    Khong lam tang xac suat cua tung day; chi phu deu hon."""
    rng = np.random.default_rng(seed + 9_000_000)
    pm = pb_max(draws)
    L = np.zeros((len(base), 41), int)
    for i, (nums, _) in enumerate(base):
        L[i, nums] = 1
    lines = []
    for _ in range(n):
        count = L.sum(0)
        unused = np.where(count[1:] == 0)[0] + 1
        cands = []
        for _ in range(1500):
            if len(unused) >= 6:
                c = rng.choice(unused, 6, replace=False)
            else:
                pool = np.setdiff1d(np.arange(1, 41), unused)
                c = np.concatenate([unused, rng.choice(pool, 6 - len(unused), replace=False)])
            cands.append(np.sort(c))
        C = np.zeros((len(cands), 41), int)
        for j, c in enumerate(cands):
            C[j, c] = 1
        A = np.array(cands)
        overlap = ((C @ L.T) ** 2).sum(1) if len(L) else np.zeros(len(cands))
        reuse = C @ count
        consec = np.maximum(0, (np.diff(A, axis=1) == 1).sum(1) - 1)
        cost = overlap * 10 + reuse * 3 - (A > 31).sum(1) * 0.5 + consec * 2 + rng.random(len(cands)) * 1e-3
        best = int(np.argmin(cost))
        lines.append(cands[best].tolist())
        L = np.vstack([L, C[best]])
    pbs = rng.permutation(np.arange(1, pm + 1))
    used = {int(b) for _, b in base}
    pbs = np.array([b for b in pbs if b not in used] + [b for b in pbs if b in used])  # PB cua Day 1, 2 de sau cung
    return [(l, int(pbs[i % pm])) for i, l in enumerate(lines)]


def coverage_odds(lines, sims=200_000, seed=1, pm=14):
    """Mo phong Monte Carlo cho k = 1..len(lines): xac suat it nhat 1 trong k day dau trung giai
    (>=3 so chinh, hoac Giai 8: 2 so + Bonus + Powerball) va trung >=4 so chinh."""
    rng = np.random.default_rng(seed)
    perm = np.argsort(rng.random((sims, 40)), axis=1)
    draw, bonus = perm[:, :6] + 1, perm[:, 6] + 1
    pbs = rng.integers(1, pm + 1, sims)
    main = np.zeros((sims, 41), np.int8)
    np.put_along_axis(main, draw, 1, axis=1)
    Lm = np.zeros((len(lines), 41), np.int8)
    for i, (nums, _) in enumerate(lines):
        Lm[i, nums] = 1
    hits = main.astype(np.int16) @ Lm.T.astype(np.int16)                       # sims x k
    bon = Lm[:, bonus].T.astype(bool)                                         # bonus nam trong day
    pbh = pbs[:, None] == np.array([b for _, b in lines])[None, :]
    prize = (hits >= 3) | ((hits == 2) & bon & pbh)
    anyp = np.logical_or.accumulate(prize, axis=1)
    best = np.maximum.accumulate(hits, axis=1)
    return {k: dict(p_ge3=round(float(anyp[:, k - 1].mean()) * 100, 2),
                    p_ge4=round(float((best[:, k - 1] >= 4).mean()) * 100, 3))
            for k in range(1, len(lines) + 1)}
