# Google Cloud setup for publishing

One-time setup of the public apt repository and of the keyless upload from GitHub Actions
(Linear KUL-1012, FP-03). Run it as the owner of the project `kulturtelefon`, or in a session with
GCP admin rights, in a shell with `gcloud`, `jq` and `curl`. Nothing here creates a key.

What it creates:

- The Artifact Registry repository `freeswitch` (apt, europe-west3), readable by anyone.
- The service account `freeswitch-packages-upload`, which can write to that repository and nothing
  else.
- The OIDC provider `freeswitch-packages` in the existing workload identity pool `github`. It admits
  only a job of this repository that runs for a `v*` tag in the environment `publish`.
- A budget alert at 2 EUR for Artifact Registry, and a cleanup policy.

What it must not change: the provider `github-actions` and every binding that uses it
(`GCP_SOPS_SA` and the test copy account of kulturtelefon-proxy). Step 0 records the state that
step 7 compares.

## Variables

```bash
export PROJECT=kulturtelefon
export REGION=europe-west3
export REPO=freeswitch
export GH_REPO=anux-linux/freeswitch-packages
export GH_REPO_ID=1517128786          # gh api repos/anux-linux/freeswitch-packages --jq .id
export SA="freeswitch-packages-upload@${PROJECT}.iam.gserviceaccount.com"
export SOPS_SA="ansible-vault-decrypter@${PROJECT}.iam.gserviceaccount.com"
PROJECT_NUM=$(gcloud projects describe "$PROJECT" --format='value(projectNumber)')
export PROJECT_NUM
```

The repository id ties the provider to this repository rather than to its name: a deleted and
re-created repository of the same name gets a new id.

## 0. Record what exists

```bash
gcloud iam workload-identity-pools providers list --workload-identity-pool=github \
  --location=global --project="$PROJECT" --format='table(name.basename(),state,attributeCondition)'
gcloud iam service-accounts get-iam-policy "$SOPS_SA" --project="$PROJECT" --format=json \
  > before-sops-sa.json
gcloud iam workload-identity-pools providers describe github-actions \
  --workload-identity-pool=github --location=global --project="$PROJECT" --format=json \
  > before-provider.json
gcloud artifacts repositories list --project="$PROJECT" --location="$REGION"
```

The first list must show `github-actions` and no `freeswitch-packages`.

## 1. The repository

```bash
gcloud services enable artifactregistry.googleapis.com --project="$PROJECT"

gcloud artifacts repositories create "$REPO" --project="$PROJECT" --location="$REGION" \
  --repository-format=apt \
  --description="FreeSWITCH, sofia-sip and spandsp packages, built by github.com/${GH_REPO}" \
  --disable-vulnerability-scanning

gcloud artifacts repositories add-iam-policy-binding "$REPO" --project="$PROJECT" \
  --location="$REGION" --member=allUsers --role=roles/artifactregistry.reader
```

Vulnerability scanning is off: it is billed per scanned artifact, and the packages come from
pinned upstream releases that FP-06 checks every week.

If the last command fails with a message about a domain restriction, an organization policy
(`iam.allowedPolicyMemberDomains`) forbids public access. Stop there and report it: the apt
repository then needs a login on every server, which the plan does not cover.

## 2. The upload account

```bash
gcloud iam service-accounts create freeswitch-packages-upload --project="$PROJECT" \
  --display-name="Uploads FreeSWITCH packages from github.com/${GH_REPO}"

gcloud artifacts repositories add-iam-policy-binding "$REPO" --project="$PROJECT" \
  --location="$REGION" --member="serviceAccount:${SA}" --role=roles/artifactregistry.writer
```

No project-level role. `roles/artifactregistry.writer` can upload new versions; it cannot delete
versions or change the repository.

## 3. The provider

```bash
gcloud iam workload-identity-pools providers create-oidc freeswitch-packages \
  --project="$PROJECT" --location=global --workload-identity-pool=github \
  --display-name="freeswitch-packages tags" \
  --issuer-uri="https://token.actions.githubusercontent.com" \
  --attribute-mapping="google.subject=assertion.sub,attribute.repository=assertion.repository,attribute.ref=assertion.ref,attribute.environment=assertion.environment" \
  --attribute-condition="assertion.repository_id == '${GH_REPO_ID}' && assertion.repository == '${GH_REPO}' && assertion.ref.startsWith('refs/tags/v') && assertion.environment == 'publish'"
```

A token from a branch, a pull request, another tag or a job outside the environment `publish` is
refused before it is exchanged.

## 4. Let the provider use the account, and nothing else

```bash
gcloud iam service-accounts add-iam-policy-binding "$SA" --project="$PROJECT" \
  --role=roles/iam.workloadIdentityUser \
  --member="principalSet://iam.googleapis.com/projects/${PROJECT_NUM}/locations/global/workloadIdentityPools/github/attribute.repository/${GH_REPO}"
```

The `principalSet` names this repository, so a token of kulturtelefon-proxy (from the provider
`github-actions`) cannot use this account, and a token of this repository cannot use `GCP_SOPS_SA`,
whose binding names kulturtelefon-proxy.

## 5. Cleanup policy

The five newest versions of every package are kept. Any other version older than 180 days is
deleted (owner decision 2027-01-02). The versions that `versions.env` pins are kept too, whatever
their age: update the three prefixes in `keep-pinned` whenever a pin changes.

```bash
cat > cleanup-policy.json <<'EOF'
[
  {"name": "keep-newest-5", "action": {"type": "Keep"},
   "mostRecentVersions": {"keepCount": 5}},
  {"name": "keep-pinned", "action": {"type": "Keep"},
   "condition": {"versionNamePrefixes": ["1.11.5+kt1", "1.13.20+kt1", "3.1.2+kt1"]}},
  {"name": "delete-older-than-180-days", "action": {"type": "Delete"},
   "condition": {"olderThan": "180d"}}
]
EOF
gcloud artifacts repositories set-cleanup-policies "$REPO" --project="$PROJECT" \
  --location="$REGION" --policy=cleanup-policy.json --dry-run
```

It starts in dry-run mode. After the first publish, check the version names Artifact Registry
stores, so that the prefixes match them:

```bash
gcloud artifacts versions list --project="$PROJECT" --location="$REGION" --repository="$REPO" \
  --package=freeswitch
```

Keep policies win over delete policies. Nothing is older than 180 days before mid-2027, so the
dry run cannot delete anything before then. Switch it to real deletion (same command with
`--no-dry-run` instead of `--dry-run`) only once the dry-run entries in Cloud Logging show that the
pinned versions are kept.

## 6. Budget alert at 2 EUR

First look for an existing budget:

```bash
BILLING=$(gcloud billing projects describe "$PROJECT" --format='value(billingAccountName)' | sed 's#billingAccounts/##')
gcloud billing budgets list --billing-account="$BILLING" \
  --format='table(displayName,amount.specifiedAmount,budgetFilter.services,budgetFilter.projects)'
```

A budget over the whole project cannot warn at 2 EUR of Artifact Registry costs, because its
thresholds are shares of the total. If there is already a budget limited to Artifact Registry,
add the thresholds to it instead. Otherwise create one:

```bash
AR_SERVICE=$(curl -fsS -H "Authorization: Bearer $(gcloud auth print-access-token)" \
  "https://cloudbilling.googleapis.com/v1/services?pageSize=5000" \
  | jq -r '.services[] | select(.displayName == "Artifact Registry") | .name')
echo "$AR_SERVICE"   # must print exactly one line, services/XXXX-XXXX-XXXX

gcloud billing budgets create --billing-account="$BILLING" \
  --display-name="Artifact Registry (freeswitch packages)" \
  --budget-amount=2EUR \
  --filter-projects="projects/${PROJECT}" --filter-services="$AR_SERVICE" \
  --threshold-rule=percent=0.5 --threshold-rule=percent=1.0 \
  --threshold-rule=percent=1.0,basis=forecasted-spend
```

The amount must be in the billing account's currency. If that is not EUR, use the equivalent of
2 EUR in it. The alerts go to the billing account's administrators by e-mail.

## 7. Check

```bash
gcloud iam service-accounts get-iam-policy "$SOPS_SA" --project="$PROJECT" --format=json \
  | diff before-sops-sa.json - && echo "GCP_SOPS_SA unchanged"
gcloud iam workload-identity-pools providers describe github-actions \
  --workload-identity-pool=github --location=global --project="$PROJECT" --format=json \
  | diff before-provider.json - && echo "provider github-actions unchanged"
gcloud artifacts repositories get-iam-policy "$REPO" --project="$PROJECT" --location="$REGION"
gcloud iam service-accounts get-iam-policy "$SA" --project="$PROJECT"
gcloud projects get-iam-policy "$PROJECT" --flatten='bindings[].members' \
  --filter="bindings.members:${SA}" --format='value(bindings.role)'   # must print nothing
```

The repository policy must show `allUsers` as reader and the upload account as writer, nothing
more. The account's policy must show the one `principalSet` of this repository.

## 8. GitHub

In the settings of `anux-linux/freeswitch-packages`:

1. **Environments → New environment `publish`:**
   - Required reviewers: the people who may publish. Tick "Prevent self-review" if more than one
     person can approve.
   - Deployment branches and tags: "Selected branches and tags", rule `v*` of type Tag.
   - Environment variables (not secrets, neither value is secret):
     - `GCP_WIF_PROVIDER` = `projects/<PROJECT_NUM>/locations/global/workloadIdentityPools/github/providers/freeswitch-packages`
     - `GCP_UPLOAD_SA` = `freeswitch-packages-upload@kulturtelefon.iam.gserviceaccount.com`
2. **Rules → Rulesets → New tag ruleset** for `v*`: restrict deletions and updates (a published
   tag never moves).

Print the provider name with
`echo "projects/${PROJECT_NUM}/locations/global/workloadIdentityPools/github/providers/freeswitch-packages"`.

## Cost

Measured sizes of the FP-02 build (FreeSWITCH 1.11.5+kt1):

| What | Size | Where |
|---|---|---|
| Binary packages (uploaded) | 13.4 MB | Artifact Registry |
| Source packages | 21.3 MB | GitHub release, free |
| Debug symbols | 12 MB | workflow artifact only, 14 days, free for a public repository |

- **Storage:** about 13 MB for the first release, and the changed packages (mostly FreeSWITCH,
  about 11 MB) for each later one. With five versions kept that stays under 100 MB. Artifact
  Registry charges about USD 0.10 per GiB and month above 0.5 GiB free per billing account: at most
  about USD 0.01 a month, nothing if the billing account stays under the free tier.
- **Download:** a server downloads about 10 MB per install. Internet egress is billed at Google's
  Premium tier rate, a few cents per GiB: far below one cent per server.
- **Vulnerability scanning:** off, no cost.
- **Workload Identity Federation, service account, budget:** free.

Prices: [Artifact Registry pricing](https://cloud.google.com/artifact-registry/pricing), checked
2027-01-02. The budget alert of step 6 reports if this estimate is wrong.
