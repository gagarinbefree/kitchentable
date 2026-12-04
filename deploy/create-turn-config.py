"""Create a fresh key for the API and coturn in a new root-owned directory."""
import argparse
import json
import os
from pathlib import Path
import secrets


def create(directory: Path) -> None:
    if os.geteuid() != 0:
        raise SystemExit("Run as root on the Docker host.")
    os.umask(0o077)
    directory.mkdir(mode=0o700, exist_ok=False)
    key = secrets.token_hex(32)
    files = (
        ("api.json", 1654, json.dumps({"Turn": {"Secret": key}})),
        ("turnserver.conf", 65534, "static-auth-secret=" + key),
    )
    created = []
    try:
        for name, uid, contents in files:
            path = directory / name
            with path.open("x", encoding="ascii") as stream:
                created.append(path)
                stream.write(contents + "\n")
                stream.flush()
                os.fchown(stream.fileno(), uid, -1)
                os.fchmod(stream.fileno(), 0o400)
    except BaseException:
        for path in created:
            path.unlink()
        directory.rmdir()
        raise


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("new_directory", type=Path)
    create(parser.parse_args().new_directory)
