#!/usr/bin/env python3
"""v2v-full.py - run a Wan 2.2 v2v workflow (restyle or outfit) over a whole video in 81-frame chunks.

Each chunk starts on the last frame of the previous one, and that last *generated* frame is fed back
as ref_image, so the look carries over from chunk to chunk. At the end the chunks are joined
(the duplicated first frame of every chunk after the first is dropped) into one mp4.

Runs inside the ComfyUI container (CT 172):
  pct push 172 v2v-full.py /opt/v2v-full.py
  pct push 172 wan22-v2v-outfit.json /opt/wan22-v2v-outfit.json
  pct exec 172 -- python3 /opt/v2v-full.py /opt/wan22-v2v-outfit.json dance.mp4 --seed 42
The video must be in ComfyUI's input folder. Workflow = the API-format JSON (node ids as delivered).
"""
import argparse, copy, json, math, os, subprocess, sys, time, urllib.parse, urllib.request, uuid

URL = "http://127.0.0.1:8188"
INPUT = "/mnt/mediaprv/stable/input"
OUTPUT = "/mnt/mediaprv/stable/output"
FPS, CHUNK = 16, 81                      # Wan native rate; 81 = 5 s
N_LOAD, N_CTRL, N_SAMPLER, N_DECODE, N_SAVE = "13", "18", "19", "21", "22"

def api(path, data=None, raw=False):
    req = urllib.request.Request(URL + path, data=json.dumps(data).encode() if data is not None else None,
                                 headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read() if raw else json.load(r)

def upload(path):
    boundary = uuid.uuid4().hex
    with open(path, "rb") as f:
        body = (f"--{boundary}\r\nContent-Disposition: form-data; name=\"image\"; filename=\"{os.path.basename(path)}\"\r\n"
                f"Content-Type: image/png\r\n\r\n").encode() + f.read() + \
               f"\r\n--{boundary}\r\nContent-Disposition: form-data; name=\"overwrite\"\r\n\r\ntrue\r\n--{boundary}--\r\n".encode()
    req = urllib.request.Request(URL + "/upload/image", data=body,
                                 headers={"Content-Type": f"multipart/form-data; boundary={boundary}"})
    return json.load(urllib.request.urlopen(req, timeout=60))["name"]

def run(prompt):
    pid = api("/prompt", {"prompt": prompt, "client_id": "v2v-full"})["prompt_id"]
    while True:
        time.sleep(5)
        h = api(f"/history/{pid}")
        if pid in h:
            st = h[pid].get("status", {})
            if st.get("status_str") == "error":
                sys.exit("ComfyUI error: " + json.dumps(st.get("messages", [])[-1:])[:800])
            return h[pid]["outputs"]

def frames_in(video):
    d = float(subprocess.check_output(["ffprobe", "-v", "error", "-show_entries", "format=duration",
                                       "-of", "csv=p=0", os.path.join(INPUT, video)]).decode().strip())
    return int(d * FPS)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("workflow"); ap.add_argument("video")
    ap.add_argument("--seed", type=int, default=42)
    ap.add_argument("--start", type=int, default=0, help="first source frame (at 16 fps)")
    ap.add_argument("--frames", type=int, default=0, help="how many source frames (0 = to the end)")
    a = ap.parse_args()

    base = json.load(open(a.workflow))
    for n in (N_LOAD, N_CTRL, N_SAMPLER, N_DECODE, N_SAVE):
        if n not in base: sys.exit(f"node {n} missing - use the delivered restyle/outfit JSON")
    total = a.frames or frames_in(a.video) - a.start
    name = os.path.splitext(os.path.basename(a.video))[0]
    tag = f"{name}_{time.strftime('%Y%m%d-%H%M%S')}"
    n_chunks = math.ceil(max(total - 1, 1) / (CHUNK - 1))
    print(f"{a.video}: {total} frames at {FPS} fps = {total/FPS:.1f} s -> {n_chunks} chunks of up to {CHUNK}")

    ref, parts, pos = None, [], a.start
    for i in range(n_chunks):
        remain = a.start + total - pos
        length = min(CHUNK, (remain - 1) // 4 * 4 + 1)        # Wan needs 4n+1 frames
        if length < 17:
            print(f"last {remain} frames too short for a chunk - skipped"); break
        p = copy.deepcopy(base)
        p[N_LOAD]["inputs"].update(video=a.video, skip_first_frames=pos, frame_load_cap=length, force_rate=FPS)
        p[N_CTRL]["inputs"]["length"] = length
        p[N_SAMPLER]["inputs"]["noise_seed"] = a.seed
        p[N_SAVE]["inputs"]["filename_prefix"] = f"v2v/chunks/{tag}/part_{i:03d}"
        if ref:                                                  # carry the look over
            p["90"] = {"class_type": "LoadImage", "inputs": {"image": ref}}
            p[N_CTRL]["inputs"]["ref_image"] = ["90", 0]
        p["91"] = {"class_type": "ImageFromBatch", "inputs": {"image": [N_DECODE, 0], "batch_index": length - 1, "length": 1}}
        p["92"] = {"class_type": "SaveImage", "inputs": {"images": ["91", 0], "filename_prefix": f"v2v/chunks/{tag}/last_{i:03d}"}}
        t = time.time()
        out = run(p)
        vid = [g for g in out.get(N_SAVE, {}).get("gifs", [])][0]
        img = out["92"]["images"][0]
        parts.append(os.path.join(OUTPUT, vid["subfolder"], vid["filename"]))
        ref = upload(os.path.join(OUTPUT, img["subfolder"], img["filename"]))
        print(f"chunk {i+1}/{n_chunks}: frames {pos}-{pos+length-1} done in {time.time()-t:.0f} s")
        pos += length - 1                                        # next chunk starts on this chunk's last frame

    # Join: drop the first (duplicated) frame of every chunk after the first
    lst = os.path.join(OUTPUT, "v2v", "chunks", tag, "list.txt")
    with open(lst, "w") as f:
        for k, part in enumerate(parts):
            if k:
                trimmed = part.replace(".mp4", "_t.mp4")
                subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", part, "-vf", "select=gte(n\\,1),setpts=N/FRAME_RATE/TB",
                                "-c:v", "libx264", "-crf", "17", "-pix_fmt", "yuv420p", trimmed], check=True)
                part = trimmed
            f.write(f"file '{part}'\n")
    final = os.path.join(OUTPUT, "v2v", f"{tag}_full.mp4")
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "concat", "-safe", "0", "-i", lst, "-c", "copy", final], check=True)
    print(f"== done: {final}")

if __name__ == "__main__":
    main()
