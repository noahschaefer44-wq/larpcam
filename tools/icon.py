from PIL import Image, ImageDraw
S = 4096
img = Image.new('RGB', (S, S), (10, 10, 11))
d = ImageDraw.Draw(img)
Y = (255, 214, 10); W = (244, 242, 238)
# Rahmen-Eckwinkel: das Zeichen von Bildsucher
m = int(S * 0.22); L = int(S * 0.17); t = int(S * 0.052)
x0, y0, x1, y1 = m, m, S - m, S - m
def corner(x, y, dx, dy):
    d.rounded_rectangle([min(x, x + dx * L), min(y, y + dy * t), max(x, x + dx * L), max(y, y + dy * t)], radius=t // 2, fill=Y)
    d.rounded_rectangle([min(x, x + dx * t), min(y, y + dy * L), max(x, x + dx * t), max(y, y + dy * L)], radius=t // 2, fill=Y)
corner(x0, y0, 1, 1); corner(x1, y0, -1, 1); corner(x0, y1, 1, -1); corner(x1, y1, -1, -1)
# Zielpunkt auf dem oberen rechten Drittel-Schnittpunkt
cx = x0 + (x1 - x0) * 2 / 3; cy = y0 + (y1 - y0) / 3
r = S * 0.062
d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=W)
img = img.resize((1024, 1024), Image.LANCZOS)
img.save('larpcam/Bildsucher/Assets.xcassets/AppIcon.appiconset/AppIcon.png')
img.resize((256, 256), Image.LANCZOS).save('/tmp/icon_preview.png')
