"""Controleert de echte AWS-omgeving op veiligheidsproblemen.

Terraform ziet bijvoorbeeld geen extra firewallregel die iemand in de console
toevoegt. Dit script wel. Het drukt elk probleem af op een eigen lijn.
"""

import os

import boto3

PROJECT = os.environ.get("PROJECT", "fileshare")
TAG = [{"Name": "tag:Project", "Values": [PROJECT]}]


def open_security_groups(ec2):
    vpcs = [v["VpcId"] for v in ec2.describe_vpcs(Filters=TAG)["Vpcs"]]
    if not vpcs:
        yield f"Geen VPC gevonden met tag Project={PROJECT}"
        return
    pages = ec2.get_paginator("describe_security_groups").paginate(
        Filters=[{"Name": "vpc-id", "Values": vpcs}]
    )
    for group in (g for page in pages for g in page["SecurityGroups"]):
        for rule in group["IpPermissions"]:
            cidrs = [r["CidrIp"] for r in rule["IpRanges"]] + [r["CidrIpv6"] for r in rule["Ipv6Ranges"]]
            if {"0.0.0.0/0", "::/0"} & set(cidrs):
                port = rule.get("FromPort", "alle")
                yield f"Security group {group['GroupName']} staat open voor het internet (poort {port})"


def exposed_instances(ec2):
    filters = TAG + [{"Name": "instance-state-name", "Values": ["running"]}]
    for page in ec2.get_paginator("describe_instances").paginate(Filters=filters):
        for instance in (i for r in page["Reservations"] for i in r["Instances"]):
            if instance.get("PublicIpAddress"):
                yield f"Instance {instance['InstanceId']} heeft een publiek IP-adres"
            if instance.get("MetadataOptions", {}).get("HttpTokens") != "required":
                yield f"Instance {instance['InstanceId']} laat IMDSv1 toe"


def public_buckets(s3):
    for bucket in s3.list_buckets()["Buckets"]:
        name = bucket["Name"]
        if not name.startswith(f"{PROJECT}-"):
            continue
        try:
            block = s3.get_public_access_block(Bucket=name)["PublicAccessBlockConfiguration"]
        except s3.exceptions.ClientError as error:
            if error.response["Error"]["Code"] != "NoSuchPublicAccessBlockConfiguration":
                raise
            block = {}
        if len(block) < 4 or not all(block.values()):
            yield f"Bucket {name} blokkeert publieke toegang niet volledig"


def plain_secrets(ssm):
    pages = ssm.get_paginator("describe_parameters").paginate(
        ParameterFilters=[{"Key": "Name", "Option": "BeginsWith", "Values": [f"/{PROJECT}/"]}]
    )
    for parameter in (p for page in pages for p in page["Parameters"]):
        if parameter["Type"] != "SecureString":
            yield f"SSM-parameter {parameter['Name']} is niet versleuteld"


def root_account(iam):
    summary = iam.get_account_summary()["SummaryMap"]
    if summary.get("AccountAccessKeysPresent"):
        yield "Het root-account heeft access keys"
    if not summary.get("AccountMFAEnabled"):
        yield "Het root-account heeft geen MFA"


def find_issues():
    ec2 = boto3.client("ec2")
    return [
        *open_security_groups(ec2),
        *exposed_instances(ec2),
        *public_buckets(boto3.client("s3")),
        *plain_secrets(boto3.client("ssm")),
        *root_account(boto3.client("iam")),
    ]


if __name__ == "__main__":
    for issue in find_issues():
        print(f"- {issue}")
