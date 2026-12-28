# damage.py <disc BDMV> <out disc> <seed> <kind>: copy of the menu data with random damage, streams linked.
import os,sys,random,shutil,zipfile,io
src,out,seed,kind=sys.argv[1:]; R=random.Random(int(seed)); D=out+'/BDMV'
shutil.copytree(src,D,ignore=shutil.ignore_patterns('STREAM','BACKUP','AUXDATA')); os.symlink(src+'/STREAM',D+'/STREAM')
def hurt(b,n):
    b=bytearray(b)
    for _ in range(n):
        if b: 
            p=R.randrange(len(b)) if R.random()<.6 else R.randrange(min(len(b),300)); b[p]=R.choice([R.randrange(256),b[p]^(1<<R.randrange(8)),0,255])
    return bytes(b)
def files(d,*ext): return sorted(os.path.join(r,f) for r,_,fs in os.walk(D+'/'+d) for f in fs if f.endswith(ext))
def put(p,n):
    b=open(p,'rb').read(); open(p,'wb').write(hurt(b,n))
if kind=='nav':
    for p in R.sample(files('PLAYLIST','.mpls'),3)+R.sample(files('CLIPINF','.clpi'),3): put(p,R.randint(1,6))
elif kind=='index': put(D+'/'+R.choice(['index.bdmv','MovieObject.bdmv']),R.randint(1,4))
elif kind=='bdjo':
    for p in files('BDJO','.bdjo'): put(p,R.randint(1,3))
elif kind=='jarraw':
    for p in files('JAR','.jar'): put(p,R.randint(1,20))
elif kind=='assets':
    for p in files('JAR','.xml','.png','.jpg','.properties','.otf','.ttf','.zip'): put(p,R.randint(1,5))
elif kind in('class','jarres'):
    for p in files('JAR','.jar'):
        z=zipfile.ZipFile(p); o=io.BytesIO(); w=zipfile.ZipFile(o,'w',zipfile.ZIP_DEFLATED)
        for i in z.infolist():
            b=z.read(i); cls=i.filename.endswith('.class')
            if not i.filename.startswith('META-INF') and cls==(kind=='class') and R.random()<.08: b=hurt(b,R.randint(1,3))
            w.writestr(i.filename,b)
        w.close(); open(p,'wb').write(o.getvalue())
