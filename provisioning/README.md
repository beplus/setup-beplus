# Setup beplus Provisioning (GitHub Action)

Composite GitHub Action that installs beplus Provisioning at a pinned version, with optional plugins, configures AWS credentials via OIDC and runs it.

---

## What it does

1. Installs `@beplus/provisioning` globally, and the plugins its inputs ask for (e.g. `@beplus/provisioning-plugin-mobile`)
2. Configures AWS credentials using OIDC (OpenID Connect) for secure, keyless authentication, with the IAM role ARN built from org, repo, and branch
3. Verifies AWS identity
4. Runs `beplus-provision`

The install comes first, so nothing it downloads or runs holds the provisioning role. It is held to:

- **An exact version.** The one pinned in `action.yml` (`PINNED_VERSION`), or `BE_PROVISIONING_VERSION`; a range or a
  tag fails the run. A release of beplus Provisioning reaches nobody by itself: whoever releases it changes the pin
  here, and the `v2` tag moves.
- **The private registry.** npm must map `@beplus` to one, or the run fails before it installs anything. That mapping
  comes from the [`cli`](../cli/README.md) action with `BE_NPM_AUTH: true`, which this action needs before it.
- **No install scripts**, but one: a `@beplus-serverless` Lambda is published without its bundle and makes it when it
  is installed (`beplus i aws lambda bundle`), so those packages' scripts run, and no other's. That command runs an
  `npm install` of the Lambda's own dependencies, before the AWS credentials too.

---

## Inputs

| Input | Required | Default | Description |
|------|----------|---------|-------------|
| `AWS_REGION` | No | `us-east-1` | AWS region to use |
| `BE_AWS_ACCOUNT_ID` | Yes | - | AWS Account ID where to install beplus Provisioning |
| `BE_PROVISIONING_VERSION` | No | the version pinned in `action.yml` | Exact version of `@beplus/provisioning` and its plugins |
| `BE_PROVISIONING_PLUGIN_MOBILE_ENABLED` | No | `false` | Whether to install the Mobile plugin |

---

## IAM Role Naming Convention

The action automatically constructs the IAM role ARN using the pattern:

```
arn:aws:iam::{BE_AWS_ACCOUNT_ID}:role/github-actions-{org}-{repo}-{branch}-provisioning
```

**Example:**
- Org: `bepluscloud`
- Repo: `monorepo`
- Branch: `main`
- Account: `123456789012`

**Result:** `arn:aws:iam::123456789012:role/github-actions-bepluscloud-monorepo-main-provisioning`

---

## Usage

Each example needs the `cli` action with `BE_NPM_AUTH: true` before it, as in the
[full workflow](#full-workflow-example).

### Minimal usage

```yaml
- uses: beplus/setup-beplus/provisioning@v2
  with:
    BE_AWS_ACCOUNT_ID: ${{ vars.BE_AWS_ACCOUNT_ID }}
```

---

### With mobile plugin enabled

```yaml
- uses: beplus/setup-beplus/provisioning@v2
  with:
    BE_AWS_ACCOUNT_ID: ${{ vars.BE_AWS_ACCOUNT_ID }}
    BE_PROVISIONING_PLUGIN_MOBILE_ENABLED: true
```

---

### Custom AWS region

```yaml
- uses: beplus/setup-beplus/provisioning@v1
  with:
    AWS_REGION: eu-central-1
    BE_AWS_ACCOUNT_ID: ${{ vars.BE_AWS_ACCOUNT_ID }}
```

---

### Full workflow example

```yaml
name: beplus Provisioning

on:
  workflow_dispatch:

permissions:
  id-token: write  # Required for OIDC
  contents: read

jobs:
  update-provisioning:
    runs-on: ubuntu-latest
    environment: ${{ github.ref_name }}

    steps:
      - uses: actions/setup-node@v6
        with:
          node-version: 22.14

      - uses: beplus/setup-beplus/cli@v2
        env:
          BE_NPM_TARGET: ${{ vars.BE_NPM_TARGET }}
          BE_NPM_TOKEN: ${{ secrets.BE_NPM_TOKEN }}
        with:
          BE_CLI_VERSION: latest
          BE_NPM_AUTH: true

      - uses: beplus/setup-beplus/provisioning@v2
        with:
          BE_AWS_ACCOUNT_ID: ${{ vars.BE_AWS_ACCOUNT_ID }}
          BE_PROVISIONING_PLUGIN_MOBILE_ENABLED: ${{ vars.BE_PROVISIONING_PLUGIN_MOBILE_ENABLED }}
```

---

## Prerequisites

### 1. Configure AWS OIDC for GitHub Actions

Your AWS account must have an OIDC identity provider configured for GitHub Actions. See [AWS documentation](https://docs.aws.amazon.com/IAM/latest/UserGuide/id_roles_providers_create_oidc.html).

### 2. Create IAM Role

Create an IAM role with the following:

**Trust Policy:**
```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::{ACCOUNT_ID}:oidc-provider/token.actions.githubusercontent.com"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "token.actions.githubusercontent.com:aud": "sts.amazonaws.com"
        },
        "StringLike": {
          "token.actions.githubusercontent.com:sub": "repo:{ORG}/{REPO}:*"
        }
      }
    }
  ]
}
```

**Role name:** `github-actions-{org}-{repo}-{branch}-provisioning`

**Permissions:** `@todo`

### 3. Set repository variables

In your repository settings → **Settings** → **Secrets and variables** → **Actions**:
- Add **Variable**: `BE_AWS_ACCOUNT_ID` (your AWS account ID)
- Add **Variable** (optional): `BE_PROVISIONING_PLUGIN_MOBILE_ENABLED` (set to `true` or `1` if needed)

Alternatively, set these at the **organization** or **environment** level for use across multiple repos.

### 4. Enable OIDC permissions in workflow

Your workflow must include the `id-token: write` permission:

```yaml
permissions:
  id-token: write
  contents: read
```

---

## See also

- [Setup beplus CLI](../cli/README.md)
- [Setup beplus Git](../git/README.md)
