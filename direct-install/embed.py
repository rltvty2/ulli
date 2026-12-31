#!/usr/bin/python3
"""Copy mint-install.py into ulli-linux.py and ulli-windows.ps1, which are downloaded as single files."""
import os, re

here = os.path.dirname(os.path.abspath(__file__))
with open(f"{here}/mint-install.py", encoding="ascii") as f:
    program = f.read().rstrip("\n") + "\n"
if re.search(r"^'@", program, re.M):
    raise SystemExit("A line starting with '@ would end the text in PowerShell.")
for name, start, end, text in (
        ("linux/ulli-linux.py", 'MINT_INSTALLER = r"""', '""".replace("<QUOTES>", \'"""\')\n', program.replace('"""', "<QUOTES>")),
        ("windows/ulli-windows.ps1", "$script:MintInstaller = @'\n", "\n'@\n", program.rstrip("\n"))):
    path = f"{here}/../{name}"
    with open(path, encoding="utf-8", newline="") as f:
        script = f.read()
    before, rest = script.split(start, 1)
    after = rest.split(end, 1)[1]
    with open(path, "w", encoding="utf-8", newline="") as f:
        f.write(before + start + text + end + after)
    print("updated", os.path.normpath(path))
