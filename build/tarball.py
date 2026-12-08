"""Write a tar archive with neutral ownership (root:root) and Unix modes:
0755 for folders, ELF files and scripts, 0644 for everything else.
    python tarball.py <out.tar[.gz|.xz]> <folder> [<folder> ...]
Each folder is stored under its own name."""
import os, sys, tarfile

def mode_for(path):
    if os.path.isdir(path):
        return 0o755
    with open(path, 'rb') as f:
        head = f.read(4)
    return 0o755 if head == b'\x7fELF' or head[:2] == b'#!' else 0o644

def main():
    out, folders = sys.argv[1], sys.argv[2:]
    kind = 'w:gz' if out.endswith('.gz') else 'w:xz' if out.endswith('.xz') else 'w'
    with tarfile.open(out, kind, format=tarfile.PAX_FORMAT) as t:
        for folder in folders:
            base = os.path.dirname(os.path.abspath(folder))
            for dirpath, dirnames, filenames in os.walk(folder):
                dirnames.sort()
                for name in [''] + sorted(filenames):
                    p = os.path.join(dirpath, name) if name else dirpath
                    info = t.gettarinfo(p, os.path.relpath(p, base).replace(os.sep, '/'))
                    info.uid = info.gid = 0
                    info.uname = info.gname = 'root'
                    info.mode = mode_for(p)
                    if info.isfile():
                        with open(p, 'rb') as f:
                            t.addfile(info, f)
                    else:
                        t.addfile(info)

main()
