# LLM-Generated Release Notes: Setup Guide

The CI/CD pipeline generates release notes with Claude Sonnet 5.5 through DigitalOcean serverless inference, billed to the DigitalOcean account that owns the key. This document covers the one-time setup.

## Architecture

```
GitHub Actions (tag push)
  └─ DO_INFERENCE_KEY secret (model access key, inference only)
       └─ POST https://inference.do-ai.run/v1/messages (Anthropic Messages format)
            └─ Claude Sonnet 5.5 (anthropic-claude-sonnet-5.5)
                 └─ Release notes → GitHub Release
```

**Fallback**: If the secret is missing, the call fails, or the response is not a complete answer (`stop_reason` other than `end_turn`, or no text), the workflow writes a commit-list bullet format instead and logs a `::warning::` naming the cause. Releases are never blocked.

## Prerequisites

- A DigitalOcean account with funds in its Inference & Agents balance (serverless inference is prepaid)
- `doctl` authenticated to that account (for the local checks below)
- GitHub repository admin access (for secrets)

## Step 1: Confirm the Account Can Call the Model

Before creating a key, make one small call from your machine. It proves the account can reach the model and is not held for billing review:

```bash
doctl inference models list | grep anthropic-claude-sonnet-5.5
```

```bash
doctl inference messages create --model anthropic-claude-sonnet-5.5 --message "Say ok." --max-tokens 64
```

A `402 Payment Required` with "This account has been blocked" means the account's **Inference & Agents balance** is empty. Serverless inference is prepaid from that balance, separately from the monthly invoice, and pauses for every model at zero, while the rest of the account looks fine (`doctl account get` reports `active`). Add funds to the balance in the control panel, and turn on automatic recharge if it is offered, so a release never falls back because the balance ran out.

## Step 2: Create a Model Access Key

In the DigitalOcean control panel, open **Serverless Inference → Model Access Keys** and create a key named `civic-os-release-notes`.

Use a model access key, never a personal access token: a model access key can only call the inference API, so a leaked secret cannot reach Droplets, databases, DNS or billing.

Limit the key to the models the workflow uses. The current key allows Claude Sonnet 5.5 (the workflow's model) and Claude Sonnet 4.6 (the fallback if 5.5 has to be rolled back). A model the key does not list is refused, so switching models means adding the new model to the key first.

## Step 3: Add the GitHub Secret

1. Go to **Settings → Secrets and variables → Actions**
2. Create secret `DO_INFERENCE_KEY` with the model access key

The release job needs no other secret and no `id-token` permission.

## Request Shape

The workflow calls the endpoint with `curl`, not `doctl`: `doctl inference messages create --request` re-encodes the body and drops fields its SDK does not know, such as `output_config`.

Sonnet 5.5 request rules the workflow follows:
- No `temperature`, `top_p` or `top_k` (rejected)
- `output_config.effort` sets how much the model thinks; release notes use `low`
- Thinking is on by default and counts toward `max_tokens`, so `max_tokens` is 8192
- The response can start with a `thinking` block, so text is read by block type, never `.content[0]`

## Cost

Each release makes one call with about 40–60K input tokens (the context is capped at 200 KB) and 1–3K output tokens, thinking included. It is drawn from the prepaid Inference & Agents balance per token at DigitalOcean's listed rate for Claude Sonnet 5.5; see the model's entry on DigitalOcean's serverless inference pricing page.

## Verification

### Test the full pipeline

Push a prerelease tag:

```bash
git tag v0.99.0-rc.1
```

```bash
git push origin v0.99.0-rc.1
```

The "Generate LLM release notes" step should log the token usage, and the release should contain categorized notes.

### Test the fallback

Temporarily set `DO_INFERENCE_KEY` to an invalid value. Push another tag. The LLM step should log a warning with HTTP 401, and the release should contain a commit bullet list.

## Troubleshooting

**HTTP 401**: The secret is not a valid model access key, or the key was revoked.

**HTTP 402 "This account has been blocked"**: The Inference & Agents balance is empty (Step 1). It pauses every model, not only Sonnet 5.5; add funds to resume.

**`stop_reason=max_tokens`**: Thinking and text together exceeded `max_tokens`. Raise it or lower `output_config.effort`.

**`stop_reason=refusal`**: The model declined the request and the fallback ran. Check the release context for content that could trigger it.

**Model version changes**: When switching models, add the new model to the model access key (Step 2), update the `model` field in `.github/workflows/build-containers.yml`, check the new model's request rules (Sonnet 5.5's are above), and test the new model ID with the key first: the workflow only falls back with a warning when the call fails.

## Retiring the Earlier AWS Bedrock Setup

Releases through v0.88.0 called Bedrock through AWS OIDC. Sonnet 5.5 never worked there: the Anthropic Marketplace agreement had to be accepted, and the account's applied token quota for every Anthropic model from Opus 4.7 onward was 0 against a 6M default, which self-service quota requests cannot raise. Bedrock reports a missing agreement, an IAM denial and a zero quota with the same "not available for this account" error.

Once a DigitalOcean-generated release is confirmed, remove the AWS pieces:

1. Delete the `AWS_ACCOUNT_ID` repository secret
2. Delete the IAM role `civic-os-release-notes` (delete its `bedrock-invoke-sonnet` inline policy first)
3. Delete the GitHub OIDC identity provider if nothing else in the account uses it
