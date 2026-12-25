import os, subprocess
from paste import *
home = os.path.expanduser('~/stranger'); os.makedirs(home)
sh = Shell(home)
out, n = None, 0
for f in fences():
    if f.runnable:
        out = sh.paste(f, [1] if 'PAYMENT_HANDLER=buggy' in f else None); n += 1
    else:
        got = [l.strip() for l in out.split('\n')]
        missing = [l for l in f.split('\n') if l.strip() and l.strip() not in got]
        need(not missing, f'the output shown in the README is in the real output; missing: {missing}')
need(n == 3, 'the README has 3 blocks with commands')
sh.paste(inline('docker compose down --rmi local'))
need(subprocess.run(['docker', 'ps', '-aq'], capture_output=True, text=True).stdout == '', 'no container is left')
