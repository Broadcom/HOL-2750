import subprocess
import time
from pathlib import Path

SCRIPT_PATH = Path("/lmchol/home/holuser/Documents/files/HOL-Repair-LabBoot.ps1")
DELAY_SECONDS = 30

def main() -> None:
    if not SCRIPT_PATH.is_file():
        raise FileNotFoundError(f"PowerShell script not found: {SCRIPT_PATH}")

    print(f"Waiting {DELAY_SECONDS} seconds before running {SCRIPT_PATH.name}...")
    time.sleep(DELAY_SECONDS)

    command = ["pwsh", "-NoProfile", "-File", str(SCRIPT_PATH)]
    result = subprocess.run(command, capture_output=True, text=True)

    if result.stdout:
        print("Output:\n", result.stdout)
    if result.stderr:
        print("Errors:\n", result.stderr)

    result.check_returncode()

if __name__ == "__main__":
    main()
