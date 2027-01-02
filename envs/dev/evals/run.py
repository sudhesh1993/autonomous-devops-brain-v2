"""Ask the real model about known cases and score its answers.

Run it before changing the model or the prompt, and again after:
    python evals/run.py
    MODEL_ID=in.anthropic.claude-haiku-4-5-20251001-v1:0 python evals/run.py
"""

import json
import os
import pathlib
import sys

from langchain_core.tools import tool

ROOT = pathlib.Path(__file__).parents[1]
sys.path.insert(0, str(ROOT / "modules/diagnosis/lambda"))
os.environ.setdefault("MODEL_ID", "in.anthropic.claude-haiku-5-5")
os.environ.setdefault("AWS_REGION", "ap-south-1")

import agent  # noqa: E402


def canned_tools(case):
    @tool
    def current_settings() -> str:
        """The resource's settings right now, including its name, tags and description."""
        return json.dumps(case["settings"])

    @tool
    def recent_changes() -> str:
        """Who changed this resource in the last 24 hours, and how."""
        return json.dumps(case["changes"])

    return [current_settings, recent_changes]


def main():
    cases = json.loads((ROOT / "evals/cases.json").read_text())
    passed, tokens_in, tokens_out = 0, 0, 0
    print(f"Model: {os.environ['MODEL_ID']}\n")

    for case in cases:
        incident = {
            "rule": case["rule"],
            "resource_type": case["resource_type"],
            "resource_id": "example-resource",
            "region": "ap-south-1",
            "summary": f"{case['resource_type']} triggered {case['rule']}",
            "opened_at": "2027-01-02T09:05:00Z",
        }
        expected = case["expect"] if isinstance(case["expect"], list) else [case["expect"]]
        try:
            answer, used = agent.investigate(incident, canned_tools(case))
        except Exception as error:
            print(f"ERROR {case['name']}: {error!r}")
            continue
        ok = answer["runbook"] in expected
        passed += ok
        tokens_in += used["input_tokens"]
        tokens_out += used["output_tokens"]
        print(f"{'PASS' if ok else 'FAIL'}  {case['name']}: {answer['runbook']} ({answer['confidence']}%)")
        if not ok:
            print(f"      expected {' or '.join(expected)}; cause given: {answer['root_cause']}")

    print(f"\n{passed} of {len(cases)} passed. Tokens: {tokens_in} in, {tokens_out} out.")
    sys.exit(0 if passed == len(cases) else 1)


if __name__ == "__main__":
    main()
