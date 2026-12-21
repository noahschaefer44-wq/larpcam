"""Lädt die vortrainierten GAIC-Gewichte (MobileNetV2, Zeng et al., MIT-Lizenz, Fassung von bo-zhang-cs),
baut das Netz ohne die CUDA-Erweiterungen nach und wandelt es in zwei Core-ML-Modelle:
  GAIC.mlpackage      Bild -> Merkmalskarte (16 Kanäle, 1/16 Auflösung), läuft auf der Neural Engine
  GAICHead.mlpackage  N x 32 x 9 x 9 ausgerichtete Merkmale -> N Bewertungen
RoIAlign/RoDAlign rechnet die App in Swift (gaic_ops.py ist die Referenz dazu).
Zusätzlich entstehen Referenzwerte für die Testbilder, gegen die der App-Test prüft."""
import glob, json, os, subprocess, sys, zipfile
import numpy as np
import torch, torch.nn as nn, torch.nn.functional as F
from torchvision.models import mobilenet_v2
from PIL import Image

sys.path.insert(0, os.path.dirname(__file__))
import gaic_ops

OUT = sys.argv[1] if len(sys.argv) > 1 else "gaic-out"
os.makedirs(OUT, exist_ok=True)
FILE_ID = "1U_8C9oWOBT64LHtxZP1_0Uo9Ndw0QLsJ"
REDDIM, ALIGN = 16, 9


def weights():
    hits = glob.glob("gaic-weights/**/GAIC-mobilenetv2-reddim16.pth", recursive=True)
    if hits:
        return hits[0]
    os.makedirs("gaic-weights", exist_ok=True)
    subprocess.check_call(["gdown", FILE_ID, "-O", "gaic-weights/download"])
    p = "gaic-weights/download"
    if zipfile.is_zipfile(p):
        zipfile.ZipFile(p).extractall("gaic-weights")
    else:
        os.rename(p, "gaic-weights/GAIC-mobilenetv2-reddim16.pth")
    print("Inhalt:", glob.glob("gaic-weights/**/*", recursive=True))
    hits = glob.glob("gaic-weights/**/GAIC-mobilenetv2-reddim16.pth", recursive=True)
    if not hits:
        sys.exit("GAIC-mobilenetv2-reddim16.pth nicht gefunden")
    return hits[0]


class Base(nn.Module):
    def __init__(self):
        super().__init__()
        m = mobilenet_v2(weights=None)
        self.feature3 = nn.Sequential(m.features[:7])
        self.feature4 = nn.Sequential(m.features[7:14])
        self.feature5 = nn.Sequential(m.features[14:-1])


class GAIC(nn.Module):
    def __init__(self):
        super().__init__()
        self.Feat_ext = Base()
        self.DimRed = nn.Conv2d(448, REDDIM, kernel_size=1)
        self.FC_layers = nn.Sequential(
            nn.Sequential(nn.Conv2d(REDDIM * 2, 768, kernel_size=ALIGN), nn.ReLU()),
            nn.Sequential(nn.Conv2d(768, 128, kernel_size=1), nn.ReLU()),
            nn.Conv2d(128, 1, kernel_size=1))


class Backbone(nn.Module):
    """Eingang RGB 0…1, Normalisierung wie beim Training (ImageNet)"""
    def __init__(self, g):
        super().__init__()
        self.g = g
        self.register_buffer("mean", torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer("std", torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))

    def forward(self, x):
        x = (x - self.mean) / self.std
        b = self.g.Feat_ext
        f3 = b.feature3(x)
        f4 = b.feature4(f3)
        f5 = b.feature5(f4)
        f3 = F.interpolate(f3, scale_factor=0.5, mode="bilinear", align_corners=True)
        f5 = F.interpolate(f5, scale_factor=2.0, mode="bilinear", align_corners=True)
        return self.g.DimRed(torch.cat((f3, f4, 0.5 * f5), 1))


class Head(nn.Module):
    def __init__(self, g):
        super().__init__()
        self.fc = g.FC_layers

    def forward(self, x):
        return self.fc(x).reshape(-1)


def generate_anchors(im_w, im_h, bins=12):
    out = []
    sh, sw = im_h / bins, im_w / bins
    for x1 in range(0, bins // 3):
        for y1 in range(0, bins // 3):
            for x2 in range(bins // 3 * 2, bins):
                for y2 in range(bins // 3 * 2, bins):
                    area = (x2 - x1) * (y2 - y1) / float(bins * bins)
                    ar = (y2 - y1) * sh / ((x2 - x1) * sw)
                    if area > 0.4999 and 0.5 < ar < 2.0:
                        out.append([int(sw * (0.5 + x1)), int(sh * (0.5 + y1)), int(sw * (0.5 + x2)), int(sh * (0.5 + y2))])
    return out


def main():
    g = GAIC()
    sd = torch.load(weights(), map_location="cpu")
    missing, unexpected = g.load_state_dict(sd, strict=False)
    print("fehlend:", missing, "\nübrig:", unexpected)
    assert not missing, "Gewichte passen nicht"
    g.eval()
    bb, head = Backbone(g).eval(), Head(g).eval()
    if os.environ.get("TRAIN") == "1":
        import train_gaic
        head = train_gaic.run(g, bb, Head, OUT).eval()

    # Referenzwerte auf den Testbildern
    refs = {}
    tests = sorted(glob.glob("LarpCamTests/Photos/*.jpg"))
    for p in tests:
        im = Image.open(p).convert("RGB")
        w0, h0 = im.size
        s = 256.0 / min(w0, h0)
        h, w = round(h0 * s / 32) * 32, round(w0 * s / 32) * 32
        x = torch.from_numpy(np.asarray(im.resize((w, h), Image.LANCZOS), dtype=np.float32) / 255).permute(2, 0, 1)[None]
        with torch.no_grad():
            feat = bb(x)[0].numpy()
            anchors = generate_anchors(w, h)
            fs = np.stack([gaic_ops.features(feat, a, ALIGN, 1 / 16) for a in anchors])
            scores = head(torch.from_numpy(fs)).numpy()
        i = int(np.argmax(scores))
        refs[os.path.splitext(os.path.basename(p))[0]] = {
            "size": [w, h], "anchors": anchors, "scores": [round(float(v), 5) for v in scores],
            "best": [a / d for a, d in zip(anchors[i], [w, h, w, h])]}
        print(os.path.basename(p), w, h, len(anchors), "beste", anchors[i], "Wert", float(scores[i]))
    json.dump(refs, open(os.path.join(OUT, "gaic_ref.json"), "w"))

    import coremltools as ct
    shapes = [(1, 3, 352, 256), (1, 3, 256, 352), (1, 3, 256, 256), (1, 3, 448, 256),
              (1, 3, 256, 448), (1, 3, 320, 256), (1, 3, 256, 320)]
    traced = torch.jit.trace(bb, torch.rand(1, 3, 352, 256))
    m = ct.convert(traced, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS17,
                   inputs=[ct.ImageType(name="image", shape=ct.EnumeratedShapes(shapes=shapes, default=shapes[0]),
                                        scale=1 / 255.0, color_layout=ct.colorlayout.RGB)],
                   outputs=[ct.TensorType(name="features", dtype=np.float32)],
                   compute_precision=ct.precision.FLOAT16)
    m.short_description = "GAIC Merkmale (MobileNetV2, Zeng et al. 2020, MIT)"
    m.save(os.path.join(OUT, "GAIC.mlpackage"))

    th = torch.jit.trace(head, torch.rand(8, REDDIM * 2, ALIGN, ALIGN))
    n = ct.RangeDim(lower_bound=1, upper_bound=4096, default=64)
    mh = ct.convert(th, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS17,
                    inputs=[ct.TensorType(name="rois", shape=(n, REDDIM * 2, ALIGN, ALIGN), dtype=np.float32)],
                    outputs=[ct.TensorType(name="scores", dtype=np.float32)],
                    compute_precision=ct.precision.FLOAT16)
    mh.save(os.path.join(OUT, "GAICHead.mlpackage"))
    print("fertig")


if __name__ == "__main__":
    main()
