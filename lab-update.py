import argparse
import sys
import time
import requests
import urllib3

TARGETS = [
    {"url": "https://kibana.site-a.vcf.lab", "expected_text": "Elastic"},
    {"url": "https://grafana.site-a.vcf.lab/login", "expected_text": "Documentation"},
    "https://agentminder.site-a.vcf.lab/default/ui/v1/adminconsole/dashboard/200",
    "https://agentminder.site-a.vcf.lab/default/ui/v1/selfserviceconsole/home/200",
    {"url": "https://harbor-01a.site-a.vcf.lab/", "expected_text": "Harbor"},
]

INITIAL_WAIT_SECONDS = 300       # 5-minute startup delay
WAIT_LOG_INTERVAL_SECONDS = 30   # Echo remaining time every 30 seconds
CHECK_INTERVAL_SECONDS = 10
REQUEST_TIMEOUT_SECONDS = 5
IGNORE_SSL_ERRORS = True         # Bypass self-signed / internal CA certificate checks


def format_duration(seconds):
    mins, secs = divmod(int(seconds), 60)
    return f"{mins}m {secs:02d}s" if mins else f"{secs}s"


def initial_wait(total_seconds, log_interval):
    print(f"Waiting {format_duration(total_seconds)} before starting URL checks...", flush=True)
    end_time = time.monotonic() + total_seconds

    while True:
        remaining = end_time - time.monotonic()
        if remaining <= 0:
            break

        time.sleep(min(log_interval, remaining))

        remaining = max(0, round(end_time - time.monotonic()))
        if remaining > 0:
            print(f"  {format_duration(remaining)} remaining...", flush=True)

    print("Initial wait complete. Starting checks.", flush=True)


def normalize_target(entry):
    if isinstance(entry, str):
        return {"url": entry, "status": 200, "expected_text": []}

    text = entry.get("expected_text", [])
    if isinstance(text, str):
        text = [text]

    return {
        "url": entry["url"],
        "status": entry.get("status", 200),
        "expected_text": text,
    }


def check_url(target, verbose=False):
    url = target["url"]
    expected_status = target["status"]
    expected_texts = target["expected_text"]

    try:
        response = requests.get(
            url,
            timeout=REQUEST_TIMEOUT_SECONDS,
            verify=not IGNORE_SSL_ERRORS,
        )

        if verbose:
            print(f"\n--- Response body for {url} ---")
            print(response.text)
            print("--- End of response body ---\n")

        if response.status_code != expected_status:
            return False, f"Expected status {expected_status}, got {response.status_code}"

        missing = [t for t in expected_texts if t not in response.text]
        if missing:
            return False, f"Status {response.status_code}, missing text: {missing}"

        return True, f"OK ({response.status_code})"

    except requests.RequestException as e:
        return False, f"Request failed: {e}"


def parse_args():
    parser = argparse.ArgumentParser(description="Check URLs until all return expected responses.")
    parser.add_argument(
        "--test",
        action="store_true",
        help="Run a single check against all URLs and exit without looping.",
    )
    parser.add_argument(
        "--no-wait",
        action="store_true",
        help="Skip the initial 5-minute wait before checking URLs.",
    )
    parser.add_argument(
        "-v", "--verbose",
        action="store_true",
        help="Print the full response.text HTML for each checked URL.",
    )
    return parser.parse_args()


def main():
    args = parse_args()

    if IGNORE_SSL_ERRORS:
        urllib3.disable_warnings(urllib3.exceptions.InsecureRequestWarning)

    pending = [normalize_target(entry) for entry in TARGETS]

    if args.test:
        print(f"Running in TEST mode ({len(pending)} URL(s))...\n", flush=True)
    elif not args.no_wait and INITIAL_WAIT_SECONDS > 0:
        initial_wait(INITIAL_WAIT_SECONDS, WAIT_LOG_INTERVAL_SECONDS)

    while pending:
        still_failing = []
        if not args.test:
            print(f"\nChecking {len(pending)} URL(s)...", flush=True)

        for target in pending:
            success, message = check_url(target, verbose=args.verbose)
            status_label = "PASS" if success else "FAIL"
            print(f"  [{status_label}] {target['url']} -> {message}", flush=True)

            if not success:
                still_failing.append(target)

        if args.test:
            passed = len(pending) - len(still_failing)
            print(f"\nTest complete: {passed}/{len(pending)} passed.", flush=True)
            sys.exit(0 if not still_failing else 1)

        pending = still_failing

        if pending:
            print(f"Retrying {len(pending)} failed URL(s) in {CHECK_INTERVAL_SECONDS}s...", flush=True)
            time.sleep(CHECK_INTERVAL_SECONDS)

    print("\nAll URLs reported successfully!", flush=True)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\nStopped by user.")
