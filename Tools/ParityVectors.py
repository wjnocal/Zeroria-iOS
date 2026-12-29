"""Attach public and synthetic test vectors to an isolated .xctestrun, never to the app."""
import argparse
import base64
import io
import json
from pathlib import Path
import plistlib
import subprocess
import tarfile
import tempfile
import zlib


def generate(repository, template):
    files = {}
    for number, revision in enumerate(["7afe2df", "57bba93", "4992c04"], 1):
        data = subprocess.check_output(["git", "-C", str(repository), "archive", revision,
                                        "index.json", "index.sig", "novels"])
        with tarfile.open(fileobj=io.BytesIO(data)) as archive:
            for file in archive:
                if file.isfile():
                    files[f"novel{number}/{file.name}"] = archive.extractfile(file).read()
    files["browser"] = (repository / "tests/browser-profile.json").read_bytes()
    with tempfile.TemporaryDirectory() as temporary:
        target = Path(temporary) / "test"
        subprocess.run(["python3", "-B", str(repository / "tests/comic_vectors.py"), str(target)], check=True)
        for version in ("v1", "v2", "v3"):
            for name in ("bundle.json", "responses.json"):
                files[f"{version}/{name}"] = (target / version / name).read_bytes()
    binary = json.dumps({path: base64.b64encode(data).decode() for path, data in files.items()}).encode()
    compressed = base64.b64encode(zlib.compress(binary, 9)[2:-4]).decode()
    doc = plistlib.loads(template.read_bytes())
    for config in doc["TestConfigurations"]:
        for bundle in config["TestTargets"]:
            if bundle["BlueprintName"] == "ReaderTests":
                bundle["EnvironmentVariables"]["PARITY_VECTORS"] = compressed
    template.with_name("vectors.xctestrun").write_bytes(plistlib.dumps(doc))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("repository", type=Path)
    parser.add_argument("template", type=Path)
    options = parser.parse_args()
    generate(options.repository, options.template)
