import argparse
import sys
import time
import requests

#TARGETS = [
#    "https://httpbin.org/status/200",
#    {"url": "https://example.com", "expected_text": "Example Domain"},
#    {"url": "https://example.com/dashboard", "expected_text": ["Welcome", "Status: Active"]},
#    {"url": "https://httpbin.org/status/204", "status": 204},
#

TARGETS = [
    {"url": "https://kibana.site-a.vcf.lab", "expected_text": "Elastic"},
    {"url": "https://grafana.site-a.vcf.lab/login", "expected_text": "Documentation"},
    "https://agentminder.site-a.vcf.lab/default/ui/v1/adminconsole/dashboard/200",
    "https://agentminder.site-a.vcf.lab/default/ui/v1/selfserviceconsole/home/200",
    {"url": "https://harbor-01a.site-a.vcf.lab/", "expected_text": "Harbor"},
]

CHECK_INTERVAL_SECONDS = 10
REQUEST_TIMEOUT_SECONDS = 5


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
        response = requests.get(url, timeout=REQUEST_TIMEOUT_SECONDS)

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
        "-v", "--verbose",
        action="store_true",
        help="Print the full response.text HTML for each checked URL.",
    )
    return parser.parse_args()


def main():
    args = parse_args()
    pending = [normalize_target(entry) for entry in TARGETS]

    if args.test:
        print(f"Running in TEST mode ({len(pending)} URL(s))...\n")

    while pending:
        still_failing = []
        if not args.test:
            print(f"\nChecking {len(pending)} URL(s)...")

        for target in pending:
            success, message = check_url(target, verbose=args.verbose)
            status_label = "PASS" if success else "FAIL"
            print(f"  [{status_label}] {target['url']} -> {message}")

            if not success:
                still_failing.append(target)

        if args.test:
            passed = len(pending) - len(still_failing)
            print(f"\nTest complete: {passed}/{len(pending)} passed.")
            sys.exit(0 if not still_failing else 1)

        pending = still_failing

        if pending:
            print(f"Retrying {len(pending)} failed URL(s) in {CHECK_INTERVAL_SECONDS}s...")
            time.sleep(CHECK_INTERVAL_SECONDS)

    print("\nAll URLs reported successfully!")


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\nStopped by user.")
