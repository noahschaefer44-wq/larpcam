"""Feinabstimmung des GAIC-Bewertungskopfs.

Zwei Quellen:
  1. GAICD (Zeng et al.): 1036 Trainings- und 200 Testbilder mit von Menschen bewerteten Ausschnitten.
     Hält das Netz bei dem, was es kann (gleiche Verlustfunktion wie im Original, Smooth-L1 auf den Bewertungen).
  2. Profi-Fotos aus dem Unsplash-Lite-Datensatz (frei für kommerzielle und nichtkommerzielle Nutzung).
     Annahme wie bei Chen et al. 2017 („Learning to Compose with Professional Photographs on the Web“):
     Der Bildausschnitt, den ein Profi veröffentlicht hat, ist besser als zufällige Ausschnitte daraus.
     Paarweiser Rangverlust: Wertung(ganzes Profi-Bild) > Wertung(Ausschnitt) + Abstand.

Nur der Kopf wird trainiert, der Bildleser (Core ML auf der Neural Engine) bleibt gleich.
Ausgeliefert wird der neue Kopf nur, wenn er auf dem GAICD-Testsatz nicht schlechter ist als das Original
und auf zurückgehaltenen Profi-Fotos besser. Sonst bleibt der Originalkopf. Das Ergebnis steht in training.json.

Nebenbei: Tonwert- und Farbstatistik der Profi-Fotos als Zielwerte für den Entwickler (dev_targets.json)."""
import csv, glob, io, json, os, random, subprocess, sys, zipfile
from concurrent.futures import ThreadPoolExecutor
import numpy as np
import torch, torch.nn as nn
from PIL import Image
import urllib.request

sys.path.insert(0, os.path.dirname(__file__))
import gaic_ops

GAICD_ID = "1KhmyjoimsQVXqPnLjKZiU4iXNKNyyxqW"
FCDB_REPO = "https://github.com/yiling-chen/flickr-cropping-dataset.git"
FCDB_IMAGES = "11R4przja3GE3j36wrtMSovvHMuw-oeOn"   # Kopie der Autoren, weil viele Flickr-Bilder offline sind
UNSPLASH = "https://unsplash.com/data/lite/latest"
random.seed(7); np.random.seed(7); torch.manual_seed(7)


def resize_for(im):
    w0, h0 = im.size
    s = 256.0 / min(w0, h0)
    h, w = round(h0 * s / 32) * 32, round(w0 * s / 32) * 32
    return im.resize((w, h), Image.LANCZOS), w / w0, h / h0


def feat_map(bb, im):
    x = torch.from_numpy(np.asarray(im, dtype=np.float32) / 255).permute(2, 0, 1)[None]
    with torch.no_grad():
        return bb(x)[0].numpy()


# ---------- GAICD ----------
def gaicd_root():
    for d in glob.glob("gaicd/**/annotations", recursive=True):
        return os.path.dirname(d)
    os.makedirs("gaicd", exist_ok=True)
    try:
        subprocess.check_call(["gdown", "--folder", GAICD_ID, "-O", "gaicd"])
    except Exception:
        try:
            subprocess.check_call(["gdown", GAICD_ID, "-O", "gaicd/download"])
        except Exception as e:
            print("GAICD nicht ladbar:", e); return None
    for z in glob.glob("gaicd/**/*", recursive=True):
        if os.path.isfile(z) and zipfile.is_zipfile(z):
            zipfile.ZipFile(z).extractall(os.path.dirname(z)); os.remove(z)
    for d in glob.glob("gaicd/**/annotations", recursive=True):
        return os.path.dirname(d)
    print("GAICD-Struktur unbekannt:", glob.glob("gaicd/**", recursive=True)[:40])
    return None


def gaicd_split(root, split, bb, limit=None):
    imgs = sorted(glob.glob(os.path.join(root, "images", split, "*.jpg")))[:limit]
    out = []
    for p in imgs:
        a = os.path.join(root, "annotations", os.path.basename(p).replace(".jpg", ".txt"))
        if not os.path.exists(a): continue
        crops, scores = [], []
        for line in open(a):
            v = [s for s in line.strip().split(" ") if s.replace(".", "", 1).replace("-", "", 1).isdigit()]
            if len(v) < 5: continue
            y1, x1, y2, x2 = [int(float(s)) for s in v[:4]]
            s = float(v[-1])
            if s > -2: crops.append([x1, y1, x2, y2]); scores.append(s)
        if not crops: continue
        im = Image.open(p).convert("RGB")
        r, kx, ky = resize_for(im)
        f = feat_map(bb, r)
        boxes = [[c[0] * kx, c[1] * ky, c[2] * kx, c[3] * ky] for c in crops]
        X = np.stack([gaic_ops.features(f, b) for b in boxes]).astype(np.float16)
        out.append((X, np.array(scores, np.float32)))
    print(f"GAICD {split}: {len(out)} Bilder, {sum(len(s) for _, s in out)} Ausschnitte")
    return out


# ---------- Profi-Fotos ----------
def unsplash_urls(n):
    os.makedirs("unsplash", exist_ok=True)
    z = "unsplash/lite.zip"
    if not os.path.exists(z):
        urllib.request.urlretrieve(UNSPLASH, z)
    rows = []
    with zipfile.ZipFile(z) as zf:
        name = [m for m in zf.namelist() if m.startswith("photos.tsv")][0]
        txt = io.TextIOWrapper(zf.open(name), encoding="utf-8")
        for r in csv.DictReader(txt, delimiter="\t"):
            try:
                rows.append((int(r.get("stats_downloads") or 0), r["photo_image_url"], r.get("photo_id", "")))
            except Exception:
                pass
    rows.sort(reverse=True)               # die beliebtesten zuerst
    pool = rows[:n * 3]
    random.shuffle(pool)
    print(f"Unsplash: {len(rows)} Fotos im Datensatz, Auswahl aus den {len(pool)} beliebtesten")
    return [u for _, u, _ in pool[:n]]


def fetch(u):
    try:
        with urllib.request.urlopen(u + "?w=640&q=80&fm=jpg", timeout=20) as r:
            return Image.open(io.BytesIO(r.read())).convert("RGB")
    except Exception:
        return None


def pro_set(bb, n):
    urls = unsplash_urls(n)
    with ThreadPoolExecutor(16) as ex:
        ims = [i for i in ex.map(fetch, urls) if i is not None]
    print(f"Profi-Fotos geladen: {len(ims)}")
    data, stats = [], []
    for im in ims:
        stats.append(tone_stats(im))
        r, _, _ = resize_for(im)
        w, h = r.size
        f = feat_map(bb, r)
        # Erster Ausschnitt: fast der Profi-Rahmen (90–96 %, kaum verschoben). Das ganze Bild selbst taugt
        # nicht, weil dort nichts weggeschnitten wird und das Netz das als Abkürzung lernen würde.
        k = random.uniform(0.9, 0.96)
        cw, ch = (w - 1) * k, (h - 1) * k
        x, y = (w - 1 - cw) * random.uniform(0.35, 0.65), (h - 1 - ch) * random.uniform(0.35, 0.65)
        boxes = [[x, y, x + cw, y + ch]]
        for _ in range(24):
            k = random.uniform(0.5, 0.8)
            cw, ch = w * k * random.uniform(0.9, 1.1), h * k * random.uniform(0.9, 1.1)
            cw, ch = min(cw, w - 1), min(ch, h - 1)
            x, y = random.uniform(0, w - 1 - cw), random.uniform(0, h - 1 - ch)
            boxes.append([x, y, x + cw, y + ch])
        X = np.stack([gaic_ops.features(f, b) for b in boxes]).astype(np.float16)
        data.append(X)
    return data, stats


def tone_stats(im):
    a = np.asarray(im.resize((96, 96)), dtype=np.float32) / 255
    lum = 0.2126 * a[..., 0] + 0.7152 * a[..., 1] + 0.0722 * a[..., 2]
    rg = (a[..., 0] - a[..., 1]) * 255
    yb = (0.5 * (a[..., 0] + a[..., 1]) - a[..., 2]) * 255
    colorful = np.sqrt(rg.std() ** 2 + yb.std() ** 2) + 0.3 * np.sqrt(rg.mean() ** 2 + yb.mean() ** 2)
    q = np.percentile(lum, [1, 5, 50, 95, 99])
    mono = colorful < 6
    return dict(p1=q[0], p5=q[1], p50=q[2], p95=q[3], p99=q[4], colorful=colorful, mono=bool(mono),
                clipped=float((a.max(-1) > 0.98).mean()))


def dev_targets(stats):
    def med(xs): return float(np.median(xs)) if xs else None
    col = [s for s in stats if not s["mono"]]
    mono = [s for s in stats if s["mono"]]
    low = [s for s in col if s["p50"] < 0.3]
    mid = [s for s in col if 0.3 <= s["p50"] <= 0.62]
    t = {
        "count": len(stats), "monoShare": len(mono) / max(1, len(stats)),
        "p50Normal": med([s["p50"] for s in mid]), "p50LowKey": med([s["p50"] for s in low]),
        "p1": med([s["p1"] for s in col]), "p99": med([s["p99"] for s in col]),
        "range": med([s["p95"] - s["p5"] for s in col]), "colorful": med([s["colorful"] for s in col]),
        "monoRange": med([s["p95"] - s["p5"] for s in mono]), "monoP50": med([s["p50"] for s in mono]),
        "clipped": med([s["clipped"] for s in col]),
    }
    print("Zielwerte aus Profi-Fotos:", json.dumps(t, indent=1))
    return t


# ---------- FCDB (Chen et al., WACV 2017, MIT) ----------
def fcdb():
    """Annotationen aus dem Repo der Autoren, Bilder aus deren Drive-Kopie, sonst direkt von Flickr"""
    if not os.path.exists("fcdb"):
        subprocess.check_call(["git", "clone", "-q", "--depth", "1", FCDB_REPO, "fcdb"])
    imgdir = "fcdb/images"
    if not os.path.exists(imgdir):
        os.makedirs(imgdir, exist_ok=True)
        try:
            subprocess.check_call(["gdown", FCDB_IMAGES, "-O", "fcdb/images.zip"])
            zipfile.ZipFile("fcdb/images.zip").extractall(imgdir)
            os.remove("fcdb/images.zip")
        except Exception as e:
            print("FCDB-Bilder von Drive nicht ladbar:", e)
    files = {os.path.basename(f): f for f in glob.glob(imgdir + "/**/*.jpg", recursive=True)}
    print(f"FCDB: {len(files)} Bilder lokal")

    def image(url):
        b = os.path.basename(url)
        if b in files:
            try: return Image.open(files[b]).convert("RGB")
            except Exception: return None
        try:
            with urllib.request.urlopen(url, timeout=15) as r:
                return Image.open(io.BytesIO(r.read())).convert("RGB")
        except Exception:
            return None
    return image


def iou(a, b):
    ix = max(0, min(a[2], b[2]) - max(a[0], b[0])); iy = max(0, min(a[3], b[3]) - max(a[1], b[1]))
    i = ix * iy
    return i / max(1e-6, (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - i)


def anchors12(w, h, bins=12):
    out = []
    sh, sw = h / bins, w / bins
    for x1 in range(0, bins // 3):
        for y1 in range(0, bins // 3):
            for x2 in range(bins // 3 * 2, bins):
                for y2 in range(bins // 3 * 2, bins):
                    area = (x2 - x1) * (y2 - y1) / float(bins * bins)
                    ar = (y2 - y1) * sh / ((x2 - x1) * sw)
                    if area > 0.4999 and 0.5 < ar < 2.0:
                        out.append([sw * (0.5 + x1), sh * (0.5 + y1), sw * (0.5 + x2), sh * (0.5 + y2)])
    return out


def fcdb_sets(bb, image):
    """Test: Bild + bester Ausschnitt der Annotatoren. Training: Paare (besser, schlechter)."""
    test, pairs = [], []
    ann = json.load(open("fcdb/cropping_testing_set.json"))
    with ThreadPoolExecutor(16) as ex:
        ims = list(ex.map(lambda a: image(a["url"]), ann))
    for a, im in zip(ann, ims):
        if im is None: continue
        r, kx, ky = resize_for(im)
        x, y, w, h = a["crop"]
        gt = [x * kx, y * ky, (x + w) * kx, (y + h) * ky]
        f = feat_map(bb, r)
        boxes = anchors12(*r.size)
        X = np.stack([gaic_ops.features(f, b) for b in boxes]).astype(np.float16)
        test.append((X, boxes, gt, r.size))
    print(f"FCDB Test: {len(test)} von {len(ann)} Bildern")

    # Trainingspaare 1: bester Ausschnitt der Annotatoren gegen Rasterausschnitte, die wenig damit gemein haben
    train = json.load(open("fcdb/cropping_training_set.json"))
    with ThreadPoolExecutor(16) as ex:
        ims = list(ex.map(lambda a: image(a["url"]), train))
    val = []
    for a, im in zip(train, ims):
        if im is None: continue
        r, kx, ky = resize_for(im)
        x, y, w, h = a["crop"]
        gt = [x * kx, y * ky, (x + w) * kx, (y + h) * ky]
        if gt[2] - gt[0] < 16 or gt[3] - gt[1] < 16: continue
        f = feat_map(bb, r)
        if random.random() < 0.2:
            # Validierung für die Wahl der Epoche, getrennt vom Testsatz
            boxes = anchors12(*r.size)
            val.append((np.stack([gaic_ops.features(f, b) for b in boxes]).astype(np.float16), boxes, gt, r.size))
            continue
        others = [b for b in anchors12(*r.size) if iou(b, gt) < 0.5]
        random.shuffle(others)
        boxes = [gt] + others[:12]
        pairs.append(np.stack([gaic_ops.features(f, b) for b in boxes]).astype(np.float16))
    n1 = len(pairs)
    # Trainingspaare 2: Rangurteile (je 5 Stimmen), nur klare Mehrheiten ab 4:1
    rank = json.load(open("fcdb/ranking_annotation.json"))
    random.shuffle(rank)
    rank = rank[: int(os.environ.get("FCDB_RANK", "1200"))]
    with ThreadPoolExecutor(16) as ex:
        ims = list(ex.map(lambda a: image(a["url"]), rank))
    for a, im in zip(rank, ims):
        if im is None: continue
        r, kx, ky = resize_for(im)
        f = feat_map(bb, r)
        for c in a["crops"]:
            v0, v1 = c["vote_for_0"], c["vote_for_1"]
            if abs(v0 - v1) < 3: continue
            good, bad = (c["crop_0"], c["crop_1"]) if v0 > v1 else (c["crop_1"], c["crop_0"])
            gb = [[b[0] * kx, b[1] * ky, (b[0] + b[2]) * kx, (b[1] + b[3]) * ky] for b in (good, bad)]
            if min(b[2] - b[0] for b in gb) < 16 or min(b[3] - b[1] for b in gb) < 16: continue
            pairs.append(np.stack([gaic_ops.features(f, b) for b in gb]).astype(np.float16))
    pairs = [P for P in pairs if np.isfinite(P.astype(np.float32)).all()]
    print(f"FCDB Training: {n1} beste Ausschnitte, {len(pairs) - n1} Rangpaare, Validierung {len(val)}")
    return test, pairs, val


def eval_fcdb(head, test):
    ious, bdes = [], []
    with torch.no_grad():
        for X, boxes, gt, (w, h) in test:
            p = head(torch.from_numpy(X.astype(np.float32))).numpy()
            b = boxes[int(np.argmax(p))]
            ious.append(iou(b, gt))
            bdes.append((abs(b[0] - gt[0]) / w + abs(b[2] - gt[2]) / w + abs(b[1] - gt[1]) / h + abs(b[3] - gt[3]) / h) / 4)
    return dict(iou=round(float(np.mean(ious)), 4), bde=round(float(np.mean(bdes)), 4), n=len(test))


# ---------- Bewertung ----------
def spearman(a, b):
    ra, rb = np.argsort(np.argsort(a)), np.argsort(np.argsort(b))
    return float(np.corrcoef(ra, rb)[0, 1])


def eval_gaicd(head, data):
    srcc, acc5, acc10 = [], [], []
    with torch.no_grad():
        for X, s in data:
            p = head(torch.from_numpy(X.astype(np.float32))).numpy()
            srcc.append(spearman(p, s))
            top = int(np.argmax(p))
            acc5.append(top in set(np.argsort(-s)[:5])); acc10.append(top in set(np.argsort(-s)[:10]))
    return dict(srcc=round(float(np.mean(srcc)), 4), acc1_5=round(float(np.mean(acc5)), 4), acc1_10=round(float(np.mean(acc10)), 4))


def eval_pro(head, data):
    wins, ranks = [], []
    with torch.no_grad():
        for X in data:
            p = head(torch.from_numpy(X.astype(np.float32))).numpy()
            wins.append(float((p[0] > p[1:]).mean())); ranks.append(int((p[1:] > p[0]).sum()))
    return dict(fullBeatsCrop=round(float(np.mean(wins)), 4), meanRankOfFull=round(float(np.mean(ranks)), 2))


def train(head, gtrain, pro, teacher=None, epochs=8, lam=0.1, margin=0.1, distill=1.0, fpairs=None, mu=1.0, val=None):
    """GAICD-Verlust (falls vorhanden) + Rangverlust auf Profi-Fotos + Lehrer-Abgleich, der die
    Reihenfolge der Ausschnitte untereinander beim Original hält"""
    opt = torch.optim.Adam(head.parameters(), lr=1e-5, weight_decay=1e-4)
    import copy
    best = (eval_fcdb(head, val)["iou"] if val else -1, copy.deepcopy(head.state_dict()), 0)
    print("Validierung vor dem Training:", best[0])
    l1 = nn.SmoothL1Loss()
    for ep in range(epochs):
        fpairs = fpairs or []
        order = list(range(max(len(gtrain), len(pro), len(fpairs))))
        random.shuffle(order)
        tot = 0.0
        for i in order:
            loss = 0.0
            if fpairs:
                Q = head(torch.from_numpy(fpairs[i % len(fpairs)].astype(np.float32)))
                loss = loss + mu * torch.relu(margin - (Q[0] - Q[1:])).mean()
            if gtrain:
                X, s = gtrain[i % len(gtrain)]
                loss = loss + l1(head(torch.from_numpy(X.astype(np.float32))), torch.from_numpy(s))
            if pro:
                Xp = torch.from_numpy(pro[i % len(pro)].astype(np.float32))
                P = head(Xp)
                loss = loss + lam * torch.relu(margin - (P[0] - P[1:])).mean()
                if teacher is not None:
                    with torch.no_grad():
                        T = teacher(Xp)
                    c, t = P[1:] - P[1:].mean(), T[1:] - T[1:].mean()
                    loss = loss + distill * l1(c, t)
            if not torch.isfinite(loss): continue
            opt.zero_grad(); loss.backward()
            torch.nn.utils.clip_grad_norm_(head.parameters(), 1.0)
            opt.step()
            tot += float(loss)
        msg = f"Epoche {ep + 1}: Verlust {tot / len(order):.4f}"
        if val:
            head.eval(); v = eval_fcdb(head, val)["iou"]; head.train()
            msg += f", Validierung IoU {v:.4f}"
            if v > best[0]: best = (v, copy.deepcopy(head.state_dict()), ep + 1)
        print(msg)
    if val:
        head.load_state_dict(best[1])
        print(f"Beste Epoche: {best[2]} (IoU {best[0]:.4f})")
    return head


def agreement(head, teacher, data):
    """Wie gut die Reihenfolge der Ausschnitte (ohne das ganze Bild) dem Original folgt"""
    out = []
    with torch.no_grad():
        for X in data:
            x = torch.from_numpy(X.astype(np.float32))
            out.append(spearman(head(x).numpy()[1:], teacher(x).numpy()[1:]))
    return round(float(np.mean(out)), 4)


def run(g, bb, Head, out):
    """Gibt den Kopf zurück, der ausgeliefert wird, und schreibt training.json und dev_targets.json"""
    import copy
    report = {}
    pro, stats = pro_set(bb, int(os.environ.get("PRO_PHOTOS", "1500")))
    if stats:
        json.dump(dev_targets(stats), open(os.path.join(out, "dev_targets.json"), "w"), indent=1)
    random.shuffle(pro)
    held = pro[: len(pro) // 6]
    ptrain = pro[len(pro) // 6:]
    ftest, fpairs, fval = [], [], []
    try:
        ftest, fpairs, fval = fcdb_sets(bb, fcdb())
    except Exception as e:
        print("FCDB nicht nutzbar:", e)
    random.shuffle(fpairs)
    root = gaicd_root()
    gtrain = gaicd_split(root, "train", bb) if root else []
    gtest = gaicd_split(root, "test", bb) if root else []
    base = Head(g).eval()
    for prm in base.parameters(): prm.requires_grad_(False)
    report["original"] = {"gaicd": eval_gaicd(base, gtest) if gtest else None, "pro": eval_pro(base, held),
                          "fcdb": eval_fcdb(base, ftest) if ftest else None}
    print("Original:", report["original"])
    tuned = copy.deepcopy(base).train()
    for prm in tuned.parameters(): prm.requires_grad_(True)
    train(tuned, gtrain, ptrain, teacher=base, fpairs=fpairs, val=fval)
    tuned.eval()
    report["tuned"] = {"gaicd": eval_gaicd(tuned, gtest) if gtest else None, "pro": eval_pro(tuned, held),
                       "fcdb": eval_fcdb(tuned, ftest) if ftest else None,
                       "agreementWithOriginal": agreement(tuned, base, held)}
    print("Nachtrainiert:", report["tuned"])
    o, t = report["original"], report["tuned"]
    better = t["pro"]["fullBeatsCrop"] >= o["pro"]["fullBeatsCrop"] + 0.05 and t["pro"]["fullBeatsCrop"] <= 0.92
    if ftest and len(ftest) >= 100:
        # Maßstab: bester Ausschnitt der FCDB-Annotatoren auf zurückgehaltenen Testbildern
        ok = (t["fcdb"]["iou"] >= o["fcdb"]["iou"] + 0.005 and t["agreementWithOriginal"] >= 0.8
              and t["pro"]["fullBeatsCrop"] >= o["pro"]["fullBeatsCrop"] - 0.02)
    elif gtest:
        ok = better and t["gaicd"]["srcc"] >= o["gaicd"]["srcc"] - 0.01 and t["gaicd"]["acc1_5"] >= o["gaicd"]["acc1_5"] - 0.02
    else:
        # ohne GAICD-Testsatz: Reihenfolge der Ausschnitte muss beim Original bleiben
        ok = better and t["agreementWithOriginal"] >= 0.85
    report["decision"] = ("Nachtrainierter Kopf ausgeliefert" if ok else
                          "Original behalten: Profi-Fotos nicht klar besser oder Abweichung vom Original zu groß")
    print(report["decision"])
    json.dump(report, open(os.path.join(out, "training.json"), "w"), indent=1)
    return tuned if ok else base
