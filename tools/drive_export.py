"""Flat, upload-ready copy of every camera JPEG, one folder per event (e.g. <dest>/Reception, <dest>/Wedding).

Per photo: lossless jpegtran re-pack (-optimize -progressive, all metadata kept), then the decoded pixels
of the copy are compared with the original and must be identical, then the reviewer's Album Picker
rotation is written as the EXIF Orientation tag (2 bytes; pixels untouched) and checked again.
Names: "<0001> <original name>.JPG" in capture order (clock-corrected), so Drive sorts by time and the
photographers' file number is still in the name. The originals are only read. Re-running skips done files.

Needs: jpegtran (libjpeg-turbo), Pillow, and an Album Picker library opened at least once (its metadata
cache and saved picks are read from ~/Library).

Example:
  python3 tools/drive_export.py "/Volumes/Photos/Our Wedding" "/Volumes/Photos/Our Wedding – Drive" \
      --split 2026-01-20T04:00 --offset "Canon EOS R=-370" --gap 2026-01-20T01:00 2026-01-20T06:30
"""
import argparse, hashlib, json, os, subprocess, sys, glob
from concurrent.futures import ProcessPoolExecutor, as_completed
from datetime import datetime, timedelta, timezone
from PIL import Image
sys.path.insert(0, os.path.dirname(__file__))
import exif_orient

REF = datetime(2001, 1, 1, tzinfo=timezone.utc)

def parse_args():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("photos", help="the photo library folder opened in Album Picker (read only)")
    ap.add_argument("dest", help="where to create the flat event folders")
    ap.add_argument("--split", metavar="TIME", help="UTC capture time that separates the two events, e.g. 2026-01-20T04:00")
    ap.add_argument("--events", nargs=2, default=["Reception", "Wedding"], metavar=("BEFORE", "AFTER"),
                    help="folder names for photos before / after --split (default: Reception Wedding)")
    ap.add_argument("--offset", action="append", default=[], metavar="CAMERA=SECONDS",
                    help="clock correction for a camera, as shown in Album Picker's Camera clocks (repeatable)")
    ap.add_argument("--before-camera", action="append", default=[], metavar="CAMERA",
                    help="always put this camera's photos in the first event (e.g. a camera whose date was wrong)")
    ap.add_argument("--gap", nargs=2, metavar=("FROM", "TO"),
                    help="UTC times between the events where no photo may fall (a safety check on --split)")
    return ap.parse_args()

def utc(s):
    return datetime.fromisoformat(s).replace(tzinfo=timezone.utc)

def pixels(path):
    with Image.open(path) as im:
        return hashlib.sha256(im.tobytes()).digest()

def work(job):
    src, dst, rotation = job
    if os.path.exists(dst):
        return dst, "skipped", 0, 0
    tmp = os.path.join(os.path.dirname(dst), "." + os.path.basename(dst) + ".partial")
    subprocess.run(["jpegtran", "-copy", "all", "-optimize", "-progressive", "-outfile", tmp, src], check=True)
    want = pixels(src)
    if pixels(tmp) != want:
        os.remove(tmp); raise RuntimeError(f"pixels changed: {src}")
    if rotation:
        if exif_orient.set_rotation(tmp, rotation) is None:
            os.remove(tmp); raise RuntimeError(f"no orientation tag to set: {src}")
        if pixels(tmp) != want:
            os.remove(tmp); raise RuntimeError(f"pixels changed after tag: {src}")
    st = os.stat(src)
    os.utime(tmp, (st.st_atime, st.st_mtime))
    os.rename(tmp, dst)
    return dst, "done", os.path.getsize(src), os.path.getsize(dst)

def main():
    args = parse_args()
    root, dest = os.path.abspath(args.photos), os.path.abspath(args.dest)
    offsets = {k: float(v) for k, v in (o.rsplit("=", 1) for o in args.offset)}
    split = utc(args.split) if args.split else None
    first, second = args.events
    caches = glob.glob(os.path.expanduser("~/Library/Caches/AlbumPicker/meta-*.json"))
    picks = glob.glob(os.path.expanduser("~/Library/Application Support/AlbumPicker/*selections.json"))
    sel = {}
    for f in picks:
        d = json.load(open(f))
        if os.path.abspath(d.get("root", "")) == root:
            sel = d["marks"]
    meta = {}
    for f in caches:
        m = json.load(open(f))
        if any(os.path.exists(os.path.join(root, k + ".JPG")) for k in list(m)[:20]):
            meta = m
    if not meta:
        sys.exit("No Album Picker metadata for this folder: open it in Album Picker first.")
    rows = []
    for rel, v in meta.items():
        m = v.get("meta") or {}
        src = os.path.join(root, rel + ".JPG")
        if not os.path.exists(src) or m.get("date") is None:
            continue
        cam = m.get("camera") or ""
        t = REF + timedelta(seconds=m["date"] + offsets.get(cam, 0))
        event = first if (split is None or cam in args.before_camera or t < split) else second
        rows.append((event, t, rel, src, sel.get(rel, {}).get("rotation", 0)))
    if args.gap:
        lo, hi = utc(args.gap[0]), utc(args.gap[1])
        gap = [r for r in rows if lo < r[1] < hi]
        assert not gap, f"{len(gap)} photos fall in the gap {lo:%H:%M}–{hi:%H:%M}; check --split"
    jobs, index = [], ["Folder,New name,Original file,Original folder,Captured (corrected),Rotated"]
    for event in (first, second) if split else (first,):
        os.makedirs(os.path.join(dest, event), exist_ok=True)
        ev = sorted((r for r in rows if r[0] == event), key=lambda r: (r[1], r[2]))
        for n, (_, t, rel, src, rot) in enumerate(ev, 1):
            name = f"{n:04d} {os.path.basename(src)}"
            jobs.append((src, os.path.join(dest, event, name), rot))
            index.append(f'{event},{name},{os.path.basename(src)},"{os.path.dirname(rel)}",{t:%d %b %Y %H:%M:%S},{rot or ""}')
        print(f"{event}: {len(ev)} photos", flush=True)
    with open(os.path.join(dest, "Index – which original each photo came from.csv"), "w") as f:
        f.write("\n".join(index) + "\n")
    before = after = done = 0
    with ProcessPoolExecutor(max_workers=8) as ex:
        futs = [ex.submit(work, j) for j in jobs]
        for k, fu in enumerate(as_completed(futs), 1):
            _, status, a, b = fu.result()
            before += a; after += b; done += status == "done"
            if k % 100 == 0 or k == len(jobs):
                print(f"{k}/{len(jobs)}  {before/1e9:.2f} GB -> {after/1e9:.2f} GB", flush=True)
    print(f"FINISHED {len(jobs)} photos ({done} new). Saved {100*(1-after/max(before,1)):.1f}% losslessly.", flush=True)

if __name__ == "__main__":
    main()
