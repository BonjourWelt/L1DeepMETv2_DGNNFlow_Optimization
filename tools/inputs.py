"""Materialise only the inputs needed for a run, pinned by revision and SHA-256."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
from pathlib import Path
from urllib.request import urlopen
from urllib.error import URLError

from .build import BUILD

REVISION = "e34457987fc1c81c8a07e5c96f6eedd73eaa25bf"
BASE = f"https://raw.githubusercontent.com/sharc-lab/DGNNFlow/{REVISION}/"
EVENTS = ("https://raw.githubusercontent.com/submit-the-paper-1/DGNNFlow/"
          "0c61c3597404f9e2758aa4a88c0a86d631320da5/"
          "L1DeepMETv2_SW/L1DeepMETv2/data_delphes/processed.tar.gz")
EVENT_HASH = "2170e18354f9db781611ac913d8403c33d0b5ef55f8d2c53bb1b0cfdad945416"
CACHE = BUILD / "upstream"
ARCHIVE = BUILD / "processed.tar.gz"
WEIGHTS = CACHE / "DGNNFlow_HW/testbench/weights_files_Delphes"


def check(path, expected):
    if not path.is_file():
        raise FileNotFoundError(f"Missing {path}. Run the fetch step first.")
    with path.open("rb") as stream:
        digest = hashlib.sha256()
        for block in iter(lambda: stream.read(1 << 20), b""):
            digest.update(block)
    if digest.hexdigest() != expected:
        raise ValueError(f"SHA-256 mismatch: {path}")


def files(baseline=False):
    for line in Path(__file__).with_name("inputs.sha256").read_text().splitlines():
        digest, name = line.split()
        if baseline or name.endswith(".bin"):
            yield name, digest


def verify(baseline=False):
    for name, digest in files(baseline):
        check(CACHE / name, digest)


def install(source, target, digest):
    if target.is_file():
        try:
            check(target, digest)
            return
        except ValueError:
            pass
    target.parent.mkdir(exist_ok=True, parents=True)
    tmp = target.with_suffix(target.suffix + ".part")
    try:
        with (source.open("rb") if isinstance(source, Path) else urlopen(source, timeout=90)) as stream:
            with tmp.open("wb") as dest:
                while block := stream.read(1 << 20):
                    dest.write(block)
        check(tmp, digest)
        tmp.replace(target)
    finally:
        tmp.unlink(missing_ok=True)


def fetch(args):
    def copy(item):
        name, digest = item
        src = args.upstream / name if args.upstream else BASE + name
        try:
            install(src, CACHE / name, digest)
        except URLError as error:
            raise SystemExit(f"Download failed for {name}: {error}. Retry or pass --upstream.")

    with ThreadPoolExecutor(max_workers=4) as pool:
        list(pool.map(copy, files(args.baseline)))
    if args.events or args.archive:
        install(args.archive or EVENTS, ARCHIVE, EVENT_HASH)
    print("Verified all requested inputs.")
