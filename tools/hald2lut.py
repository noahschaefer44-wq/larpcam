import sys, os, glob, json, numpy as np
from PIL import Image
src, dst = sys.argv[1], sys.argv[2]
cats = {'bw': 'Schwarzweiß', 'colorslide': 'Dia', 'instant_consumer': 'Sofortbild', 'instant_pro': 'Sofortbild Pro',
        'negative_color': 'Negativ', 'negative_new': 'Negativ neu', 'negative_old': 'Negativ alt',
        'picturefx': 'Effekte', 'print': 'Kinokopie', 'various': 'Verschiedenes'}
N = 33
index = []
def pretty(s):
    s = s.replace('_', ' ').replace('-', ' ')
    words = []
    for w in s.split():
        words.append(w if any(c.isdigit() for c in w) or w in '+-' else w.capitalize())
    return ' '.join(words)
for path in sorted(glob.glob(os.path.join(src, '*', '*.png'))):
    cat = os.path.basename(os.path.dirname(path))
    if cat not in cats: continue
    im = np.asarray(Image.open(path).convert('RGB'), dtype=np.float32) / 255
    side = im.shape[0]
    level = round(side ** (1/3))
    M = level * level
    if level ** 3 != side: print('skip', path, side); continue
    cube = im.reshape(-1, 3).reshape(M, M, M, 3)  # [b][g][r]
    x = np.linspace(0, M - 1, N)
    i0 = np.floor(x).astype(int); i1 = np.minimum(i0 + 1, M - 1); f = (x - i0)
    def interp(c, axis):
        a = np.take(c, i0, axis=axis); b = np.take(c, i1, axis=axis)
        shape = [1] * c.ndim; shape[axis] = N
        return a + (b - a) * f.reshape(shape)
    c = interp(interp(interp(cube, 0), 1), 2)
    data = np.clip(np.round(c * 255), 0, 255).astype(np.uint8)  # [b][g][r][3]
    name = os.path.splitext(os.path.basename(path))[0]
    fid = f'{cat}__{name}'.replace('+', 'plus').replace(' ', '_')
    data.tofile(os.path.join(dst, fid + '.lut'))
    index.append({'id': fid, 'name': pretty(name), 'category': cats[cat]})
json.dump(index, open(os.path.join(dst, 'index.json'), 'w'), ensure_ascii=False)
print(len(index))
