import pathlib, re, sys, zipfile, zlib, struct
src = pathlib.Path(sys.argv[1]).read_text()
out = pathlib.Path.home()/'dotfiles/telegram/kanagawa-plum.tdesktop-theme'
# same values as the Emacs palette in doom-config.org
c = dict(Base='1c1721', Mantle='141018', Crust='0d0a10', Surface0='38303f', Surface1='4d4554', Surface2='615869',
         Rosewater='c8c093', Flamingo='d9a594', Pink='d27e99', Mauve='957fb8', Red='e46876', Maroon='c34043',
         Peach='ffa066', Yellow='e6c384', Green='98bb6c', Teal='7aa89f', Sky='a3d4d5', Sapphire='7fb4ca',
         Blue='7e9cd8', Lavender='9cabca', Text='dcd7ba', Subtext1='c8c093', Subtext0='c8c093',
         Overlay2='727169', Overlay1='727169', Overlay0='625e5a')
seen = set()
def swap(m):
    for suffix in ('', 'Transparent', 'Shadow'):
        name = m[1][:len(m[1])-len(suffix)] if m[1].endswith(suffix) else None
        if name in c:
            seen.add(name); return f'ctp{m[1]}: #{c[name]}{m[2]};'
    raise SystemExit('unmapped ' + m[1])
s = re.sub(r'^ctp(\w+): #[0-9a-fA-F]{6}([0-9a-fA-F]{2})?;', lambda m: swap(type('M', (), {'__getitem__': lambda _, i: m[i] or ''})()), src, flags=re.M)
assert seen == set(c), set(c) - seen
s, n = re.subn(r'^ctpAccent: \w+;', 'ctpAccent: ctpMauve;', s, flags=re.M); assert n == 1
s = re.sub(r'^(shortname|wallpaper):.*\n', '', s, flags=re.M)
# Telegram's parser takes only `key: value;` and // comments: drop the headers, terminate every entry
s = re.sub(r'^(name|dark):.*\n', '', s, flags=re.M)
s = re.sub(r'^(\w+:[ \t]*(?:#[0-9a-fA-F]+|\w+))[ \t]*;?[ \t]*(?=//|$)', lambda m: m[1] + '; ', s, flags=re.M)
s = '// Kanagawa Plum\n' + re.sub(r'[ \t]+$', '', s, flags=re.M)
entry = re.compile(r'\w+: (#([0-9a-fA-F]{6}|[0-9a-fA-F]{8})|[A-Za-z_]\w*);( *//.*)?')
bad = [l for l in s.splitlines() if l.strip() and not l.startswith('//') and not entry.fullmatch(l)]
assert not bad, bad[:10]
for a, b in (('cptText', 'ctpText'), ('cptRed', 'ctpRed'), ('windowSubtextFg', 'windowSubTextFg')):  # upstream typos
    s = re.sub(rf': {a};', f': {b};', s)
s, n = re.subn(r'^titleBg: ctpSurface0;', 'titleBg: ctpBase;', s, flags=re.M); assert n == 1  # title bar = chat top bar
names = set(re.findall(r'^(\w+):', s, re.M))
unknown = set(re.findall(r'^\w+: ([A-Za-z_]\w*);', s, re.M)) - names
assert not unknown, unknown
print('entries', len(names), 'undefined references', unknown)
def chunk(t, d): return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t + d))
w = 64
png = (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, w, 8, 2, 0, 0, 0))
       + chunk(b'IDAT', zlib.compress((b'\0' + bytes.fromhex(c['Crust']) * w) * w)) + chunk(b'IEND', b''))
# my own tweaks: no title shadow, violet outgoing bubbles with content readable on violet
tweaks = dict(titleShadow='#00000000', msgOutBg='#55407a', msgOutBgSelected='#664e91',
              historyOutIconFg='ctpText', msgOutReplyBarColor='ctpText', msgOutReplyBarSelColor='ctpText',
              msgOutServiceFg='ctpText', msgOutDateFg='#cbc3dc', msgOutMonoFg='ctpSky',
              historyLinkOutFg='ctpSky', msgWaveformOutActive='ctpText', msgWaveformOutInactive='ctpOverlay1')
for k, v in tweaks.items():
    s, n = re.subn(rf'^{k}: [#\w]+;', f'{k}: {v};', s, flags=re.M); assert n == 1, k
# a reference only resolves if its target comes earlier, so inline any forward reference
vals, lines = dict(re.findall(r'^(\w+): ([#\w]+);', s, re.M)), s.split('\n')
done = set()
for i, line in enumerate(lines):
    e = re.match(r'(\w+): ([#\w]+);(.*)', line)
    if not e: continue
    k, v, rest = e.groups()
    if not v.startswith('#') and v not in done:
        t = v
        while not t.startswith('#') and t not in done: t = vals[t]
        print('forward', k, v, '->', t); lines[i] = f'{k}: {t};{rest}'
    done.add(k)
s = '\n'.join(lines)
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    z.writestr('colors.tdesktop-theme', s); z.writestr('tiled.png', png)
left = set(re.findall(r'#([0-9a-f]{6})', s.lower())) - set(c.values()) - {v[1:7] for v in tweaks.values() if v.startswith("#")}
assert not left, left
print(out)
