#!/usr/bin/env python3
"""photo-plan.py - plan (and later apply) the new photo layout.

  plan   (default) reads the current folders, writes an editable plan, changes NOTHING
           python3 photo-plan.py plan  [--src /hdd16tb/public/data]
           -> /root/photo-plan.tsv  (one line per folder: action, source, destination, note)
           -> /root/photo-plan.txt  (human summary + every line that needs your eye)
  apply  copies according to the (possibly edited) plan; never deletes or changes the source
           python3 photo-plan.py apply [--dst /tank/photos] [--include-review]

New layout:
  library/YYYY/YYYY-MM-DD Event/raw/      Originals/<event>          (NEF + XMP + camera JPG)
  library/YYYY/YYYY-MM-DD Event/edited/   Photos/YYYY/<event> whose date matches an Originals event
  library/YYYY/<YYYY-MM-DD Event>/        Photos/YYYY/<event> with no matching original (own event)
  library/YYYY/YYYY Diverse/              loose files directly in Photos/YYYY
  videos/YYYY/                            Videos/YYYY
Anything else in the source is listed as UNMAPPED (e.g. the .NET code -> users/rumbu/dev, by hand).
"""
import argparse, csv, os, re, subprocess, sys, difflib
from collections import Counter

DATE = re.compile(r"^(\d{4})[.\-_ ]?(\d{2})[.\-_ ]?(\d{2})(?:[.\-_ ]+(.*))?$")
YEAR = re.compile(r"^(19|20)\d{2}$")
YEARTITLE = re.compile(r"^((?:19|20)\d{2})[.\-_ ]+(.+)$")      # '2005.Diverse', '2018 Diverse', '2007.Rares'
SKIP = {".cache", ".photoprism", ".thumbnails", "@eaDir", ".Trash-1000"}   # app caches: not copied

def say(msg): print(msg, flush=True)

def parse(name):
    """'2012.06.22.Grecia' -> ('2012-06-22', 'Grecia'); None if the name has no date."""
    m = DATE.match(name.strip())
    if not m: return None
    y, mo, d, title = m.groups()
    if not (1 <= int(mo) <= 12 and 1 <= int(d) <= 31): return None
    title = re.sub(r"\s+", " ", (title or "").replace("_", " ")).strip(" .-")
    return f"{y}-{mo}-{d}", title

def event_name(date, title): return f"{date} {title}".strip()

def dirs(p): return sorted(e.name for e in os.scandir(p) if e.is_dir()) if os.path.isdir(p) else []
def files(p): return sorted(e.name for e in os.scandir(p) if e.is_file()) if os.path.isdir(p) else []

def size_gb(path):
    try: return int(subprocess.check_output(["du", "-sb", path], stderr=subprocess.DEVNULL).split()[0]) / 1e9
    except Exception: return 0.0

def plan(src):
    rows, review = [], []
    O, P, V = (os.path.join(src, x) for x in ("Originals", "Photos", "Videos"))
    say(f"[1/5] Reading Originals/ ...")
    originals = {}                                  # date -> list of (event, srcpath)
    for name in dirs(O):
        if name in SKIP:
            rows.append(["skip", f"Originals/{name}", "", "app cache - not copied"]); continue
        p = parse(name)
        if p:
            date, title = p; ev = event_name(date, title)
            originals.setdefault(date, []).append((ev, name))
            rows.append(["copy", f"Originals/{name}", f"library/{date[:4]}/{ev}/raw", "original event"])
        else:
            rows.append(["review", f"Originals/{name}", f"library/UNSORTED/{name}/raw", "no date in folder name"])
            review.append(rows[-1])
    say(f"      ✓ {sum(len(v) for v in originals.values())} dated events")

    say(f"[2/5] Reading Photos/ and matching to Originals by date ...")
    for year in dirs(P):
        yp = os.path.join(P, year)
        if year in SKIP:
            rows.append(["skip", f"Photos/{year}", "", "app cache - not copied"]); continue
        if year == "Incoming":
            rows.append(["copy", "Photos/Incoming", "inbox", "unsorted imports -> inbox"]); continue
        if year == "Videos":
            rows.append(["copy", "Photos/Videos", "videos/Diverse", "videos found under Photos"]); continue
        if not YEAR.match(year):
            rows.append(["review", f"Photos/{year}", f"library/UNSORTED/{year}", "not a year folder"]); review.append(rows[-1]); continue
        for name in dirs(yp):
            p = parse(name)
            if p:
                date, title = p
                cands = originals.get(date, [])
                if len(cands) == 1:
                    ev = cands[0][0]
                    rows.append(["copy", f"Photos/{year}/{name}", f"library/{date[:4]}/{ev}/edited", f"matched by date to {cands[0][1]}"])
                elif len(cands) > 1:
                    best = max(cands, key=lambda c: difflib.SequenceMatcher(None, title.lower(), c[0].lower()).ratio())
                    rows.append(["review", f"Photos/{year}/{name}", f"library/{date[:4]}/{best[0]}/edited",
                                 f"{len(cands)} originals on {date}: guessed {best[1]}"]); review.append(rows[-1])
                else:
                    rows.append(["copy", f"Photos/{year}/{name}", f"library/{date[:4]}/{event_name(date, title)}", "own event (no original on that date)"])
            elif YEARTITLE.match(name) and not DATE.match(name):
                y, title = YEARTITLE.match(name).groups()
                title = re.sub(r"\s+", " ", title.replace("_", " ")).strip(" .-")
                title = title[:1].upper() + title[1:]
                rows.append(["copy", f"Photos/{year}/{name}", f"library/{y}/{y} {title}", "year + title (no exact date)"])
            else:
                # no date in the name: try the closest Originals title in the same year
                same_year = [(ev, o) for d, lst in originals.items() if d.startswith(year) for ev, o in lst]
                best = max(same_year, key=lambda c: difflib.SequenceMatcher(None, name.lower(), c[0][11:].lower()).ratio(), default=None)
                score = difflib.SequenceMatcher(None, name.lower(), best[0][11:].lower()).ratio() if best else 0
                if best and score >= 0.75:
                    rows.append(["review", f"Photos/{year}/{name}", f"library/{year}/{best[0]}/edited", f"no date; title looks like {best[1]} ({score:.0%})"])
                else:
                    rows.append(["review", f"Photos/{year}/{name}", f"library/{year}/{year} {name}", "no date in name, no similar original - add the date by hand"])
                review.append(rows[-1])
        if files(yp):
            rows.append(["copy-files", f"Photos/{year}", f"library/{year}/{year} Diverse", f"{len(files(yp))} loose files"])
    say(f"      ✓ done")

    say(f"[3/5] Reading Videos/ ...")
    for year in dirs(V):
        rows.append(["copy", f"Videos/{year}", f"videos/{year}", "videos"])
    if files(V): rows.append(["copy-files", "Videos", "videos/Diverse", f"{len(files(V))} loose files"])
    say(f"      ✓ done")

    say(f"[4/5] Anything else in {src} ...")
    for name in dirs(src):
        if name in SKIP: continue
        if name not in ("Originals", "Photos", "Videos"):
            rows.append(["unmapped", name, "", f"{size_gb(os.path.join(src, name)):.1f} GB - move by hand (code -> users/rumbu/dev?)"]); review.append(rows[-1])
    for f in files(src):
        rows.append(["unmapped", f, "", "loose file in the root"]); review.append(rows[-1])
    say(f"      ✓ done")

    say(f"[5/5] Writing the plan ...")
    with open("/root/photo-plan.tsv", "w", newline="") as fh:
        w = csv.writer(fh, delimiter="\t"); w.writerow(["action", "source", "destination", "note"]); w.writerows(rows)
    c = Counter(r[0] for r in rows)
    notes = Counter(r[3].split(" (")[0].split(":")[0] for r in rows if r[0] == "copy")
    with open("/root/photo-plan.txt", "w") as fh:
        fh.write(f"Photo plan for {src}\n\n")
        for k, v in c.most_common(): fh.write(f"  {k:<11} {v}\n")
        fh.write("\nCopy lines by kind:\n")
        for k, v in notes.most_common(): fh.write(f"  {v:>5}  {k}\n")
        fh.write(f"\nLines that need your eye ({len(review)}):\n")
        for r in review: fh.write(f"  [{r[0]}] {r[1]}\n        -> {r[2] or '(none)'}\n        {r[3]}\n")
    say(f"      ✓ /root/photo-plan.tsv  ({len(rows)} lines)")
    say(f"      ✓ /root/photo-plan.txt  (summary; {len(review)} lines need your eye)")
    say("\n== Nothing was changed. Read /root/photo-plan.txt; fix destinations in the .tsv if needed")
    say("   (change 'review' to 'copy' for lines you accept), then run 'apply' after the rebuild.")

def apply(src, dst, include_review):
    rows = list(csv.DictReader(open("/root/photo-plan.tsv"), delimiter="\t"))
    todo = [r for r in rows if r["action"] in ("copy", "copy-files") or (include_review and r["action"] == "review")]
    skipped = [r for r in rows if r not in todo]
    say(f"== Applying {len(todo)} lines from {src} to {dst} ({len(skipped)} skipped: review/unmapped)")
    os.makedirs(dst, exist_ok=True)
    for i, r in enumerate(todo, 1):
        s, d = os.path.join(src, r["source"]), os.path.join(dst, r["destination"])
        say(f"[{i}/{len(todo)}] {r['source']}  ->  {r['destination']}")
        os.makedirs(d, exist_ok=True)
        cmd = ["rsync", "-rt", "--info=progress2"]
        if r["action"] == "copy-files": cmd += ["--exclude=*/"]          # only the loose files
        subprocess.run(cmd + [s.rstrip("/") + "/", d + "/"], check=True)
    say(f"\n== Done. Skipped lines (still to handle by hand):")
    for r in skipped: say(f"   [{r['action']}] {r['source']}  {r['note']}")

if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", nargs="?", default="plan", choices=["plan", "apply"])
    ap.add_argument("--src", default="/hdd16tb/public/data")
    ap.add_argument("--dst", default="/tank/photos")
    ap.add_argument("--include-review", action="store_true")
    a = ap.parse_args()
    if not os.path.isdir(a.src): sys.exit(f"source {a.src} not found")
    plan(a.src) if a.mode == "plan" else apply(a.src, a.dst, a.include_review)
