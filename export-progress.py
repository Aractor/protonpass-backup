"""Turn pass-cli's spinner output into safe, line-oriented backup progress."""

import re
import sys


ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
WARNING = re.compile(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\S*\s+(?:WARN|ERROR)\s")
ATTACHMENTS = re.compile(r"Downloading attachments: (\d+)/(\d+) (?:\((\d+)%\)|✓)")
COLLECTED = re.compile(r"Collected (\d+) item\(s\) across (\d+) vault\(s\)(?: with (\d+) attachment\(s\))?")


def relay(stream):
    reported = set()
    attachment_bucket = -1
    saw_warning = False

    def report(message):
        if message not in reported:
            reported.add(message)
            print(f"Proton Pass backup: {message}", flush=True)

    def process(raw, complete):
        nonlocal attachment_bucket, saw_warning
        line = ANSI.sub("", raw.decode("utf-8", errors="replace")).strip()
        line = re.sub(r"^[\u2800-\u28ff] ", "", line)
        # A warning can follow a spinner update on the same physical line.
        if complete and WARNING.search(line):
            saw_warning = True
        elif line == "Listing shares...":
            report("Listing vault and item shares.")
        elif line.startswith("Listing folders of "):
            report("Listing vault folders.")
        elif line == "Listing items...":
            report("Reading vault items.")
        elif line.startswith("Processing items"):
            report("Processing vault items.")
        elif line.startswith("Downloading attachments"):
            report("Downloading attachments.")
            match = ATTACHMENTS.fullmatch(line)
            if match:
                done, total, percent = match.groups()
                bucket = int(percent or 100) // 10
                if bucket > attachment_bucket:
                    attachment_bucket = bucket
                    report(f"Downloaded {done} of {total} attachments.")
        elif complete and (match := COLLECTED.fullmatch(line)):
            items, vaults, attachments = match.groups()
            summary = f"Collected {items} items across {vaults} vaults"
            if attachments is not None:
                summary += f" with {attachments} attachments"
            report(summary + ".")

    pending = b""
    while chunk := stream.read1(65536):
        records = re.split(rb"[\r\n]", pending + chunk)
        pending = records.pop()
        for record in records:
            process(record, complete=True)
        # The CLI flushes spinner updates without a trailing newline.
        if pending:
            process(pending, complete=False)
    process(pending, complete=True)

    # Proton may still write an archive after warning about missing data.
    return 3 if saw_warning else 0


if __name__ == "__main__":
    sys.exit(relay(sys.stdin.buffer))
