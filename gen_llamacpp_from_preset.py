import configparser, os
HOME=os.path.expanduser('~')
INI=f'{HOME}/AI/llama-swap/models-preset.ini'
MDIR=f'{HOME}/AI/llama-swap/models.d'
BIN=f'{HOME}/AI/llama-swap/engines/llamacpp/bin/llama-server'
SKIP={'sleep-idle-seconds'}   # router-only flag
c=configparser.ConfigParser()
c.optionxform=str            # keep key case
c.read(INI)
defaults=dict(c['*']) if c.has_section('*') else {}
written=[]
for sec in c.sections():
    if sec=='*': continue
    cfg=dict(defaults); cfg.update(dict(c[sec]))
    if not cfg.get('model'): continue
    lines=['models:', f'  {sec}:', '    cmd: |', f'      {BIN}',
           '      --host 127.0.0.1 --port ${PORT}']
    lines.append(f"      --model {cfg['model']}")
    for k in sorted(cfg):
        if k=='model' or k in SKIP: continue
        v=str(cfg[k]).strip()
        if v=='': continue
        lines.append(f'      --{k} {v}')
    lines.append('      --jinja -fa on --load-mode none --media-allow-private-urls')
    lines.append(f'      --alias {sec}')
    lines.append('    env:')
    lines.append('      - HSA_OVERRIDE_GFX_VERSION=11.5.1')
    lines.append('      - ROCBLAS_USE_HIPBLASLT=1')
    lines.append(f'      - LD_LIBRARY_PATH={os.path.dirname(BIN)}')
    lines.append('    checkEndpoint: /health')
    lines.append(f'    useModelName: {sec}')
    lines.append('    ttl: 900')
    out=os.path.join(MDIR, f'{sec}.yaml')
    open(out,'w').write('\n'.join(lines)+'\n')
    written.append(sec)
print('wrote', len(written), 'llama.cpp entries:')
for s in written: print('  ', s)
