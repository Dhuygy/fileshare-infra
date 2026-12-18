# fileshare-infra

Infrastructuur voor een kleine fileshare op AWS: een **API** om bestanden te uploaden en een **website** om ze te bekijken en te downloaden. De code van beide staat in [fileshare-app](https://github.com/Dhuygy/fileshare-app), die hier als submodule in `app/` zit.

## Architectuur

```mermaid
flowchart LR
  C[Client] -->|POST /files + x-api-key| G1[API Gateway]
  G1 --> L1[Lambda upload]
  L1 -->|metadata: pending| D[(DynamoDB)]
  C -->|upload met tijdelijke URL| S[(S3)]
  S -->|event| L2[Lambda confirm]
  L2 -->|status: available| D

  B[Browser] -->|HTTPS| G2[API Gateway]
  G2 -->|VPC link| ALB[Interne ALB]
  ALB --> W1[EC2 in AZ a]
  ALB --> W2[EC2 in AZ b]
  W1 & W2 --> D
  B -->|download met tijdelijke URL| S
```

| | API | Website |
|---|---|---|
| Type | Serverless | Servers |
| Draait op | API Gateway + Lambda (Python) | API Gateway + ALB + Auto Scaling Group (Apache + gunicorn + Flask) |
| Geconfigureerd door | Terraform | Ansible, lokaal op elke instance bij het opstarten |

## Ontwerpkeuzes

| Keuze | Reden |
|---|---|
| Upload rechtstreeks naar S3 met een tijdelijke URL | Grote bestanden passen niet door Lambda, en de client krijgt nooit AWS-rechten |
| Aparte `confirm`-Lambda op een S3-event | De website toont alleen bestanden die echt geüpload zijn |
| Minstens 2 webservers over 2 AZ's, health checks op `/health` | Valt een server of AZ weg, dan blijft de site werken en wordt de server vervangen |
| Ansible draait op de instance zelf | Nieuwe servers van de Auto Scaling Group configureren zichzelf, zonder SSH |
| API Gateway voor een interne ALB | HTTPS zonder eigen domeinnaam, en geen enkele server is bereikbaar vanaf het internet |
| S3 en DynamoDB met versioning en point-in-time recovery | Verwijderde of overschreven data is te herstellen |
| Standaard één NAT gateway | Goedkoper. Valt die AZ uit, dan kunnen servers niet meer bij SSM of updates. Zet `nat_per_az = true` voor productie |

## Beveiliging

- **Geen AWS-keys in GitHub.** De pipelines loggen in via OIDC. Elke rol vertrouwt alleen de `main`-branch van één repo.
- **Drie rollen:** `infra` (beheer), `deploy` (alleen app-code vernieuwen) en `drift` (lezen en mailen).
- **Secrets** (API-sleutel en websitewachtwoord) worden door Terraform gegenereerd en staan versleuteld in SSM. Door `ephemeral` en `value_wo` komen ze niet in de state.
- **State** staat versleuteld in een private S3-bucket met versioning en locking.
- **Netwerk:** servers staan in private subnets. Elke security group laat alleen de vorige stap toe. Beheer gaat via Session Manager.
- **Servers:** IMDSv2 verplicht, versleutelde schijven, en de app draait als gebruiker zonder rechten.

## Uitrollen op een (nieuw) AWS-account

**Nodig:** Terraform 1.17.3, AWS CLI met een IAM-user met adminrechten, Git en GitHub CLI (`gh`). De commando's zijn voor PowerShell 7.

### 1. Code ophalen

```powershell
git clone --recurse-submodules https://github.com/Dhuygy/fileshare-infra.git infra
cd infra
```

Gebruik je een fork, pas dan de URL van de submodule aan in `.gitmodules`.

### 2. Bootstrap (één keer per account)

Maakt de state-bucket en de login voor GitHub. Dit kan niet via de pipeline, omdat die dit zelf nodig heeft.

```powershell
cd bootstrap
# infra_repo_sub in terraform.tfvars zetten, zie "Variabelen"
terraform init
terraform apply
```

### 3. Infrastructuur

```powershell
cd ../terraform
copy terraform.tfvars.example terraform.tfvars   # en invullen
terraform init -backend-config="bucket=<state_bucket uit stap 2>"
terraform apply
```

De webservers hebben daarna nog enkele minuten nodig om zich te configureren. Je krijgt ook een mail van AWS: klik op **Confirm subscription** om meldingen te ontvangen.

### 4. Pipelines

```powershell
cd ..
gh auth login
.\scripts\github-setup.ps1 -Owner <gebruiker> -AlertEmail <mail>
```

### 5. Inloggen

```powershell
cd terraform
terraform output app_url
aws ssm get-parameter --name /fileshare/web-password --with-decryption --query Parameter.Value --output text
```

## Variabelen

| Variabele | Verplicht | Uitleg |
|---|---|---|
| `alert_email` | ja | Ontvangt drift-, security- en storingsmeldingen |
| `infra_repo_sub`, `app_repo_sub` | ja | OIDC-naam van de repo's: `repo:OWNER@ID/REPO@ID` |
| `nat_per_az` | nee | NAT gateway per AZ in plaats van één |
| `instance_type` | nee | Standaard `t3.micro` |
| `max_upload_mb` | nee | Standaard 50 |
| `region` | nee | Standaard `eu-north-1`. Pas dan ook de regio aan in `terraform.tf` en de workflows |

De OIDC-naam opvragen:

```powershell
$r = irm https://api.github.com/repos/<gebruiker>/<repo>
"repo:$($r.owner.login)@$($r.owner.id)/$($r.name)@$($r.id)"
```

## Pipelines

| Pipeline | Start bij | Doet |
|---|---|---|
| 1. `infra.yml` | Push naar `main` | `fmt`, `validate` en Checkov, en alleen als die slagen `plan` + `apply` |
| 2. `deploy.yml` (in fileshare-app) | Push naar `main` | Tests, en alleen als die slagen de Lambda-code en webservers vernieuwen |
| 3. `drift.yml` | Elke ochtend, of handmatig | Drift zoeken met `terraform plan`, de live omgeving en de code scannen, en mailen bij een probleem |

Alle jobs draaien in een Docker-container.

## Versies koppelen

De submodule `app/` verwijst naar één exacte commit van fileshare-app. Een nieuwe omgeving start altijd met die versie. Een nieuwe app-versie vastleggen:

```powershell
git submodule update --remote app
git add app
git commit -m "App-versie bijgewerkt"
git push
```

## Bekende beperkingen

- De bootstrap en het bevestigen van de SNS-mail blijven manueel.
- De website heeft één gedeeld wachtwoord, geen aparte gebruikers.
- Verkeer tussen API Gateway, de ALB en de servers is HTTP, binnen het private netwerk.

## Opruimen

De NAT gateway, load balancer en servers kosten geld per uur.

```powershell
cd terraform
terraform destroy
```

Dit verwijdert ook alle geüploade bestanden. Zet pipeline 3 daarna uit in GitHub, anders meldt die elke dag drift.
