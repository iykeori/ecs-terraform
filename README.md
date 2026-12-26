# Project 6: a Laravel app on ECS Fargate, built from Terraform modules

The Nest app packaged as a Docker image and run on AWS Fargate, so there are no servers to manage. The infrastructure comes from 13 reusable modules in [terraform_module_git](https://github.com/iykeori/terraform_module_git), and new versions are set to deploy without downtime. Nest is a ready-made online shop with many sellers: a Laravel script built on the Botble CMS. It is the sample app here, and the work in this project is the cloud setup around it.

**In plain words:** the app is packed into an image, and AWS runs it without you looking after any server. The network, database and load balancer are built from reusable blocks of code.

**Status:** deployed and confirmed working on 10 or 11 December 2026, then destroyed to stop the cost. The real output is in [How it went live](#how-it-went-live). Some files changed after that run: see [What was changed after the run](#what-was-changed-after-the-run).

To deploy the same app automatically from GitHub, see [cicd-aws-project](https://github.com/iykeori/cicd-aws-project).

## Architecture

```mermaid
flowchart LR
  user([Visitor]) -->|HTTPS| alb[Application Load Balancer<br/>public subnets, 80 redirects to 443]
  r53[Route 53] -.-> alb
  alb -->|HTTP 80| ecs[Fargate task, ARM64<br/>private app subnets]
  ecs -->|MySQL over TLS| rds[(RDS MySQL<br/>private data subnets)]
  ecr[ECR image] --> ecs
  ecs --> logs[CloudWatch Logs]
  s3[(S3: SQL file)] --> fly[Flyway EC2<br/>runs once]
  fly -->|loads the schema| rds
```

The service keeps one task running (2 vCPU, 4 GB). During a deploy, ECS starts the new task and waits until it is healthy before it stops the old one.

## Words used here

| Word | Meaning |
|---|---|
| Terraform | A tool that builds cloud resources from code files. `apply` builds, `destroy` removes |
| Terraform state | The file where Terraform remembers what it built. It is kept in an S3 bucket, and a DynamoDB table stops two runs at once |
| Module | A reusable block of Terraform code, such as "a network" or "a database" |
| Image, ECR | An image is the app packed with everything it needs. ECR is where AWS stores images |
| ECS Fargate, task | ECS runs containers. Fargate means AWS supplies the servers. A task is one running copy of the app |
| Load balancer | The public front door. It spreads visitors across healthy servers |
| Flyway | A tool that runs SQL files in order. Here it creates the database tables once, from a small temporary server |
| ARM64, x86 | Two processor types. An image built for one doesn't run on the other |

## Before you start

- Terraform 1.5 or newer (this project ran on 1.5.7), AWS CLI v2, Docker with `buildx`, `jq`, and an AWS CLI profile
- An SSH key on your GitHub account, because Terraform downloads the modules over SSH. Test it with `ssh -T git@github.com`
- A public Route 53 hosted zone for your domain
- The AWS resources in [One-time setup](#one-time-setup)
- The secret `dev-secrets` in Secrets Manager, with `username`, `password`, `dbname` and `personal_access_token` (a GitHub token that can read your app repo). Use only letters and numbers in the password, because the build and migration scripts paste it into commands
- The SQL script `V1__nest.sql` in an S3 bucket
- **Your own app package.** The Nest app is in a private repo, so bring a PHP/Laravel app that meets these rules:

| Item | Requirement |
|---|---|
| GitHub repo | Contains `<app>.zip` at its root, tracked with Git LFS |
| The zip | Unpacks to a folder named `<app>/` holding `index.php`, an `.htaccess` that sends requests to `public/`, a `.env` file and the PHP dependencies (`vendor/`) |
| `.env` | Has an `APP_KEY`, and the keys `APP_NAME`, `APP_URL`, `APP_DEBUG`, `DB_HOST`, `DB_DATABASE`, `DB_USERNAME`, `DB_PASSWORD`. The build fills in the values |
| `config/database.php` | Reads `MYSQL_ATTR_SSL_CA` (Laravel's default file does) |

> **Run one Nest project at a time.** Projects 4, 5, 6 and 7 use the same resource names and the same `www` address, so destroy one before you build another.

> **Cost:** the NAT gateway, load balancer, Fargate task and RDS are billed by the hour. Destroy the stack when you finish testing.

## One-time setup

Skip any part you already have. If you have no AWS CLI profile yet, create one with `aws configure --profile <your-profile>`. Then get the code and set your profile:

```bash
git clone https://github.com/iykeori/ecs-terraform.git
cd ecs-terraform
export AWS_PROFILE=<your-profile> AWS_REGION=us-east-1 AWS_PAGER=""
aws sts get-caller-identity      # shows your account if the profile works
```

**1. Create the state bucket and lock table:**

```bash
aws s3api create-bucket --bucket <your-state-bucket>
aws s3api put-bucket-versioning --bucket <your-state-bucket> \
  --versioning-configuration Status=Enabled
aws dynamodb create-table --table-name terraform-state-lock \
  --attribute-definitions AttributeName=LockID,AttributeType=S \
  --key-schema AttributeName=LockID,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST
```

**2. Store the secrets.** Create a file named `dev-secrets.json` **outside this folder**:

```json
{
  "username": "admin",
  "password": "<letters and numbers only, 16 or more>",
  "dbname": "applicationdb",
  "personal_access_token": "<GitHub token that can read your app repo>"
}
```

```bash
aws secretsmanager create-secret --name dev-secrets --secret-string file://<path>/dev-secrets.json
rm <path>/dev-secrets.json
```

**3. Upload your files:**

```bash
aws s3api create-bucket --bucket <your-files-bucket>
aws s3 cp V1__nest.sql s3://<your-files-bucket>/V1__nest.sql
```

## Change these values

| File | Change |
|---|---|
| `backend.tf` | `bucket`, `dynamodb_table`, `profile` |
| `providers.tf` | `profile` |
| `main.tf` | `domain_name` and `alternative_names`, `sql_script_s3_uri`. The image address needs no change, because the account ID is looked up |
| `main.tf` | `amazon_linux_ami_id`, if you aren't in `us-east-1`. Images belong to one region |
| `docker/build-push-image.sh` | The settings at the top: domain, GitHub user, app repo and zip name |

## Deploy

**1. Build the infrastructure.** The app image needs the database address, so this comes first in a new account. Terraform finishes without waiting for the app, and the ECS task keeps failing to start until step 2 is done.

```bash
terraform init
terraform plan -out tfplan      # 50 to add
terraform apply tfplan
```

**2. Build and push the image.** It must be ARM64 to match the task. The script creates the ECR repository if it is missing.

```bash
./docker/build-push-image.sh "$(terraform output -raw rds_endpoint)"
```

Build on a computer with an ARM64 chip, such as an Apple silicon Mac. If you don't have one, use a small ARM64 (`t4g`) EC2 server with Docker, `git` and `jq`. Give its role permission to push to ECR and read `dev-secrets`, copy the `docker/` folder to it, and terminate it afterwards.

**3. Start the new image.**

```bash
aws ecs update-service --cluster nest-dev-cluster --service nest-dev-service --force-new-deployment
```

Use step 2 and step 3 again to ship a new version.

## Check that it works

```bash
aws ecs describe-services --cluster nest-dev-cluster --services nest-dev-service \
  --query 'services[0].[runningCount,desiredCount]' --output text   # 1  1
aws logs tail /ecs/nest-dev-td --since 10m
curl -I http://www.<domain>        # 301 to https
curl -I https://www.<domain>       # 200
curl -I https://www.<domain>/.env  # 404
```

## How it went live

These are the steps followed, with the real output from the terminal. `...` marks trimmed lines, and `<hidden>` replaces account details.

**1. Ran the first deploy (6 December).** The site returned 503. The container log showed why: the image was built for x86, and the task runs on ARM64.

```text
$ aws logs tail /ecs/nest-dev-td --since 30m
2026-12-06T21:15:15.609000+00:00 ecs/nest-dev-container/<hidden> exec /usr/local/bin/start-services.sh: exec format error

$ docker manifest inspect <hidden>.dkr.ecr.us-east-1.amazonaws.com/nest:latest | grep -i architecture
            "architecture": "amd64",
```

**2. Built the image on an ARM64 EC2 server and pushed it.** The laptop's Docker was out of working disk, so the four image files were copied to the server with `scp`. The build worked, but the server wasn't allowed to create the ECR repository. It was created separately, and the image was pushed by hand.

```text
$ uname -m
aarch64

$ chmod +x build-push-image.sh && ./build-push-image.sh
...
[+] Building 192.6s (29/29) FINISHED
...
Docker image built successfully!
...
aws: [ERROR]: An error occurred (AccessDeniedException) when calling the CreateRepository operation: User: <hidden> is not authorized to perform: ecr:CreateRepository ...
Error: Failed to create ECR repository

$ docker push $REPO:latest
...
latest: digest: sha256:<hidden> size: 4728
```

**3. Built the infrastructure again.**

```text
$ terraform apply
Apply complete! Resources: 50 added, 0 changed, 0 destroyed.
...
ecs_cluster_name = "nest-dev-cluster"
ecs_service_name = "nest-dev-service"
ecs_task_definition_name = "nest-dev-td"
```

**4. Checked the service and the load balancer.** One of one tasks was running, and the target was healthy.

```text
$ aws ecs describe-services ...
[
    1,
    1,
    [
        "(service nest-dev-service) has reached a steady state.",
        "(service nest-dev-service) (deployment <hidden>) deployment completed.",
...
$ aws elbv2 describe-target-health ...
        "healthy",
```

**5. Checked the site (10 December).** HTTP redirected to HTTPS, but the app sent visitors to `/install`, because the database was empty.

```text
$ curl -I http://www.iykeori.com
HTTP/1.1 301 Moved Permanently
...
Location: https://www.iykeori.com:443/

$ curl -I https://www.iykeori.com
HTTP/2 302 
...
location: https://www.iykeori.com/install
```

**6. Found the cause in the Flyway log.** MySQL 9.7 accepts only TLS connections.

```text
$ sudo grep -iE "jdbc|error|successfully applied|migrat" /var/log/cloud-init-output.log | tail -20
... Connections using insecure transport are prohibited while --require_secure_transport=ON.
Error Code : 3159
```

**7. Ran the migration over TLS.** This run was done by hand on the Flyway server, to prove the fix.

```text
$ sudo flyway -url="jdbc:mysql://<hidden>:3306/applicationdb?allowPublicKeyRetrieval=true&useSsl=true&trustServerCertificate=true" -user=admin -password="$PW" -locations=filesystem:sql migrate
...
Successfully validated 1 migration (execution time 00:00.110s)
...
Successfully applied 1 migration to schema `applicationdb`, now at version v1 (execution time 00:05.287s)
```

**8. Opened the site.**

```text
$ curl -sI https://www.iykeori.com | grep -iE "^HTTP|^location"
HTTP/2 200 
```

**About the image.** The ARM64 image was built from `docker/Dockerfile.original`. That file downloads the RDS certificate bundle and sets `MYSQL_ATTR_SSL_CA`, so the app connects to MySQL 9.7 over TLS. It doesn't pin the PHP version, and the live site reported PHP 8.5.13 on 10 December. `docker/Dockerfile` is a later version: see [What was changed after the run](#what-was-changed-after-the-run).

The output of the final destroy wasn't saved. A later check of the same account found no load balancers, databases or project VPCs left.

### Problems met on the way

| Problem | Fix |
|---|---|
| An interrupted apply left a state lock and resources that Terraform no longer tracked | Ran `terraform force-unlock`, then found the leftovers by tag and deleted them |
| The task stopped with `exec format error`, exit code 255 | Rebuilt the image for ARM64 |
| Docker on the laptop ran out of working disk | Built the image on a small ARM64 (`t4g`) EC2 server |
| The ECR repository had been deleted in that cleanup, and the build server wasn't allowed to create one | Created it separately, then pushed by hand |
| Flyway error 3159: the database accepts only TLS connections | Added `useSsl=true&trustServerCertificate=true` to the connection URL. The bundled driver ignores `sslMode` |
| A module fix had no effect | `terraform init -upgrade` to replace the cached copy |

## What was changed after the run

The output above is from the real run. These later changes **haven't been run on AWS from this folder yet**:

| Change | Why | Checked so far |
|---|---|---|
| The shared `ecs` module ignores task definition changes made outside Terraform (15 December) | So that Terraform doesn't undo a pipeline deploy | It ran live through Project 7, not from this folder |
| The shared migration module connects over TLS by itself | In step 7 this was done by hand | It ran live through Project 7. No run from this folder was recorded |
| The AWS account ID is looked up instead of written in the code | So that it isn't published | Terraform accepts it, and a simulated plan gives the same number of resources |
| `docker/Dockerfile` replaces `docker/Dockerfile.original` | It pins PHP 8.4, turns Laravel's debug page off and keeps the GitHub token out of the image. The original leaves the token in `.git/config` inside the image | It is based on Project 7's Dockerfile, which ran live there on x86. The ARM64 image hasn't been built |
| `docker/build-push-image.sh` rewritten | The one used in the run had the account ID and database address written in it. This one looks up the first and takes the second as an argument | Tried with stand-in commands only. It builds with the same options as the original: `--no-cache --platform linux/arm64` |
| `.gitignore` filled in | Keeps state and saved plans out of Git | Tested with sample files |

## Destroy

```bash
terraform destroy
aws ecr delete-repository --repository-name nest --force   # deletes the images too
```

## If something goes wrong

| What you see | Cause and fix |
|---|---|
| `exec format error`, exit code 255 | The image is x86 but the task is ARM64. Build with `--platform linux/arm64` |
| Site returns 500 | Read the container log. The PHP version must suit your app. Unpinned builds picked up PHP 8.5, which broke this app in the [CI/CD project](https://github.com/iykeori/cicd-aws-project), so the Dockerfile installs 8.4 by name |
| Site redirects to `/install` | The database is empty, or the app can't connect to it. MySQL 9.7 refuses connections without TLS, so the image must contain the RDS certificate bundle, as this Dockerfile does. Then read the Flyway server's `/var/log/cloud-init-output.log` |
| Flyway error 3159 | MySQL requires TLS. The module's connection URL needs `useSsl=true&trustServerCertificate=true` |
| A module change has no effect | Terraform is using its cached copy. Run `terraform init -upgrade` |
| `Error acquiring the state lock` | An earlier run was interrupted. Make sure nothing is running, then `terraform force-unlock <lock-id>` |

## Known limits

- The database password is written into the image. Pass it in from Secrets Manager at run time.
- Deploys use the `latest` tag. Use the Git commit SHA so that you can roll back.
- The database always uses the newest MySQL version that RDS offers. That is how it moved to 9.7, which needs TLS. Pin the version in the `rds` module.
- No autoscaling or deployment circuit breaker.
- The task role has broader permissions than the app needs.
- Module sources aren't pinned to a version.

## Files

| File | Purpose |
|---|---|
| `main.tf` | Calls the 13 modules and prints the outputs |
| `backend.tf`, `providers.tf` | Remote state and AWS provider |
| `docker/Dockerfile`, `docker/start-services.sh` | The app image, and the script that starts PHP and Apache in it |
| `docker/Dockerfile.original` | The Dockerfile used in the real run, kept for reference. Don't build from it |
| `docker/AppServiceProvider.php` | Copied into the app. Makes it write HTTPS links when `.env` has `APP_ENV=production` |
| `docker/build-push-image.sh` | Builds the ARM64 image and pushes it to ECR |
