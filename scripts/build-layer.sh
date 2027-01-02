#!/usr/bin/env bash
# Builds the LangChain layer for Lambda. The function runs on ARM Linux, so
# this downloads ARM packages whatever machine you are on.
set -euo pipefail
cd "$(dirname "$0")/../modules/diagnosis"

rm -rf build/python build/layer.zip
mkdir -p build

python3 -m pip install --quiet --disable-pip-version-check \
  --platform manylinux2014_aarch64 --platform manylinux_2_28_aarch64 \
  --implementation cp --python-version 3.13 --only-binary=:all: \
  --target build/python -r requirements.txt

find build/python -type d \( -name __pycache__ -o -name tests \) -prune -exec rm -rf {} +

python3 - <<'PY'
import os
import zipfile

with zipfile.ZipFile("build/layer.zip", "w", zipfile.ZIP_DEFLATED, compresslevel=9) as out:
    for folder, _, files in os.walk("build/python"):
        for name in files:
            path = os.path.join(folder, name)
            out.write(path, os.path.relpath(path, "build"))

size = os.path.getsize("build/layer.zip") / 1_000_000
print(f"build/layer.zip is {size:.0f} MB")
if size > 50:
    raise SystemExit("Too big: Lambda accepts at most 50 MB in a direct upload")
PY
rm -rf build/python
