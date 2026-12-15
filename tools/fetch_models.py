"""Lädt die Core-ML-Modelle für LarpCam von Hugging Face und kompiliert sie zu .mlmodelc.
Läuft im GitHub-Build auf macOS. Fehlt ein Modell, baut die App trotzdem, nur ohne diese Funktion."""
import glob, os, shutil, subprocess, sys, zipfile
from huggingface_hub import snapshot_download

OUT = "LarpCam/MLModels"
TMP = "/tmp/larpcam-models"

SOURCES = {
    "LaMa": [
        ("mlboydaisuke/coreml-zoo", ["lama/*"]),
        ("Dadm-n/lama-dilated-coreml", None),
    ],
    "ESRGAN": [
        ("mlboydaisuke/Real-ESRGAN-x4-CoreML", None),
        ("LocalMuseAI/coreml-realesrgan-x4plus", None),
    ],
    "Depth": [
        ("apple/coreml-depth-anything-v2-small", ["DepthAnythingV2SmallF16.mlpackage/*"]),
        ("apple/coreml-depth-anything-small", ["DepthAnythingSmallF16.mlpackage/*"]),
    ],
}


def find_package(root):
    for z in glob.glob(os.path.join(root, "**", "*.zip"), recursive=True):
        with zipfile.ZipFile(z) as f:
            f.extractall(os.path.dirname(z))
    pk = [p for p in glob.glob(os.path.join(root, "**", "*.mlpackage"), recursive=True)
          if "__MACOSX" not in p]
    mc = [p for p in glob.glob(os.path.join(root, "**", "*.mlmodelc"), recursive=True)
          if "__MACOSX" not in p]
    # größtes Paket nehmen, falls mehrere Varianten drin sind
    pk.sort(key=lambda p: -sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(p) for f in fs))
    return (pk[0] if pk else None), (mc[0] if mc else None)


def describe(path):
    try:
        import coremltools as ct
        spec = ct.utils.load_spec(path)
        d = spec.description
        for kind, items in (("in", d.input), ("out", d.output)):
            for i in items:
                print(f"    {kind}: {i.name}  {str(i.type).strip().replace(chr(10), ' ')[:220]}")
    except Exception as e:
        print("    (keine Beschreibung)", e)


os.makedirs(OUT, exist_ok=True)
for name, sources in SOURCES.items():
    done = False
    for repo, patterns in sources:
        try:
            print(f"== {name}: {repo}")
            local = snapshot_download(repo, allow_patterns=patterns, local_dir=os.path.join(TMP, name, repo.replace("/", "_")))
            pkg, compiled = find_package(local)
            target = os.path.join(OUT, name + ".mlmodelc")
            shutil.rmtree(target, ignore_errors=True)
            if pkg:
                describe(pkg)
                build = os.path.join(TMP, "compiled", name)
                shutil.rmtree(build, ignore_errors=True)
                os.makedirs(build)
                subprocess.run(["xcrun", "coremlc", "compile", pkg, build], check=True)
                made = glob.glob(os.path.join(build, "*.mlmodelc"))[0]
                shutil.move(made, target)
            elif compiled:
                shutil.copytree(compiled, target)
            else:
                print("   kein Modell gefunden")
                continue
            size = sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(target) for f in fs)
            print(f"   OK {target}  {size / 1e6:.0f} MB")
            done = True
            break
        except Exception as e:
            print("   Fehler:", e)
    if not done:
        print(f"!! {name} fehlt")
sys.exit(0)
