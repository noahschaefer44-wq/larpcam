import sys, h5py, numpy as np, torch, torch.nn as nn, torch.nn.functional as F
import coremltools as ct

def load(path):
    f = h5py.File(path, 'r'); w = {}
    f.visititems(lambda n, o: w.__setitem__(n.split('/')[-1].replace(':0', '') if False else n, np.array(o)) if isinstance(o, h5py.Dataset) else None)
    g = lambda layer, p: w[f'{layer}/{layer}/{p}:0']
    return g

class BN(nn.Module):
    def __init__(s, g, name, c):
        super().__init__()
        s.bn = nn.BatchNorm2d(c, eps=1e-3)
        s.bn.weight.data = torch.tensor(g(name, 'gamma')); s.bn.bias.data = torch.tensor(g(name, 'beta'))
        s.bn.running_mean.data = torch.tensor(g(name, 'moving_mean')); s.bn.running_var.data = torch.tensor(g(name, 'moving_variance'))
    def forward(s, x): return s.bn(x)

class Net(nn.Module):
    def __init__(s, g):
        super().__init__()
        k = g('conv1', 'kernel')  # (3,3,in,out)
        s.c1 = nn.Conv2d(3, 32, 3, 2, 0, bias=False); s.c1.weight.data = torch.tensor(k.transpose(3, 2, 0, 1))
        s.b1 = BN(g, 'conv1_bn', 32)
        cfg = [(64,1),(128,2),(128,1),(256,2),(256,1),(512,2),(512,1),(512,1),(512,1),(512,1),(512,1),(1024,2),(1024,1)]
        s.blocks = nn.ModuleList(); cin = 32
        for i, (cout, st) in enumerate(cfg, 1):
            dk = g(f'conv_dw_{i}', 'depthwise_kernel')  # (3,3,cin,1)
            dw = nn.Conv2d(cin, cin, 3, st, 0, groups=cin, bias=False); dw.weight.data = torch.tensor(dk.transpose(2, 3, 0, 1))
            pk = g(f'conv_pw_{i}', 'kernel')  # (1,1,cin,cout)
            pw = nn.Conv2d(cin, cout, 1, 1, 0, bias=False); pw.weight.data = torch.tensor(pk.transpose(3, 2, 0, 1))
            s.blocks.append(nn.ModuleList([dw, BN(g, f'conv_dw_{i}_bn', cin), pw, BN(g, f'conv_pw_{i}_bn', cout)]))
            s.blocks[-1].stride = st
            cin = cout
        s.fc = nn.Linear(1024, 10)
        s.fc.weight.data = torch.tensor(g('dense_1', 'kernel').T); s.fc.bias.data = torch.tensor(g('dense_1', 'bias'))
    def forward(s, x):
        # Keras-Vorverarbeitung: x / 127.5 - 1, Eingabe 0..255
        x = x / 127.5 - 1.0
        x = F.pad(x, (0, 1, 0, 1)); x = F.relu6(s.b1(s.c1(x)))
        for b in s.blocks:
            dw, bn1, pw, bn2 = b
            x = F.pad(x, (0, 1, 0, 1)) if b.stride == 2 else F.pad(x, (1, 1, 1, 1))
            x = F.relu6(bn1(dw(x))); x = F.relu6(bn2(pw(x)))
        x = x.mean(dim=(2, 3))
        return F.softmax(s.fc(x), dim=1)

src, out, desc = sys.argv[1], sys.argv[2], sys.argv[3]
net = Net(load(src)).eval()
ex = torch.rand(1, 3, 224, 224) * 255
with torch.no_grad():
    p = net(ex); print('probs', p.numpy().round(3), 'mean', float((p * torch.arange(1, 11)).sum()))
tr = torch.jit.trace(net, ex)
m = ct.convert(tr, inputs=[ct.ImageType(name='image', shape=(1, 3, 224, 224), scale=1.0, color_layout=ct.colorlayout.RGB)],
               outputs=[ct.TensorType(name='scores')], convert_to='mlprogram', compute_precision=ct.precision.FLOAT16,
               minimum_deployment_target=ct.target.iOS17)
m.short_description = desc
m.author = 'idealo internet GmbH (Apache 2.0), umgewandelt für Bildsucher'
m.save(out)
print('saved', out)
