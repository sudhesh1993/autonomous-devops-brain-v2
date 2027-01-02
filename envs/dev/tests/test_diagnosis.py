"""Tests the agent and its rules with a fake Bedrock. No account, no cost."""

import importlib.util
import pathlib
import sys

import boto3
import pytest
from moto import mock_aws

SOURCE = pathlib.Path(__file__).parents[1] / "modules/diagnosis/lambda"
KEY = "aws.config#adb-no-open-ssh#sg-1"
GOOD = {
    "root_cause": "Port 22 is open to the internet",
    "evidence": ["0.0.0.0/0 can reach port 22"],
    "runbook": "revoke_open_ssh",
    "confidence": 95,
}


class FakeBedrock:
    """Answers each Converse call with the next scripted tool call."""

    def __init__(self, *tool_calls):
        self.script = list(tool_calls)
        self.requests = []

    def converse(self, **request):
        self.requests.append(request)
        name, arguments = self.script.pop(0)
        return {
            "output": {"message": {"role": "assistant", "content": [
                {"toolUse": {"toolUseId": f"call-{len(self.requests)}", "name": name, "input": arguments}}
            ]}},
            "stopReason": "tool_use",
            "usage": {"inputTokens": 100, "outputTokens": 20, "totalTokens": 120},
            "metrics": {"latencyMs": 1},
            "ResponseMetadata": {"HTTPStatusCode": 200, "HTTPHeaders": {}},
        }


@pytest.fixture
def app(monkeypatch):
    for name, value in {
        "AWS_DEFAULT_REGION": "ap-south-1",
        "AWS_ACCESS_KEY_ID": "test",
        "AWS_SECRET_ACCESS_KEY": "test",
        "TABLE_NAME": "incidents",
        "SLACK_PARAMETER": "/adb/test/slack-webhook",
        "MODEL_ID": "in.anthropic.claude-haiku-5-5",
    }.items():
        monkeypatch.setenv(name, value)
    monkeypatch.delenv("AWS_PROFILE", raising=False)
    monkeypatch.syspath_prepend(str(SOURCE))
    for name in ("agent", "handler"):
        sys.modules.pop(name, None)

    with mock_aws():
        boto3.client("dynamodb").create_table(
            TableName="incidents",
            KeySchema=[{"AttributeName": "signal_key", "KeyType": "HASH"}],
            AttributeDefinitions=[{"AttributeName": "signal_key", "AttributeType": "S"}],
            BillingMode="PAY_PER_REQUEST",
        )
        import handler

        handler.table.put_item(Item=incident())
        handler.sent = []
        handler.real_send_slack = handler.send_slack
        monkeypatch.setattr(handler, "send_slack", lambda i: handler.sent.append(i["diagnosis"]))
        yield handler


def incident(**changes):
    return {
        "signal_key": KEY,
        "incident_id": "incident-1",
        "status": "DETECTED",
        "rule": "adb-no-open-ssh",
        "resource_id": "sg-1",
        "resource_type": "AWS::EC2::SecurityGroup",
        "region": "ap-south-1",
        "summary": "sg-1 breaks rule adb-no-open-ssh",
        "opened_at": "2027-01-02T09:00:00Z",
        **changes,
    }


def stub_agent(app, monkeypatch, answer=GOOD):
    calls = []

    def investigate(item, tools):
        calls.append(item["incident_id"])
        return app.agent.apply_rules(app.agent.Diagnosis(**answer), item["rule"]), {}

    monkeypatch.setattr(app.agent, "investigate", investigate)
    return calls


def saved(app):
    return app.table.get_item(Key={"signal_key": KEY})["Item"]


def test_agent_reads_evidence_then_answers(app, monkeypatch):
    monkeypatch.setattr(app, "changes", lambda resource_id: [])  # moto has no CloudTrail lookup
    bedrock = FakeBedrock(("current_settings", {}), ("recent_changes", {}), ("Diagnosis", GOOD))
    answer, usage = app.agent.investigate(incident(), app.evidence_tools(incident()), bedrock)
    assert answer["runbook"] == "revoke_open_ssh"
    assert usage == {"input_tokens": 300, "output_tokens": 60, "model_calls": 3}


def test_request_suits_the_model(app):
    bedrock = FakeBedrock(("Diagnosis", GOOD))
    app.agent.investigate(incident(), app.evidence_tools(incident()), bedrock)
    request = bedrock.requests[0]
    assert request["modelId"] == "in.anthropic.claude-haiku-5-5"
    assert request["inferenceConfig"] == {"maxTokens": 2000}  # sampling settings are not accepted
    names = {tool["toolSpec"]["name"] for tool in request["toolConfig"]["tools"]}
    assert names == {"current_settings", "recent_changes", "Diagnosis"}


def test_invalid_answer_is_sent_back_to_the_model(app):
    invented = {**GOOD, "runbook": "delete_everything"}
    bedrock = FakeBedrock(("Diagnosis", invented), ("Diagnosis", GOOD))
    answer, _ = app.agent.investigate(incident(), [], bedrock)
    assert answer["runbook"] == "revoke_open_ssh"


def test_confused_agent_stops(app):
    bedrock = FakeBedrock(*[("current_settings", {})] * 50)
    with pytest.raises(Exception, match="(?i)recursion"):
        app.agent.investigate(incident(), app.evidence_tools(incident()), bedrock)
    assert len(bedrock.requests) < 10


def test_runbook_for_another_rule_is_refused(app):
    wrong = app.agent.Diagnosis(**{**GOOD, "runbook": "block_public_bucket", "confidence": 100})
    answer = app.agent.apply_rules(wrong, "adb-no-open-ssh")
    assert answer["runbook"] == "escalate"
    assert answer["refused_runbook"] == "block_public_bucket"


def test_tools_take_no_arguments(app):
    for tool in app.evidence_tools(incident()):
        assert tool.args == {}


def test_missing_resource_is_reported_not_raised(app):
    settings = app.evidence_tools(incident(resource_id="sg-00000000000000000"))[0]
    assert "error" in settings.invoke({})


def test_saves_and_notifies(app, monkeypatch):
    stub_agent(app, monkeypatch)
    app.diagnose(KEY, "incident-1")
    assert saved(app)["status"] == "DIAGNOSED"
    assert saved(app)["diagnosis"]["confidence"] == 95
    assert len(app.sent) == 1


def test_repeat_does_not_pay_or_notify_twice(app, monkeypatch):
    calls = stub_agent(app, monkeypatch)
    app.diagnose(KEY, "incident-1")
    app.diagnose(KEY, "incident-1")
    assert len(calls) == 1
    assert len(app.sent) == 1


def test_slack_failure_reuses_the_saved_answer(app, monkeypatch):
    calls = stub_agent(app, monkeypatch)

    def slack_is_down(item):
        raise OSError("slack is down")

    with monkeypatch.context() as patch:
        patch.setattr(app, "send_slack", slack_is_down)
        with pytest.raises(OSError):
            app.diagnose(KEY, "incident-1")
    app.diagnose(KEY, "incident-1")
    assert len(calls) == 1
    assert len(app.sent) == 1


@pytest.mark.parametrize("change", [{"status": "RESOLVED"}, {"incident_id": "incident-2"}])
def test_closed_or_replaced_incident_is_skipped(app, monkeypatch, change):
    calls = stub_agent(app, monkeypatch)
    app.table.put_item(Item=incident(**change))
    app.diagnose(KEY, "incident-1")
    assert calls == []


def test_resolved_while_the_model_was_thinking(app, monkeypatch):
    def investigate(item, tools):
        app.table.put_item(Item=incident(status="RESOLVED"))
        return dict(GOOD), {}

    monkeypatch.setattr(app.agent, "investigate", investigate)
    app.diagnose(KEY, "incident-1")
    assert saved(app)["status"] == "RESOLVED"
    assert app.sent == []


def test_slack_message(app, monkeypatch):
    sent = []

    class Response:
        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

    monkeypatch.setattr(app, "webhook", lambda: "https://example.com")
    monkeypatch.setattr(
        app.urllib.request, "urlopen", lambda request, timeout: sent.append(request.data) or Response()
    )
    app.real_send_slack(incident(diagnosis={**GOOD, "root_cause": "<!channel> open"}))
    text = sent[0].decode()
    assert "&lt;!channel&gt;" in text
    assert "Nothing has been changed" in text
