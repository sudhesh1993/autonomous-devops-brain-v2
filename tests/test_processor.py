"""Runs against a fake AWS (moto), so it needs no account."""

import importlib.util
import json
import pathlib

import boto3
import pytest
from moto import mock_aws

SOURCE = pathlib.Path(__file__).parents[1] / "modules/detection/lambda/processor.py"
KEY = "aws.config#adb-no-open-ssh#sg-1"


@pytest.fixture
def app(monkeypatch):
    for name, value in {
        "AWS_DEFAULT_REGION": "ap-south-1",
        "AWS_ACCESS_KEY_ID": "test",
        "AWS_SECRET_ACCESS_KEY": "test",
        "TABLE_NAME": "incidents",
        "SLACK_PARAMETER": "/adb/test/slack-webhook",
    }.items():
        monkeypatch.setenv(name, value)
    monkeypatch.delenv("AWS_PROFILE", raising=False)

    with mock_aws():
        boto3.client("dynamodb").create_table(
            TableName="incidents",
            KeySchema=[{"AttributeName": "signal_key", "KeyType": "HASH"}],
            AttributeDefinitions=[{"AttributeName": "signal_key", "AttributeType": "S"}],
            BillingMode="PAY_PER_REQUEST",
        )
        spec = importlib.util.spec_from_file_location("processor", SOURCE)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        module.sent = []
        monkeypatch.setattr(module, "send_slack", lambda i: module.sent.append(i["status"]))
        yield module


def config_event(result, minute, event_id=None):
    return {
        "id": event_id or f"{result}-{minute}",
        "source": "aws.config",
        "time": f"2026-12-27T10:{minute:02d}:00Z",
        "region": "ap-south-1",
        "detail": {
            "configRuleName": "adb-no-open-ssh",
            "resourceId": "sg-1",
            "resourceType": "AWS::EC2::SecurityGroup",
            "newEvaluationResult": {"complianceType": result},
        },
    }


def alarm_event(state, minute):
    return {
        "id": f"{state}-{minute}",
        "source": "aws.cloudwatch",
        "time": f"2026-12-27T10:{minute:02d}:00Z",
        "region": "ap-south-1",
        "detail": {
            "alarmName": "adb-watch-demo-errors",
            "state": {"value": state, "reason": "test"},
        },
    }


def item(app, key=KEY):
    return app.table.get_item(Key={"signal_key": key}).get("Item")


def test_opens_then_resolves(app):
    app.process(config_event("NON_COMPLIANT", 1))
    app.process(config_event("COMPLIANT", 5))
    assert app.sent == ["DETECTED", "RESOLVED"]
    assert item(app)["resolved_at"] == "2026-12-27T10:05:00Z"


def test_duplicate_event_notifies_once(app):
    event = config_event("NON_COMPLIANT", 1)
    app.process(event)
    app.process(event)
    assert app.sent == ["DETECTED"]


def test_resolves_after_another_step_changed_the_status(app):
    """The version 1 bug."""
    app.process(config_event("NON_COMPLIANT", 1))
    app.table.update_item(
        Key={"signal_key": KEY},
        UpdateExpression="SET #s = :s",
        ExpressionAttributeNames={"#s": "status"},
        ExpressionAttributeValues={":s": "AWAITING_APPROVAL"},
    )
    app.process(config_event("COMPLIANT", 5))
    assert item(app)["status"] == "RESOLVED"


def test_old_event_cannot_reopen(app):
    app.process(config_event("NON_COMPLIANT", 1))
    app.process(config_event("COMPLIANT", 5))
    app.process(config_event("NON_COMPLIANT", 1))
    assert item(app)["status"] == "RESOLVED"
    assert app.sent == ["DETECTED", "RESOLVED"]


def test_returning_problem_gets_a_new_incident(app):
    app.process(config_event("NON_COMPLIANT", 1))
    first = item(app)["incident_id"]
    app.process(config_event("COMPLIANT", 5))
    app.process(config_event("NON_COMPLIANT", 9))
    assert item(app)["status"] == "DETECTED"
    assert item(app)["incident_id"] != first
    assert "expires_at" not in item(app)


def test_deleted_resource_resolves(app):
    app.process(config_event("NON_COMPLIANT", 1))
    app.process(config_event("NOT_APPLICABLE", 5))
    assert item(app)["status"] == "RESOLVED"


def test_healthy_resource_creates_nothing(app):
    app.process(config_event("COMPLIANT", 1))
    assert item(app) is None
    assert app.sent == []


def test_retry_sends_slack_message_that_failed(app, monkeypatch):
    event = config_event("NON_COMPLIANT", 1)

    def slack_is_down(incident):
        raise OSError("slack is down")

    with monkeypatch.context() as patch:
        patch.setattr(app, "send_slack", slack_is_down)
        with pytest.raises(OSError):
            app.process(event)

    app.process(event)
    assert app.sent == ["DETECTED"]


def test_cloudwatch_alarm(app):
    app.process(alarm_event("ALARM", 1))
    app.process(alarm_event("OK", 3))
    assert app.sent == ["DETECTED", "RESOLVED"]


def test_one_bad_message_does_not_fail_the_batch(app):
    result = app.handler(
        {
            "Records": [
                {"messageId": "bad", "body": "not json"},
                {"messageId": "good", "body": json.dumps(config_event("NON_COMPLIANT", 1))},
            ]
        },
        None,
    )
    assert result == {"batchItemFailures": [{"itemIdentifier": "bad"}]}
    assert app.sent == ["DETECTED"]


def test_slack_text_is_escaped(app):
    assert app.escape("<!channel> & <http://x|y>") == "&lt;!channel&gt; &amp; &lt;http://x|y&gt;"
