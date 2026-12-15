import http.server
import socketserver
import subprocess
import threading
import urllib.request
import os
import re
import sys
import json
import time

PORT = 8787
BASE_DIR = os.path.dirname(os.path.abspath(__file__))
CACHE_DIR = os.path.join(BASE_DIR, "cache")
os.makedirs(CACHE_DIR, exist_ok=True)

PYTHON_EXE = sys.executable
VID_RE = re.compile(r"^[A-Za-z0-9_-]{11}$")

_locks_guard = threading.Lock()
_vid_locks = {}
_video_url_cache = {}  # vid -> (direct_url, expires_ts)
_hls_cache = {}        # vid -> (m3u8_text, expires_ts)


def get_vid_lock(vid):
    with _locks_guard:
        lk = _vid_locks.get(vid)
        if lk is None:
            lk = threading.Lock()
            _vid_locks[vid] = lk
        return lk


def prune_cache(max_files=150):
    try:
        files = [
            os.path.join(CACHE_DIR, f)
            for f in os.listdir(CACHE_DIR)
            if f.endswith(".m4a") and not f.endswith(".part.m4a")
        ]
        if len(files) > max_files:
            files.sort(key=lambda p: os.path.getmtime(p))
            for old in files[: len(files) - max_files]:
                try:
                    os.remove(old)
                except OSError:
                    pass
    except Exception:
        pass


def resolve_hls_manifest(vid):
    now = time.time()
    cached = _hls_cache.get(vid)
    if cached and cached[1] > now:
        return cached[0]
    lk = get_vid_lock("h_" + vid)
    with lk:
        cached = _hls_cache.get(vid)
        if cached and cached[1] > time.time():
            return cached[0]
        cmd = [
            PYTHON_EXE,
            "-m",
            "yt_dlp",
            "--js-runtimes",
            "node",
            "--remote-components",
            "ejs:github",
            "--no-playlist",
            "--no-warnings",
            "-J",
            f"https://www.youtube.com/watch?v={vid}",
        ]
        print(f"[YT-PROXY] Resolving native HLS .m3u8 for {vid}...", flush=True)
        t0 = time.time()
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=45)
        if r.returncode == 0 and (r.stdout or "").strip():
            try:
                d = json.loads(r.stdout)
                murl = None
                for f in d.get("formats", []):
                    if f.get("protocol") == "m3u8_native" and f.get("manifest_url"):
                        murl = f["manifest_url"]
                        break
                if murl:
                    req = urllib.request.Request(murl, headers={"User-Agent": "Mozilla/5.0"})
                    with urllib.request.urlopen(req, timeout=15) as resp:
                        raw_m3u8 = resp.read().decode("utf-8", errors="ignore")
                    # Filter out VP9/AV1 and >720p variants so iPad mini 2 H.264 hardware decoder starts instantly!
                    out_lines = []
                    lines = raw_m3u8.splitlines()
                    i = 0
                    while i < len(lines):
                        ln = lines[i]
                        if ln.startswith("#EXT-X-STREAM-INF:"):
                            low = ln.lower()
                            is_bad_codec = ("vp09" in low or "vp9" in low or "av01" in low)
                            res_m = re.search(r"RESOLUTION=\d+x(\d+)", ln)
                            too_tall = (res_m and int(res_m.group(1)) > 720)
                            if is_bad_codec or too_tall:
                                i += 2
                                continue
                            out_lines.append(ln)
                            if i + 1 < len(lines):
                                out_lines.append(lines[i + 1])
                            i += 2
                            continue
                        out_lines.append(ln)
                        i += 1
                    clean_m3u8 = "\n".join(out_lines) + "\n"
                    _hls_cache[vid] = (clean_m3u8, time.time() + 1800)
                    print(f"[YT-PROXY] HLS OK {vid} ({len(clean_m3u8)}B) in {time.time() - t0:.1f}s", flush=True)
                    return clean_m3u8
            except Exception as ex:
                print(f"[YT-PROXY] HLS parse err {vid}: {ex}", flush=True)
        print(f"[YT-PROXY] HLS FAIL {vid} rc={r.returncode}", flush=True)
        return None


def resolve_video_url(vid):
    now = time.time()
    cached = _video_url_cache.get(vid)
    if cached and cached[1] > now:
        return cached[0]
    lk = get_vid_lock("v_" + vid)
    with lk:
        cached = _video_url_cache.get(vid)
        if cached and cached[1] > time.time():
            return cached[0]
        cmd = [
            PYTHON_EXE,
            "-m",
            "yt_dlp",
            "--js-runtimes",
            "node",
            "--remote-components",
            "ejs:github",
            "--no-playlist",
            "--no-warnings",
            "-f",
            "18/22/best[ext=mp4][vcodec^=avc1]/best[ext=mp4]",
            "--print",
            "%(url)s",
            "--print",
            "%(http_headers.User-Agent)s",
            f"https://www.youtube.com/watch?v={vid}",
        ]
        print(f"[YT-PROXY] Resolving fast MP4 video URL for {vid}...", flush=True)
        t0 = time.time()
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=45)
        lines = [ln.strip() for ln in (r.stdout or "").splitlines() if ln.strip()]
        u = lines[0] if lines else ""
        ua = lines[1] if len(lines) > 1 and lines[1] != "NA" else "Mozilla/5.0"
        if u.startswith("http"):
            _video_url_cache[vid] = ((u, ua), time.time() + 1800)
            print(f"[YT-PROXY] VIDEO OK {vid} in {time.time() - t0:.1f}s", flush=True)
            return (u, ua)
        print(f"[YT-PROXY] VIDEO FAIL {vid} rc={r.returncode} err={r.stderr[-200:]}", flush=True)
        return None


def ensure_audio_file(vid):
    final_path = os.path.join(CACHE_DIR, f"{vid}.m4a")
    if os.path.isfile(final_path) and os.path.getsize(final_path) > 50000:
        try:
            os.utime(final_path, None)
        except OSError:
            pass
        return final_path

    lk = get_vid_lock(vid)
    with lk:
        if os.path.isfile(final_path) and os.path.getsize(final_path) > 50000:
            return final_path
        tmp_path = os.path.join(CACHE_DIR, f"{vid}.part.m4a")
        if os.path.exists(tmp_path):
            try:
                os.remove(tmp_path)
            except OSError:
                pass
        cmd = [
            PYTHON_EXE,
            "-m",
            "yt_dlp",
            "--js-runtimes",
            "node",
            "--remote-components",
            "ejs:github",
            "--no-playlist",
            "--no-warnings",
            "-f",
            "140/bestaudio[ext=m4a]/18/bestaudio",
            "-g",
            f"https://www.youtube.com/watch?v={vid}",
        ]
        print(f"[YT-PROXY] Resolving fast audio URL for {vid}...", flush=True)
        t0 = time.time()
        r = subprocess.run(cmd, capture_output=True, text=True, timeout=45)
        stream_url = (r.stdout or "").strip().splitlines()[0].strip() if r.returncode == 0 and (r.stdout or "").strip() else ""
        if stream_url.startswith("http"):
            try:
                req = urllib.request.Request(stream_url, headers={"User-Agent": "Mozilla/5.0"})
                with urllib.request.urlopen(req, timeout=30) as resp, open(tmp_path, "wb") as out_f:
                    while True:
                        buf = resp.read(131072)
                        if not buf:
                            break
                        out_f.write(buf)
                if os.path.isfile(tmp_path) and os.path.getsize(tmp_path) > 50000:
                    os.replace(tmp_path, final_path)
                    sz = os.path.getsize(final_path)
                    print(f"[YT-PROXY] FAST OK {vid} -> {sz // 1024} KB in {time.time() - t0:.1f}s", flush=True)
                    prune_cache()
                    return final_path
            except Exception as ex:
                print(f"[YT-PROXY] Direct fetch failed ({ex}), running yt-dlp -o download...", flush=True)
        # Fallback: let yt-dlp itself download the audio with its own session/headers/solver!
        dl_cmd = [
            PYTHON_EXE,
            "-m",
            "yt_dlp",
            "--js-runtimes",
            "node",
            "--remote-components",
            "ejs:github",
            "--no-playlist",
            "--no-warnings",
            "-f",
            "140/bestaudio[ext=m4a]/18/bestaudio",
            "-o",
            tmp_path,
            f"https://www.youtube.com/watch?v={vid}",
        ]
        r2 = subprocess.run(dl_cmd, capture_output=True, text=True, timeout=60)
        if r2.returncode == 0 and os.path.isfile(tmp_path) and os.path.getsize(tmp_path) > 50000:
            os.replace(tmp_path, final_path)
            sz = os.path.getsize(final_path)
            print(f"[YT-PROXY] DL OK {vid} -> {sz // 1024} KB in {time.time() - t0:.1f}s", flush=True)
            prune_cache()
            return final_path
        print(f"[YT-PROXY] FAIL {vid} rc={r2.returncode} err={r2.stderr[-200:]}", flush=True)
        return None


class YTAudioHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        print(f"[HTTP] {self.address_string()} - {fmt % args}", flush=True)

    def do_GET(self):
        path = self.path.split("?", 1)[0]
        if path == "/health":
            body = json.dumps({"ok": True, "service": "prius-yt-audio-proxy"}).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if path.startswith("/hls/"):
            vid = path[len("/hls/"):].strip("/")
            if vid.endswith(".m3u8"):
                vid = vid[:-5]
            if not VID_RE.match(vid):
                self.send_error(400, "Invalid videoId")
                return
            m3u8 = resolve_hls_manifest(vid)
            if not m3u8:
                self.send_error(502, "Failed to resolve HLS manifest")
                return
            body = m3u8.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "application/vnd.apple.mpegurl")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-cache")
            self.end_headers()
            self.wfile.write(body)
            return

        if path.startswith("/video/"):
            vid = path[len("/video/"):].strip("/")
            if vid.endswith(".mp4"):
                vid = vid[:-4]
            if not VID_RE.match(vid):
                self.send_error(400, "Invalid videoId")
                return
            resolved = resolve_video_url(vid)
            if not resolved:
                self.send_error(502, "Failed to resolve video URL")
                return
            direct_url, up_ua = resolved
            hdrs = {"User-Agent": up_ua}
            req_rng = self.headers.get("Range")
            tiny_probe = (req_rng == "bytes=0-1")
            if tiny_probe:
                hdrs["Range"] = "bytes=0-65535"
            elif req_rng:
                hdrs["Range"] = req_rng
            try:
                req = urllib.request.Request(direct_url, headers=hdrs)
                with urllib.request.urlopen(req, timeout=25) as upstream:
                    if tiny_probe:
                        cr = upstream.headers.get("Content-Range", "")
                        total_str = cr.split("/")[-1] if "/" in cr else upstream.headers.get("Content-Length", "2")
                        two_bytes = upstream.read(2)
                        self.send_response(206)
                        self.send_header("Content-Type", upstream.headers.get("Content-Type") or "video/mp4")
                        self.send_header("Accept-Ranges", "bytes")
                        self.send_header("Content-Range", f"bytes 0-1/{total_str}")
                        self.send_header("Content-Length", str(len(two_bytes)))
                        self.end_headers()
                        self.wfile.write(two_bytes)
                        return
                    self.send_response(upstream.status)
                    for h in ("Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"):
                        val = upstream.headers.get(h)
                        if val:
                            self.send_header(h, val)
                    self.end_headers()
                    while True:
                        chunk = upstream.read(131072)
                        if not chunk:
                            break
                        self.wfile.write(chunk)
            except (BrokenPipeError, ConnectionResetError):
                pass
            except Exception as ex:
                print(f"[YT-PROXY] Video stream err {vid}: {ex}", flush=True)
                try:
                    self.send_error(502, "Upstream video error")
                except Exception:
                    pass
            return

        if path.startswith("/stream/"):
            vid = path[len("/stream/"):].strip("/")
            if vid.endswith(".m4a"):
                vid = vid[:-4]
            if not VID_RE.match(vid):
                self.send_error(400, "Invalid videoId")
                return
            fpath = ensure_audio_file(vid)
            if not fpath:
                self.send_error(502, "Failed to fetch full audio")
                return
            total = os.path.getsize(fpath)
            rng = self.headers.get("Range")
            start = 0
            end = total - 1
            status = 200
            if rng and rng.startswith("bytes="):
                spec = rng[6:].split(",")[0].strip()
                parts = spec.split("-")
                if parts[0]:
                    start = int(parts[0])
                if len(parts) > 1 and parts[1]:
                    end = min(total - 1, int(parts[1]))
                if start >= total or start > end:
                    self.send_response(416)
                    self.send_header("Content-Range", f"bytes */{total}")
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                status = 206

            length = end - start + 1
            self.send_response(status)
            self.send_header("Content-Type", "audio/mp4")
            self.send_header("Accept-Ranges", "bytes")
            self.send_header("Content-Length", str(length))
            if status == 206:
                self.send_header("Content-Range", f"bytes {start}-{end}/{total}")
            self.end_headers()

            try:
                with open(fpath, "rb") as f:
                    f.seek(start)
                    rem = length
                    while rem > 0:
                        chunk = f.read(min(65536, rem))
                        if not chunk:
                            break
                        self.wfile.write(chunk)
                        rem -= len(chunk)
            except (BrokenPipeError, ConnectionResetError):
                pass
            return

        self.send_error(404, "Not Found")


class ThreadedHTTPServer(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


if __name__ == "__main__":
    print(f"[YT-PROXY] Listening on http://0.0.0.0:{PORT} (cache={CACHE_DIR})", flush=True)
    srv = ThreadedHTTPServer(("0.0.0.0", PORT), YTAudioHandler)
    srv.serve_forever()
