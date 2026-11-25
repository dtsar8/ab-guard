#!/usr/bin/env python3
#//=============================================================================
#// DE: Plattform-Schutzliste fuer SU (ohne KI, deterministisch, nur lesend):
#//     Seeds = installierte Pakete nach Muster (L4T/JetPack/CUDA/TensorRT,
#//     docker/nvidia-container, protect-seeds.conf) + Pakete der Host-Dateien
#//     aus nvidia-container CSV (devices/drivers/l4t.csv) + Seeds-Datei.
#//     Abschluss ueber Depends/Pre-Depends der INSTALLIERTEN Pakete, inkl.
#//     Basis-OS (libc6, systemd, libssl3 …), dann ganze Quellpakete
#//     (libc6 gesperrt → libc-bin, locales mit).
#// EN: Platform protect list for SU (no AI, deterministic, read-only):
#//     seeds by pattern + packages of nvidia-container CSV host files + seeds
#//     file; closure over installed deps incl. base OS; whole source packages.
#//
#// History:
#//   25.11.2026 V1.0.1 Change: [levelN]/@closure (Schutzstufe) ignorieren
#//   31.10.2026 V1.0.0 Neu (ersetzt Scan aller Szenarien)
#//
#// Usage: protected_platform.py PATTERNS_FILE SEEDS_FILE CSV_DIR OUT_FILE
#//   OUT: pkg<TAB>version<TAB>via   (via = seed | csv | <parent> | src:<source>)
#//=============================================================================
import fnmatch
import glob
import os
import re
import subprocess
import sys
from datetime import datetime


def read_list(path):
    out = []
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                line = line.split("#", 1)[0].strip()
                # DE/EN: Sektionen [levelN] und Marker @closure (Schutzstufe) ueberspringen.
                if line and not line.startswith(("[", "@")):
                    out.append(line)
    except OSError:
        pass
    return out


def dpkg_installed():
    fmt = "${Package}\t${Version}\t${source:Package}\t${Depends}, ${Pre-Depends}\t${Provides}\t${db:Status-Abbrev}\n"
    res = subprocess.run(["dpkg-query", "-W", "-f=" + fmt], capture_output=True, text=True, check=False)
    ver, src, deps, prov = {}, {}, {}, {}
    for line in res.stdout.splitlines():
        f = line.split("\t")
        if len(f) < 6 or not f[5].startswith(("ii", "hi")):
            continue
        p = f[0]
        ver[p], src[p], deps[p] = f[1], f[2] or p, f[3]
        for x in f[4].split(","):
            x = re.sub(r"\(.*?\)", "", x).strip()
            if x:
                prov.setdefault(x, p)
    return ver, src, deps, prov


def resolve(field, ver, prov):
    # DE/EN: "a | b" → erste installierte Alternative (auch via Provides).
    out = []
    for alt in field.split(","):
        for n in alt.split("|"):
            n = re.sub(r"\(.*?\)", "", n).strip().split(":")[0]
            if not n:
                continue
            if n in ver:
                out.append(n)
                break
            if n in prov:
                out.append(prov[n])
                break
    return out


def csv_packages(csv_dir):
    paths = []
    for f in sorted(glob.glob(os.path.join(csv_dir, "*.csv"))):
        for line in read_list(f):
            parts = [x.strip() for x in line.split(",")]
            if len(parts) >= 2 and parts[1].startswith("/"):
                paths.append(parts[1])
    pkgs = set()
    # DE/EN: dpkg -S in Bloecken (ein Aufruf je 200 Pfade).
    for i in range(0, len(paths), 200):
        res = subprocess.run(["dpkg", "-S"] + paths[i:i + 200], capture_output=True, text=True, check=False)
        for line in res.stdout.splitlines():
            if ": " not in line:
                continue
            for p in line.split(": ", 1)[0].split(","):
                pkgs.add(p.strip().split(":")[0])
    return pkgs


def main():
    if len(sys.argv) != 5:
        print("usage: protected_platform.py PATTERNS SEEDS CSV_DIR OUT", file=sys.stderr)
        return 2
    pat_file, seeds_file, csv_dir, out_file = sys.argv[1:]
    ver, src, deps, prov = dpkg_installed()
    pats = read_list(pat_file)
    via = {}
    for p in ver:
        if any(fnmatch.fnmatch(p, x) for x in pats):
            via[p] = "seed"
    for p in read_list(seeds_file):
        if p in ver:
            via.setdefault(p, "seed")
    for p in csv_packages(csv_dir):
        if p in ver:
            via.setdefault(p, "csv")
    seeds = sorted(via)
    queue = list(seeds)
    while queue:
        p = queue.pop()
        for d in resolve(deps.get(p, ""), ver, prov):
            if d not in via:
                via[d] = p
                queue.append(d)
    blocked_src = {src[p] for p in via}
    for p in ver:
        if p not in via and src[p] in blocked_src:
            via[p] = "src:" + src[p]
    tmp = out_file + ".tmp"
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write("# protected packages %s name=platform seeds=%d total=%d\n"
                 % (datetime.now().astimezone().isoformat(timespec="seconds"), len(seeds), len(via)))
        fh.write("# seeds: %s\n" % " ".join(seeds))
        fh.write("# pkg<TAB>version<TAB>via\n")
        for p in sorted(via):
            fh.write("%s\t%s\t%s\n" % (p, ver[p], via[p]))
    os.chmod(tmp, 0o644)
    os.replace(tmp, out_file)
    print("seeds=%d total=%d" % (len(seeds), len(via)))
    return 0 if seeds else 1


if __name__ == "__main__":
    sys.exit(main())
