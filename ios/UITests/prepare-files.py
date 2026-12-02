"""Copy test documents to the selected iPhone simulator's local Files provider."""
import plistlib
import subprocess
import sys
import time
from pathlib import Path
from shutil import copyfile


def locate_provider(groups):
    for metadata in groups.glob("*/.com.apple.mobile_container_manager.metadata.plist"):
        try:
            info = plistlib.loads(metadata.read_bytes())
        except (OSError, plistlib.InvalidFileException):
            continue
        if info.get("MCMMetadataIdentifier") == "group.com.apple.FileProvider.LocalStorage":
            return metadata.parent / "File Provider Storage"


device, container = sys.argv[1:3]
groups = Path(container).parents[2] / "Shared/AppGroup"
provider = locate_provider(groups)
if provider is None:
    subprocess.run(["xcrun", "simctl", "launch", device, "com.apple.DocumentsApp"], check=True)
    for _ in range(10):
        provider = locate_provider(groups)
        if provider is not None:
            break
        time.sleep(0.5)
if provider is None:
    raise SystemExit("The selected simulator has no local Files provider.")

provider.mkdir(exist_ok=True)
for file in ["ShaftLogin-Example.json", "ShaftBackup5-Example.json"]:
    copyfile(Path(__file__).resolve().parent / "Fixtures" / file, provider / file)
