"""Runs the agent once for each new incident, saves the result and tells Slack."""

import json
import os
import time
import urllib.request
from datetime import datetime, timedelta, timezone

import boto3
from botocore.exceptions import ClientError
from langchain_core.tools import tool

import agent

table = boto3.resource("dynamodb").Table(os.environ["TABLE_NAME"])
ssm = boto3.client("ssm")
ec2 = boto3.client("ec2")
s3 = boto3.client("s3")
cloudwatch = boto3.client("cloudwatch")
cloudtrail = boto3.client("cloudtrail")
_webhook = None


def handler(event, context):
    for record in event["Records"]:
        image = record["dynamodb"]["NewImage"]
        diagnose(image["signal_key"]["S"], image["incident_id"]["S"])


def diagnose(signal_key, incident_id):
    incident = table.get_item(
        Key={"signal_key": signal_key}, ConsistentRead=True
    ).get("Item")

    if not incident or incident["incident_id"] != incident_id or incident["status"] == "RESOLVED":
        log("skipped", incident_id=incident_id, reason="already resolved or replaced")
        return
    if incident.get("diagnosis_notified"):
        log("skipped", incident_id=incident_id, reason="already diagnosed")
        return

    # On a retry after Slack failed, the answer is already saved.
    # Use it again and do not pay for the model twice.
    if "diagnosis" not in incident:
        started = time.monotonic()
        diagnosis, usage = agent.investigate(incident, evidence_tools(incident))
        log(
            "diagnosed",
            incident_id=incident_id,
            runbook=diagnosis["runbook"],
            confidence=diagnosis["confidence"],
            refused_runbook=diagnosis.get("refused_runbook"),
            seconds=round(time.monotonic() - started, 1),
            **usage,
        )
        incident = save(signal_key, incident_id, diagnosis)
        if incident is None:
            log("skipped", incident_id=incident_id, reason="resolved during diagnosis")
            return

    send_slack(incident)
    table.update_item(
        Key={"signal_key": signal_key},
        UpdateExpression="SET diagnosis_notified = :yes",
        ConditionExpression="incident_id = :id",
        ExpressionAttributeValues={":yes": True, ":id": incident_id},
    )


def save(signal_key, incident_id, diagnosis):
    try:
        return table.update_item(
            Key={"signal_key": signal_key},
            UpdateExpression="SET #s = :diagnosed, diagnosis = :diagnosis",
            ConditionExpression="incident_id = :id AND #s = :detected",
            ExpressionAttributeNames={"#s": "status"},
            ExpressionAttributeValues={
                ":diagnosed": "DIAGNOSED",
                ":detected": "DETECTED",
                ":diagnosis": diagnosis,
                ":id": incident_id,
            },
            ReturnValues="ALL_NEW",
        )["Attributes"]
    except ClientError as error:
        if error.response["Error"]["Code"] == "ConditionalCheckFailedException":
            return None
        raise


def evidence_tools(incident):
    """Tools take no arguments. Each is fixed to this incident's own resource,
    so the model cannot be talked into reading anything else."""
    resource_id = incident["resource_id"]
    resource_type = incident["resource_type"]

    @tool
    def current_settings() -> str:
        """The resource's settings right now, including its name, tags and description."""
        return as_text(lambda: describe(resource_type, resource_id))

    @tool
    def recent_changes() -> str:
        """Who changed this resource in the last 24 hours, and how."""
        return as_text(lambda: changes(resource_id))

    return [current_settings, recent_changes]


def describe(resource_type, resource_id):
    if resource_type == "AWS::EC2::SecurityGroup":
        group = ec2.describe_security_groups(GroupIds=[resource_id])["SecurityGroups"][0]
        return pick(group, "GroupName", "Description", "VpcId", "Tags", "IpPermissions")
    if resource_type == "AWS::EC2::Volume":
        volume = ec2.describe_volumes(VolumeIds=[resource_id])["Volumes"][0]
        return pick(volume, "Encrypted", "State", "Size", "Attachments", "Tags")
    if resource_type == "AWS::S3::Bucket":
        return s3.get_public_access_block(Bucket=resource_id)["PublicAccessBlockConfiguration"]
    if resource_type == "AWS::CloudWatch::Alarm":
        alarm = cloudwatch.describe_alarms(AlarmNames=[resource_id])["MetricAlarms"][0]
        return pick(
            alarm, "AlarmDescription", "Namespace", "MetricName", "Dimensions",
            "Threshold", "ComparisonOperator", "StateValue", "StateReason",
        )
    return {"note": f"No reader for {resource_type}"}


def changes(resource_id):
    now = datetime.now(timezone.utc)
    events = cloudtrail.lookup_events(
        LookupAttributes=[{"AttributeKey": "ResourceName", "AttributeValue": resource_id}],
        StartTime=now - timedelta(hours=24),
        EndTime=now,
        MaxResults=10,
    )["Events"]
    return [pick(event, "EventTime", "EventName", "Username") for event in events]


def pick(source, *names):
    return {name: source[name] for name in names if name in source}


def as_text(read):
    """A missing resource is evidence too, so give the model the error code."""
    try:
        return json.dumps(read(), default=str)[:6000]
    except ClientError as error:
        return json.dumps({"error": error.response["Error"]["Code"]})


def send_slack(incident):
    diagnosis = incident["diagnosis"]
    facts = "\n".join(f"• {escape(fact)}" for fact in diagnosis["evidence"])
    fix = diagnosis["runbook"]
    suggestion = "A person should decide" if fix == agent.ESCALATE else f"`{fix}`"
    text = (
        f"*:mag: Diagnosis: {escape(incident['rule'])}*\n"
        f"*Likely cause:* {escape(diagnosis['root_cause'])}\n"
        f"*Evidence:*\n{facts}\n"
        f"*Suggested fix:* {suggestion}\n"
        f"*AI confidence:* {diagnosis['confidence']}%\n"
        f"*Incident:* {incident['incident_id'][:8]}\n"
        "_Written by AI. Nothing has been changed._"
    )
    request = urllib.request.Request(
        webhook(),
        data=json.dumps({"text": text}).encode(),
        headers={"Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=5):
        pass


def webhook():
    global _webhook
    if _webhook is None:
        _webhook = ssm.get_parameter(
            Name=os.environ["SLACK_PARAMETER"], WithDecryption=True
        )["Parameter"]["Value"]
    return _webhook


def escape(text):
    return text.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def log(outcome, **fields):
    print(json.dumps({"outcome": outcome, **fields}))
