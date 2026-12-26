import hashlib
import os
import stat
import sys
import tempfile
import urllib.request
import zipfile
import shutil

ORGANIZATION = "moonlight-stream"
PREBUILT_REPO = "moonlight-mobile-deps"
TAG = "v4"
ASSET_NAME = "moonlight-apple-deps.zip"
ASSET_SHA256 = "977ad42fa611ee7556b742b1c6aa7e4661a8b4fa8ddcb076e231806f9c9e8e27"


def compute_sha256(file_path):
    sha256 = hashlib.sha256()
    with open(file_path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            sha256.update(chunk)
    return sha256.hexdigest()


def extract_zip(archive_path, target_dir):
    target_real = os.path.realpath(target_dir)
    with zipfile.ZipFile(archive_path, "r") as zip_ref:
        for info in zip_ref.infolist():
            dest_path = os.path.join(target_dir, info.filename)
            dest_real = os.path.realpath(os.path.join(target_real, info.filename))
            if os.path.commonpath([target_real, dest_real]) != target_real:
                raise RuntimeError(f"Unsafe path in zip archive: {info.filename}")

            mode = info.external_attr >> 16
            if stat.S_ISLNK(mode):
                os.makedirs(os.path.dirname(dest_path), exist_ok=True)
                if os.path.lexists(dest_path):
                    os.unlink(dest_path)
                link_target = zip_ref.read(info.filename).decode("utf-8")
                os.symlink(link_target, dest_path)
            elif info.is_dir():
                os.makedirs(dest_path, exist_ok=True)
            else:
                os.makedirs(os.path.dirname(dest_path), exist_ok=True)
                with zip_ref.open(info, "r") as src, open(dest_path, "wb") as dst:
                    shutil.copyfileobj(src, dst)
                perms = stat.S_IMODE(mode)
                if perms:
                    os.chmod(dest_path, perms)


def download_and_extract():
    repo_root = os.path.dirname(os.path.abspath(__file__))
    target_dir = os.path.join(repo_root, "libs")
    url = f"https://github.com/{ORGANIZATION}/{PREBUILT_REPO}/releases/download/{TAG}/{ASSET_NAME}"

    with tempfile.TemporaryDirectory() as tmp_dir:
        archive_path = os.path.join(tmp_dir, ASSET_NAME)

        print(f"Downloading {ASSET_NAME}...", flush=True)
        try:
            with urllib.request.urlopen(url, timeout=30) as response, open(archive_path, "wb") as out_file:
                shutil.copyfileobj(response, out_file, length=1024 * 1024)
        except Exception as e:
            print(f"Download failed: {e}", flush=True)
            sys.exit(1)

        print(f"Verifying {ASSET_NAME}...", flush=True)
        actual_hash = compute_sha256(archive_path)
        if actual_hash.lower() != ASSET_SHA256.lower():
            print(f"Error: SHA256 mismatch for {ASSET_NAME}: expected {ASSET_SHA256.lower()}, got {actual_hash.lower()}", flush=True)
            sys.exit(1)

        if os.path.exists(target_dir):
            print("Cleaning target directory...", flush=True)
            shutil.rmtree(target_dir)

        os.makedirs(target_dir, exist_ok=True)

        print(f"Extracting {ASSET_NAME}...", flush=True)
        extract_zip(archive_path, target_dir)

    print("Dependencies successfully deployed", flush=True)


if __name__ == "__main__":
    download_and_extract()
