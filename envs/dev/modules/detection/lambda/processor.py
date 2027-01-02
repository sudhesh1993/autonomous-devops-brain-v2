"""Turns AWS Config and CloudWatch events into one incident per problem.

SQS can deliver a message twice, or out of order. So every change to an
incident is a conditional write: DynamoDB, not this code, decides who wins.
"""

import json
import os
import time
import urllib.request
import uuid

import boto3
from botocore.exceptions import ClientError

TABLE_NAME = os.environ["TABLE_NAME"]
SLACK_PARAMETER = os.environ["SLACK_PARAMETER"]
KEEP_RESOLVED_SECONDS = 90 * 24 * 3600

table = boto3.resource("dynamodb").Table(TABLE_NAME)
ssm = boto3.client("ssm")
_webhook = None


def handler(event, context):
    failures = []
    for record in event["Records"]:
        try:
            process(json.loads(record["body"]))
        except Exception as error:  # one bad message must not fail the batch
            log("failed", message_id=record["messageId"], error=repr(error))
            failures.append({"itemIdentifier": record["messageId"]})
    return {"batchItemFailures": failures}


def process(event):
    signal = normalise(event)
    if signal is None:
        log("ignored", event_id=event.get("id"))
        return

    incident = open_incident(signal) if signal["firing"] else resolve_incident(signal)

    if incident is None:
        # The write was refused: a duplicate, an old event, or nothing to resolve.
        # Carry on only if this same event saved its change but failed to notify.
        incident = unfinished_notification(signal)
        if incident is None:
            log("no_change", signal_key=signal["signal_key"], event_id=signal["event_id"])
            return

    send_slack(incident)
    mark_notified(incident)
    log("notified", signal_key=incident["signal_key"], status=incident["status"])


def normalise(event):
    """Convert each source into one common shape."""
    detail = event["detail"]

    if event["source"] == "aws.config":
        result = detail["newEvaluationResult"]["complianceType"]
        if result == "INSUFFICIENT_DATA":
            return None
        rule, resource = detail["configRuleName"], detail["resourceId"]
        kind = detail["resourceType"]
        # NOT_APPLICABLE is what a deleted resource gives, so it also resolves.
        firing = result == "NON_COMPLIANT"
        summary = f"{kind} {resource} breaks rule {rule}"

    elif event["source"] == "aws.cloudwatch":
        rule = resource = detail["alarmName"]
        kind = "AWS::CloudWatch::Alarm"
        firing = detail["state"]["value"] == "ALARM"
        summary = detail["state"].get("reason", "")

    else:
        return None

    return {
        "signal_key": f"{event['source']}#{rule}#{resource}",
        "event_id": event["id"],
        "event_time": event["time"],
        "source": event["source"],
        "rule": rule,
        "resource_id": resource,
        "resource_type": kind,
        "region": event["region"],
        "summary": summary[:500],
        "firing": firing,
    }


def open_incident(signal):
    """New problem, or an old one that came back after it was resolved."""
    return conditional_update(
        signal,
        update=(
            "SET #s = :new, incident_id = :incident, opened_at = :time, "
            "last_event_time = :time, last_event_id = :event, #src = :source, "
            "#rule = :rule, resource_id = :resource, resource_type = :kind, "
            "#region = :region, summary = :summary "
            "REMOVE resolved_at, expires_at, notified_status, diagnosis, diagnosis_notified"
        ),
        condition="attribute_not_exists(signal_key) OR (#s = :resolved AND last_event_time < :time)",
        names={"#s": "status", "#src": "source", "#rule": "rule", "#region": "region"},
        values={
            ":new": "DETECTED",
            ":resolved": "RESOLVED",
            ":incident": str(uuid.uuid4()),
            ":source": signal["source"],
            ":rule": signal["rule"],
            ":resource": signal["resource_id"],
            ":kind": signal["resource_type"],
            ":region": signal["region"],
            ":summary": signal["summary"],
        },
    )


def resolve_incident(signal):
    """Resolve from ANY open status. Version 1 looked only for DETECTED, so
    incidents stayed open once a later step had changed their status."""
    return conditional_update(
        signal,
        update=(
            "SET #s = :resolved, resolved_at = :time, last_event_time = :time, "
            "last_event_id = :event, expires_at = :expires"
        ),
        condition="attribute_exists(signal_key) AND #s <> :resolved AND last_event_time <= :time",
        names={"#s": "status"},
        values={
            ":resolved": "RESOLVED",
            ":expires": int(time.time()) + KEEP_RESOLVED_SECONDS,
        },
    )


def conditional_update(signal, update, condition, names, values):
    values = {**values, ":time": signal["event_time"], ":event": signal["event_id"]}
    try:
        return table.update_item(
            Key={"signal_key": signal["signal_key"]},
            UpdateExpression=update,
            ConditionExpression=condition,
            ExpressionAttributeNames=names,
            ExpressionAttributeValues=values,
            ReturnValues="ALL_NEW",
        )["Attributes"]
    except ClientError as error:
        if error.response["Error"]["Code"] == "ConditionalCheckFailedException":
            return None
        raise


def unfinished_notification(signal):
    item = table.get_item(
        Key={"signal_key": signal["signal_key"]}, ConsistentRead=True
    ).get("Item")
    if not item or item["last_event_id"] != signal["event_id"]:
        return None
    return None if item.get("notified_status") == item["status"] else item


def mark_notified(incident):
    try:
        table.update_item(
            Key={"signal_key": incident["signal_key"]},
            UpdateExpression="SET notified_status = :status",
            ConditionExpression="last_event_id = :event",
            ExpressionAttributeValues={
                ":status": incident["status"],
                ":event": incident["last_event_id"],
            },
        )
    except ClientError as error:
        # A newer event has already moved this incident on. Nothing to do.
        if error.response["Error"]["Code"] != "ConditionalCheckFailedException":
            raise


def send_slack(incident):
    resolved = incident["status"] == "RESOLVED"
    title = ":white_check_mark: Resolved" if resolved else ":rotating_light: Detected"
    text = (
        f"*{title}: {escape(incident['rule'])}*\n"
        f"*Resource:* {escape(incident['resource_id'])}\n"
        f"*Region:* {escape(incident['region'])}\n"
        f"*Details:* {'No longer detected' if resolved else escape(incident['summary'])}\n"
        f"*Incident:* {incident['incident_id'][:8]}"
    )
    request = urllib.request.Request(
        webhook(),
        data=json.dumps({"text": text}).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=5):
        pass  # urlopen raises on an error status, so SQS will retry


def webhook():
    global _webhook
    if _webhook is None:
        _webhook = ssm.get_parameter(Name=SLACK_PARAMETER, WithDecryption=True)[
            "Parameter"
        ]["Value"]
    return _webhook


def escape(text):
    """Stop event text from creating links or mentions in Slack."""
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def log(outcome, **fields):
    print(json.dumps({"outcome": outcome, **fields}))
