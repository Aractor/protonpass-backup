"""Split the pinned Proton Pass CLI's offline viewer into a ZIP per vault."""

import json
import os
import re
import sys
import tempfile
from collections import defaultdict
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile


def read_viewer_value(html, name):
    # The CLI embeds JSON inside a JavaScript string literal. Read it as data.
    match = re.search(rf"^[ \t]*<script>const {name} = ", html, re.MULTILINE)
    if match is None:
        raise ValueError("Unexpected Proton Pass viewer format")
    value, end = json.JSONDecoder().raw_decode(html, match.end())
    if not isinstance(value, str) or not html.startswith(";</script>", end):
        raise ValueError("Unexpected Proton Pass viewer value")
    return json.loads(value), match.end(), end


def viewer_literal(value):
    literal = json.dumps(json.dumps(value, ensure_ascii=False))
    # Keep all hostile-looking text inside the JS string and out of the HTML parser.
    return literal.replace("<", r"\u003c").replace(">", r"\u003e").replace("&", r"\u0026")


def package(source, destination):
    html = source.read_text(encoding="utf-8")
    meta, meta_start, meta_end = read_viewer_value(html, "__META_JSON")
    data, data_start, data_end = read_viewer_value(html, "__PAYLOAD_JSON")
    vaults = data["vaults"]
    if meta["encrypted"] or data["version"] != 2 or not vaults or meta_end >= data_start:
        raise ValueError("Expected a plaintext version 2 export with at least one vault")

    def vault_key(entry):
        return entry["id"], entry["share_id"]

    vault_keys = {vault_key(vault) for vault in vaults}
    share_ids = {vault["share_id"] for vault in vaults}
    if len(vault_keys) != len(vaults) or len(share_ids) != len(vaults):
        raise ValueError("Ambiguous vault identifiers")

    items = defaultdict(list)
    for item in data["items"]:
        key = (item["vault_id"], item["share_id"])
        if item["vault_id"] == "shared-with-me":
            key = ("shared-with-me", "")
        if key not in vault_keys:
            raise ValueError("Item references an unknown vault")
        items[key].append(item)

    folders = defaultdict(list)
    for folder in data.get("folders", []):
        share_id = folder["share_id"]
        if share_id not in share_ids:
            raise ValueError("Folder references an unknown vault")
        folders[share_id].append(folder)

    with ZipFile(destination, "x") as bundle:
        for number, vault in enumerate(vaults, 1):
            key = vault_key(vault)
            vault_items = items[key]
            vault_data = dict(data, vaults=[vault], items=vault_items, folders=folders[key[1]])
            vault_meta = dict(meta, vault_count=1, item_count=len(vault_items))
            viewer = (
                html[:meta_start] + viewer_literal(vault_meta) + html[meta_end:data_start]
                + viewer_literal(vault_data) + html[data_end:]
            )
            slug = re.sub(r"[^a-zA-Z0-9_-]+", "-", vault["name"]).strip("-")[:64]
            name = f"{number:03d}-{slug or 'vault'}.zip"
            with tempfile.TemporaryDirectory(dir=source.parent) as directory:
                inner = Path(directory) / "vault.zip"
                with ZipFile(inner, "x", compression=ZIP_DEFLATED) as archive:
                    archive.writestr("vault.html", viewer)
                bundle.write(inner, name)


if __name__ == "__main__":
    try:
        source, staged, destination = map(Path, sys.argv[1:])
        package(source, staged)
    except (KeyError, OSError, TypeError, ValueError):
        # A parser exception can include export contents. Do not print it.
        sys.exit("Could not read or package the Proton Pass HTML export.")
    try:
        # The staging directory is on the backup volume. Publish without overwriting.
        os.link(staged, destination)
    except FileExistsError:
        sys.exit("A ZIP already exists for this UTC timestamp.")
    except OSError:
        sys.exit("Could not publish the ZIP. Check backup volume permissions and hard-link support.")
