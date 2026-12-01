"""Replay canonical v3 file 80 + v4/v5/v6 (90-132) in tested dependency order.
Usage: python3 migrations/replay/replay_v4_v6.py <DSN> <logfile>
Skips files already in meta.migration_execution; each file runs in one transaction.
"""
import subprocess, sys, re, hashlib, glob, os
DSN, LOG = sys.argv[1], sys.argv[2]
ROOT=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(os.path.join(ROOT,'migrations'))
commit = subprocess.check_output(['git','-C',ROOT,'rev-parse','HEAD'],text=True).strip()
ORDER=[80,90,91,92,93,95,96,94,97,98,99,100,101,103,104,105,107,108,110,109,111,112,113,102,106,114,115,117,118,116,119,120,122,121]+list(range(123,133))
byn={int(os.path.basename(f).split('_')[0]):f for f in glob.glob('canonical-v*/normalized/*.sql') if os.path.basename(f).split('_')[0].isdigit()}
def q(sql): return subprocess.run(['psql',DSN,'-Atqc',sql],capture_output=True,text=True).stdout.strip()
done=set(q("select migration_name from meta.migration_execution").split('\n'))
log=open(LOG,'w')
for n in ORDER:
    f=byn[n]; name=os.path.basename(f)
    if name in done: log.write(f"SKIP {name}\n"); continue
    own=re.search(r'(?im)^\s*(begin|commit)\s*;',open(f).read())
    p=subprocess.run(['psql',DSN,'-X','-q','-v','ON_ERROR_STOP=1']+([] if own else ['-1'])+['-f',f],capture_output=True,text=True)
    if p.returncode: log.write(f"FAIL {name}\n{p.stderr[-800:]}\n"); sys.exit(1)
    sha=hashlib.sha256(open(f,'rb').read()).hexdigest()
    q(f"insert into meta.migration_execution(migration_name,sha256,git_commit) values ('{name}','{sha}','{commit}')")
    log.write(f"OK {name}\n"); log.flush()
log.write("ALLDONE\n")
