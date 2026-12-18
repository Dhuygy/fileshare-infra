# Zet de variabelen en het secret voor de pipelines in GitHub.
# Vereist: gh auth login, en een geslaagde apply van bootstrap/ en terraform/.
# Gebruik: .\scripts\github-setup.ps1 -Owner Dhuygy -AlertEmail jij@voorbeeld.be
param(
    [Parameter(Mandatory)][string]$Owner,
    [Parameter(Mandatory)][string]$AlertEmail
)
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot
$boot = terraform "-chdir=$root/bootstrap" output -json | ConvertFrom-Json
$main = terraform "-chdir=$root/terraform" output -json | ConvertFrom-Json

function Get-Sub($repo) {
    $r = gh api "repos/$Owner/$repo" | ConvertFrom-Json
    "repo:$($r.owner.login)@$($r.owner.id)/$($r.name)@$($r.id)"
}

$infra = @{
    INFRA_ROLE_ARN  = $boot.infra_role_arn.value
    STATE_BUCKET    = $boot.state_bucket.value
    DRIFT_ROLE_ARN  = $main.github_role_arns.value.drift
    ALERT_TOPIC_ARN = $main.alert_topic_arn.value
    INFRA_REPO_SUB  = Get-Sub "fileshare-infra"
    APP_REPO_SUB    = Get-Sub "fileshare-app"
}
$app = @{
    DEPLOY_ROLE_ARN  = $main.github_role_arns.value.deploy
    ARTIFACTS_BUCKET = $main.artifacts_bucket.value
}

foreach ($v in $infra.GetEnumerator()) { gh variable set $v.Key --body $v.Value --repo "$Owner/fileshare-infra" }
foreach ($v in $app.GetEnumerator()) { gh variable set $v.Key --body $v.Value --repo "$Owner/fileshare-app" }
gh secret set ALERT_EMAIL --body $AlertEmail --repo "$Owner/fileshare-infra"
