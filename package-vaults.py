"""Convert the pinned CLI's offline export to Proton Pass import ZIPs."""

import base64
import json
import os
import re
import sys
import tempfile
from collections import defaultdict
from datetime import datetime, timezone
from pathlib import Path
from zipfile import ZIP_DEFLATED, ZipFile

import pyzipper


def read_viewer_value(html, name):
    # The CLI embeds JSON inside a JavaScript string literal. Read it as data.
    match = re.search(rf"^[ \t]*<script>const {name} = ", html, re.MULTILINE)
    if match is None:
        raise ValueError("Unexpected Proton Pass viewer format")
    value, end = json.JSONDecoder().raw_decode(html, match.end())
    if not isinstance(value, str) or not html.startswith(";</script>", end):
        raise ValueError("Unexpected Proton Pass viewer value")
    return json.loads(value)


def camel_case(key):
    first, *parts = key.split("_")
    return first + "".join(part.capitalize() for part in parts)


def import_field(field):
    content = field["content"]
    kind = content["type"]
    if kind == "timestamp":
        value = datetime.fromtimestamp(content["unix_seconds"], timezone.utc).date().isoformat()
        data = {"timestamp": value}
    elif kind == "totp":
        data = {"totpUri": content["uri"]}
    elif kind in ("text", "hidden"):
        data = {"content": content["value"]}
    else:
        raise ValueError("Unsupported field type")
    return {"fieldName": field["name"], "type": kind, "data": data}


def import_sections(sections):
    return [
        {"sectionName": section["section_name"],
         "sectionFields": [import_field(field) for field in section["section_fields"]]}
        for section in sections
    ]


def import_item(item, files):
    source = item["content"]
    kind = source["kind"]
    fields = [import_field(field) for field in item["extra_fields"]]
    note = item["note"]
    content = {camel_case(key): value for key, value in source.items() if key != "kind"}

    if kind == "login":
        content["itemEmail"] = content.pop("email")
        content["itemUsername"] = content.pop("username")
        # The CLI exports descriptions of passkeys, without their private credential data.
        for passkey in content["passkeys"]:
            fields.append({"fieldName": "Passkey metadata", "type": "text",
                           "data": {"content": json.dumps(passkey, ensure_ascii=False)}})
        content["passkeys"] = []
    elif kind == "alias":
        kind = "note"
        address = item.get("alias_email")
        if address:
            note = f"{note}\n\nProton Pass alias: {address}".lstrip("\n")
    elif kind == "credit_card":
        kind = "creditCard"
        card_types = {"unspecified": 0, "other": 1, "visa": 2, "mastercard": 3, "americanexpress": 4}
        content["cardType"] = card_types[content["cardType"].lower()]
    elif kind == "identity":
        for key in ("extraPersonalDetails", "extraAddressDetails", "extraContactDetails", "extraWorkDetails"):
            content[key] = [import_field(field) for field in content[key]]
        content["extraSections"] = import_sections(content["extraSections"])
    elif kind in ("ssh_key", "wifi", "custom"):
        kind = camel_case(kind)
        content["sections"] = import_sections(content["sections"])
        if kind == "wifi":
            security_types = {"unspecified": 0, "unspecifiedwifisecurity": 0, "wpa": 1,
                              "wpa2": 2, "wpa3": 3, "wep": 4}
            content["security"] = security_types[content["security"].lower()]
    elif kind != "note":
        raise ValueError("Unsupported item type")

    return {
        "itemId": item["id"],
        "folderId": item.get("folder_id"),
        "state": 2 if item["trashed"] else 1,
        "createTime": int(datetime.fromisoformat(item["create_time"].replace("Z", "+00:00")).timestamp()),
        "modifyTime": int(datetime.fromisoformat(item["modify_time"].replace("Z", "+00:00")).timestamp()),
        "data": {
            "type": kind,
            "metadata": {"name": item["title"], "note": note, "itemUuid": item["item_uuid"]},
            "content": content,
            "extraFields": fields,
        },
        "files": files,
    }


def write_attachment(archive, attachment, item_number, file_number):
    name = re.sub(r"[/\\\x00-\x1f\x7f]", "_", attachment["name"]).strip() or "attachment"
    match = re.fullmatch(r"(.*)(\.[^.]+)", name)
    base, extension = match.groups() if match else (name, "")
    # Proton removes the unique infix to recover the original attachment name on import.
    filename = f"{base}.{item_number:016x}{file_number:016x}{extension}"
    payload = base64.b64decode(attachment["data_base64"], validate=True)
    if len(payload) != attachment["size"]:
        raise ValueError("Incomplete attachment")
    archive.writestr(f"Proton Pass/files/{filename}", payload)
    return filename


def package(source, destination, password):
    html = source.read_text(encoding="utf-8")
    meta = read_viewer_value(html, "__META_JSON")
    data = read_viewer_value(html, "__PAYLOAD_JSON")
    vaults = data["vaults"]
    if meta["encrypted"] or data["version"] != 2 or not vaults:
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

    with pyzipper.AESZipFile(str(destination), "x") as bundle:
        bundle.setencryption(pyzipper.WZ_AES, nbits=256)
        bundle.setpassword(password)
        vault_index = {}
        for number, vault in enumerate(vaults, 1):
            print(f"Proton Pass backup: Packaging vault {number} of {len(vaults)}.", flush=True)
            key = vault_key(vault)
            vault_items = items[key]
            name = f"{number:03d}-vault.zip"
            vault_index[name] = vault["name"]
            with tempfile.TemporaryDirectory(dir=source.parent) as directory:
                inner = Path(directory) / "vault.zip"
                with ZipFile(inner, "x", compression=ZIP_DEFLATED) as archive:
                    entries = []
                    for item_number, item in enumerate(vault_items, 1):
                        files = [
                            write_attachment(archive, attachment, item_number, file_number)
                            for file_number, attachment in enumerate(item["attachments"], 1)
                        ]
                        entries.append(import_item(item, files))
                    entry = {
                        "name": vault["name"],
                        "description": vault["description"],
                        "folders": [
                            {"folderId": folder["id"], "parentFolderId": folder.get("parent_folder_id"),
                             "name": folder["name"]}
                            for folder in folders[key[1]]
                        ],
                        "items": entries,
                    }
                    export = {"version": "1.43.0", "vaults": {key[0]: entry}}
                    archive.writestr("Proton Pass/data.json", json.dumps(export, ensure_ascii=False))
                bundle.write(str(inner), name)
        bundle.writestr("vaults.json", json.dumps(vault_index, ensure_ascii=False))


def publish_archive(staged, destination):
    try:
        with staged.open("r+b") as archive:
            os.fsync(archive.fileno())
    except OSError:
        sys.exit("Could not flush the staged ZIP. The backup was not published.")

    try:
        directory_fd = os.open(destination.parent, os.O_RDONLY | os.O_DIRECTORY)
    except OSError:
        sys.exit("Could not open the backup directory. The backup was not published.")

    try:
        # Publish without overwriting, then make the new directory entry durable.
        try:
            os.link(staged, destination.name, dst_dir_fd=directory_fd)
        except FileExistsError:
            sys.exit("A ZIP already exists for this UTC timestamp.")
        except OSError:
            sys.exit("Could not publish the ZIP. Check backup volume permissions and hard-link support.")

        try:
            os.fsync(directory_fd)
        except OSError:
            sys.exit("The ZIP was linked, but flushing the backup directory failed. Durability is unconfirmed.")
    finally:
        os.close(directory_fd)


if __name__ == "__main__":
    password = os.environ.get("EXPORT_ENCRYPTION_PASSWORD")
    if not password:
        sys.exit("Set EXPORT_ENCRYPTION_PASSWORD. Generate one with: openssl rand -hex 32")
    try:
        source, staged, destination = map(Path, sys.argv[1:])
        package(source, staged, password.encode("utf-8"))
    except (KeyError, OSError, OverflowError, TypeError, ValueError):
        # A parser exception can include export contents. Do not print it.
        sys.exit("Could not read or package the Proton Pass HTML export.")
    publish_archive(staged, destination)
