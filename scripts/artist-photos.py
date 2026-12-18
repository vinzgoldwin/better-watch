import argparse
import hashlib
import html
import json
import os
import re
import subprocess
import tempfile
import time
import unicodedata
import urllib.parse
import urllib.request

import cv2
import numpy as np

AGENT = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130 Safari/537.36'
SIZE = 480


def fetch(url, doh):
    command = ['curl', '-sfL', '-m', '30', '-A', AGENT, url]
    if doh:
        command[1:1] = ['--doh-url', doh]
    result = subprocess.run(command, capture_output=True)
    return result.stdout if result.returncode == 0 else None


def simple(name):
    return re.sub(r'[^a-z0-9]', '', unicodedata.normalize('NFKD', name).encode('ascii', 'ignore').decode().lower())


def babepedia(name, doh):
    data = fetch('https://www.babepedia.com/pics/' + urllib.parse.quote(name) + '.jpg', doh)
    return data if data and data[:2] == b'\xff\xd8' else None


def iafd(name, doh):
    page = fetch('https://www.iafd.com/results.asp?searchtype=comprehensive&searchstring=' + urllib.parse.quote_plus(name), doh)
    if not page:
        return None
    for link, label in re.findall(rb'href="(/person\.rme/[^"]+)"[^>]*>([^<]+)<', page):
        if simple(html.unescape(label.decode(errors='ignore'))) != simple(name):
            continue
        person = fetch('https://www.iafd.com' + link.decode(), doh)
        found = person and re.search(rb'<div id="headshot"><img[^>]+src="([^"]+)"', person)
        if found and b'nophoto' not in found.group(1):
            data = fetch(html.unescape(found.group(1).decode()), doh)
            return data if data and data[:2] == b'\xff\xd8' else None
        return None
    return None


def javdatabase(name, doh):
    clean = re.sub(r'\(.*?\)', '', name).strip()
    words = [w for w in re.split(r'\s+', clean) if w]
    candidates = [clean]
    if len(words) == 2:
        candidates.append(f'{words[1]} {words[0]}')
    for candidate in candidates:
        slug = re.sub(r'[^a-z0-9]+', '-', unicodedata.normalize('NFKD', candidate).encode('ascii', 'ignore').decode().lower()).strip('-')
        if not slug:
            continue
        for ext, magic in (('webp', lambda d: d[:4] == b'RIFF' and d[8:12] == b'WEBP'), ('jpg', lambda d: d[:2] == b'\xff\xd8')):
            data = fetch(f'https://www.javdatabase.com/idolimages/full/{slug}.{ext}', doh)
            if data and magic(data):
                return data
    return None


def portrait(data, detector):
    image = cv2.imdecode(np.frombuffer(data, np.uint8), cv2.IMREAD_COLOR)
    if image is None:
        return None
    height, width = image.shape[:2]
    scale = 1024 / max(height, width)
    small = cv2.resize(image, (round(width * scale), round(height * scale)))
    detector.setInputSize((small.shape[1], small.shape[0]))
    _, faces = detector.detect(small)
    if faces is None:
        return None
    x, y, face_width, face_height = max(faces, key=lambda face: face[2] * face[3] * face[14])[:4] / scale
    side = int(min(max(face_width, face_height) * 2.4, width, height))
    left = int(min(max(x + face_width / 2 - side / 2, 0), width - side))
    top = int(min(max(y + face_height * 0.6 - side / 2, 0), height - side))
    crop = cv2.resize(image[top:top + side, left:left + side], (SIZE, SIZE), interpolation=cv2.INTER_AREA)
    ok, encoded = cv2.imencode('.jpg', crop, [cv2.IMWRITE_JPEG_QUALITY, 86])
    return encoded.tobytes() if ok else None


def save_index(path, index):
    with tempfile.NamedTemporaryFile('w', dir=os.path.dirname(path), delete=False) as handle:
        json.dump(index, handle, indent=2, ensure_ascii=False, sort_keys=True)
    os.replace(handle.name, path)


def main():
    parser = argparse.ArgumentParser(description='Download a face photo for every artist in the library.')
    parser.add_argument('--server', default='http://127.0.0.1:3300')
    parser.add_argument('--cache', default='/Volumes/Ultra Touch/.better-watch-cache')
    parser.add_argument('--model', default=os.path.expanduser('~/.local/share/better-watch-media/face/yunet.onnx'))
    parser.add_argument('--doh', default='https://1.1.1.1/dns-query')
    parser.add_argument('--retry', action='store_true', help='Search again for artists that had no photo')
    args = parser.parse_args()

    folder = os.path.join(args.cache, 'artists')
    os.makedirs(folder, exist_ok=True)
    index_path = os.path.join(folder, 'index.json')
    index = json.load(open(index_path)) if os.path.exists(index_path) else {}
    with urllib.request.urlopen(args.server + '/api/library') as response:
        library = json.load(response)
    names = sorted({artist for movie in library['movies'] for artist in movie.get('artists') or []})
    detector = cv2.FaceDetectorYN.create(args.model, '', (320, 320), 0.8)

    for name in names:
        if name in index and (index[name] or not args.retry):
            continue
        photo = None
        for source in (babepedia, iafd, javdatabase):
            data = source(name, args.doh)
            time.sleep(0.5)
            photo = data and portrait(data, detector)
            if photo:
                break
        if photo:
            file = f"{simple(name) or 'artist'}-{hashlib.sha1(photo).hexdigest()[:8]}.jpg"
            with open(os.path.join(folder, file), 'wb') as handle:
                handle.write(photo)
            index[name] = file
        else:
            index[name] = None
        save_index(index_path, index)
        print(('found ' if photo else 'missing ') + name, flush=True)

    print(f"{sum(1 for name in names if index.get(name))} of {len(names)} artists have a photo")


if __name__ == '__main__':
    main()
