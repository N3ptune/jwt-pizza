# Curiosity Report: Safe Deployment Pipelines with ECS rollback

## My personal interest

Throughout the field of software engineering, from the classes in university to the job market, and everywhere in between, CI/CD pipelines are constantly referred to or used. Splitting environments to ensure a bad ship to live doesn't take down production, GitHub Actions and action runners that ensure usability, and integrated safety layers to ensure proper functionality of build components. In my own personal experience, both my SWE and Web Engineer roles have had a heavy emphasis on these, especially the SWE role. For this, I'm going to specifically highlight ECS's built in rollback feature.

## What I did to research the topic

To understand this topic better, I read the articles in the resources list, as well as queried both the internet and AI about portions and terminology I was unsure of. I came in with a very broad perspective, and narrowed it down with a lot of help to specific safety guidelines, and then picked the most interesting one that I would have liked to have known more about during my internship, when there were several times I wish something had caught and rolled back. I also ran the experiments against my jwt-pizza-service deployment on AWS, gathering data and seeing the results and issues for myself. The biggest thing this turned up was that circuit breaker was off for my project at all, so this report not only helped me learn more, but also improve this project.

## What does ECS rollback do?

ECS's rollback is a feature that stops a bad deployment partway through and takes you back to the latest (functional) deployment. Its circuit breaker watches the new tasks as they roll out, and if they keep failing to start or failing their health checks, so the service can't reach a steady state, it marks the deployment as failed and rolls back.

## The challenge

The issue is that if a container starts, passes its health check, and then returns something like 500s on /api/order, this will still look healthy to ECS. So a deployment that is actually broken gets through this layer of security, and rollback is not initiated.

## Current state of the art

Automated rollback on ECS has grown from "did the tasks start?" towards "is the new version actually behaving?":

- **Deployment circuit breaker (preview December 2020).** Watches a rolling deployment for tasks that repeatedly fail to launch or fail health checks. With rollback enabled, it returns the service to its most recent `COMPLETED` deployment. It works only with the rolling update (`ECS`) deployment controller. In July 2026 AWS made its failure threshold configurable. This service's config already shows the newer `thresholdConfiguration` (`BOUNDED_PERCENT`, 50) and `resetOnHealthyTask` fields.
- **One-click rollback (May 2025).** A stop-deployment API and console action that roll a service back to its previous safe state on demand.
- **Built-in blue/green (July 2025) and linear/canary (October 2025).** Before this, ECS blue/green needed AWS CodeDeploy. Now ECS starts the new version alongside the old one and shifts traffic all at once (blue/green), in equal steps (linear), or a small slice first (canary). The old tasks stay up during a bake time so rollback is near-instant. Lifecycle hooks, usually Lambda functions, can run checks at stages such as before scale-up or at the production traffic shift, and fail the deployment.

The common direction is moving from "the container is running" to "the new version is proven healthy on real traffic before the old one goes away," with checks like lifecycle-hook tests during a bake time instead of just process liveness.

## The design of the fix

This experiment focuses on one safety layer: ECS's deployment circuit breaker with automatic rollback. I test it against two kinds of bad deploys:

1. **A crash.** The new container exits as soon as it starts. The service can never reach a steady state, so the circuit breaker should catch this and roll back to the last working deployment.
2. **A broken endpoint.** The new container starts and passes its health check, but every `/api/order` request returns a 500. This is the case from "The challenge" above. ECS sees a healthy task, so the circuit breaker isn't expected to catch it.

Each fault is deployed once with the circuit breaker off (baseline) and once with it on, so the two runs can be compared directly. Other layers, such as a post-deploy smoke test, a manual approval gate, or limiting concurrent deploys, could cover what the breaker misses, but they're outside the scope of this experiment.

## Experiment

### Environment (as found before starting)

- Region `us-east-1`, cluster `jwt-pizza-service`, service `jwt-pizza-service`, Fargate ARM64, desired count 1, 256 CPU / 512 MB.
- Rolling deploy: minimum healthy 100%, maximum 200%, circuit breaker **disabled**, bake time 0.
- ALB target group health check: `GET /api/docs`, every 30 s, 5 healthy / 2 unhealthy threshold. Deregistration delay 300 s. Service health-check grace period 60 s. No container-level health check.
- Every deploy used task definition `jwt-pizza-service:1` with image tag `:latest` and `update-service --force-new-deployment`, and the workflow did not wait for the rollout to finish.
- GitHub OIDC role `github-ci`. Its trust policy allows `sub` = `repo:N3ptune@17987227/jwt-pizza-service@1370096467:*`. Its permission policy `jwt-pizza-ci-deployment` allows `ecs:UpdateService` only (no register/describe).
- Public URL `https://pizza-service.jasonpizza-service.click`.

### Setup A: fault injection and versioned deploys (service repo)

**A1. `src/fault.js`**: reads `src/fault.json`; anything missing or unknown means `none`.

```js
const fs = require('fs');
const path = require('path');

const FAULTS = ['none', 'crash', 'broken', 'slow'];
const SLOW_START_MS = 150000;

function readFault(file = path.join(__dirname, 'fault.json')) {
  try {
    const fault = JSON.parse(fs.readFileSync(file, 'utf8')).fault;
    return FAULTS.includes(fault) ? fault : 'none';
  } catch {
    return 'none';
  }
}

function brokenOrders(fault) {
  return (req, res, next) => {
    if (fault === 'broken') {
      return res.status(500).json({ message: 'injected fault: broken' });
    }
    next();
  };
}

function startDelay(fault) {
  return fault === 'slow' ? SLOW_START_MS : 0;
}

module.exports = { FAULTS, SLOW_START_MS, readFault, brokenOrders, startDelay };
```

**A2. Wire it in.** In `src/service.js`, put `apiRouter.use('/order', fault.brokenOrders(fault.readFault()));` before the order router. In `src/index.js`, exit with code 1 when the fault is `crash`; otherwise call `app.listen` after `fault.startDelay(...)` ms.

**A3. `src/fault.test.js`**: unit tests for `readFault` (missing file, invalid JSON, unknown value, each valid value), `brokenOrders`, and `startDelay`. This keeps the 80% line-coverage threshold.

**A4. Workflow input and fault file** (`.github/workflows/ci.yml`):

```yaml
on:
  push:
    branches: [main]
  workflow_dispatch:
    inputs:
      fault:
        description: 'Fault to inject (curiosity experiments)'
        type: choice
        options: [none, crash, broken, slow]
        default: none
```

In the build job, after `Tests` and before `Create dist`:

```yaml
      - name: Write fault file
        run: |
          printf '{"fault": "%s"}' "${{ inputs.fault || 'none' }}" > src/fault.json
```

**A5. Versioned deploys.** Rolling back only helps if the previous revision points at a different image, but every deploy reused revision `:1` with `:latest`. The deploy job now tags each image with its build version, registers a new task definition revision, and points the service at it:

```yaml
      - name: Build and push container image
        id: build-image
        env:
          ECR_REGISTRY: ${{ steps.login-ecr.outputs.registry }}
          ECR_REPOSITORY: 'jwt-pizza-service'
        run: |
          docker build --platform=linux/arm64 -t $ECR_REGISTRY/$ECR_REPOSITORY:latest -t $ECR_REGISTRY/$ECR_REPOSITORY:$version --push .
          echo "image=$ECR_REGISTRY/$ECR_REPOSITORY:$version" >> $GITHUB_OUTPUT

      - name: Record current task definition
        run: |
          prev=$(aws ecs describe-services --cluster jwt-pizza-service --services jwt-pizza-service --query 'services[0].taskDefinition' --output text)
          echo "PREV_TD=$prev" >> $GITHUB_ENV
          aws ecs describe-task-definition --task-definition "$prev" --query taskDefinition > task-definition.json

      - name: Render task definition
        id: render
        uses: aws-actions/amazon-ecs-render-task-definition@v1
        with:
          task-definition: task-definition.json
          container-name: jwt-pizza-service
          image: ${{ steps.build-image.outputs.image }}

      - name: Deploy new container
        uses: aws-actions/amazon-ecs-deploy-task-definition@v2
        with:
          task-definition: ${{ steps.render.outputs.task-definition }}
          cluster: jwt-pizza-service
          service: jwt-pizza-service
          wait-for-service-stability: false
```

**A6. IAM.** Add these statements to `jwt-pizza-ci-deployment` so the pipeline can register task definitions and describe the service:

```json
{ "Sid": "RegisterTaskDefinitions", "Effect": "Allow",
  "Action": ["ecs:RegisterTaskDefinition", "ecs:DescribeTaskDefinition"], "Resource": "*" },
{ "Sid": "DescribeService", "Effect": "Allow",
  "Action": ["ecs:DescribeServices"],
  "Resource": "arn:aws:ecs:us-east-1:480009779030:service/jwt-pizza-service/jwt-pizza-service" }
```

**A7.** Run `npm test` (CI runs the full suite against its own MySQL before deploying; locally, the DB-backed tests need a MySQL that matches `config.js`). Push, and confirm the push run deploys `fault=none` with a new task definition revision and the new version at `GET /`.

### Setup B: measurement

The measurement scripts are in this repo's [`curiosity/`](curiosity/) folder, next to this report. They don't depend on the service code (they call `gh -R N3ptune/jwt-pizza-service` and `aws` directly), so they can be run from a checkout of this repo.

**B1. Local env file `curiosity/env.sh`** (gitignored; copy [`curiosity/env.example.sh`](curiosity/env.example.sh) and adjust): `AWS_REGION`, `CLUSTER`, `SERVICE`, `BASE`, `TG_ARN`, `LOG_GROUP`, `REPO`, `WF=ci.yml`, and `GH` (path to the `gh` executable).

**B2. Probe `curiosity/probe.sh`**: loops with a 1 s sleep; measured about one sample every 2.3 s, because of curl/TLS overhead from Windows Git Bash. Each sample logs the epoch time, the UTC time, the status of `GET /`, the status of `GET /api/order/menu`, and the version that `/` reports.

```bash
#!/usr/bin/env bash
# usage: curiosity/probe.sh <logfile>
source "$(dirname "$0")/env.sh"
while true; do
  epoch=$(date +%s); ts=$(date -u +%H:%M:%S)
  out=$(curl -s -m 5 -w ' %{http_code}' "$BASE/"); rcode=${out##* }
  ver=$(printf '%s' "${out% *}" | jq -r '.version // "-"' 2>/dev/null); ver=${ver:--}
  mcode=$(curl -s -m 5 -o /dev/null -w '%{http_code}' "$BASE/api/order/menu")
  echo "$epoch $ts $rcode $mcode $ver" >> "$1"
  sleep 1
done
```

**B3. Analysis commands.** A sample counts as an error if either status isn't 200. Its error time runs until the next sample.

```bash
# error seconds (total, root-only, menu-only)
awk 'NR>1{d=$1-pt; if(pb) e+=d; if(pr) er+=d; if(pm) em+=d}
     {pt=$1; pr=($3!=200); pm=($4!=200); pb=(pr||pm)}
     END{printf "error_s=%d root_err_s=%d menu_err_s=%d\n", e, er, em}' LOG
# first / last error sample
awk '($3!=200||$4!=200){if(!f)f=$2; l=$2} END{print "first_err="f, "last_err="l}' LOG
# version transitions
awk '$5!=v{print $2, $5; v=$5}' LOG
```

**B4. ECS events, deployments, and task-stop reasons** after each run. `START` is the run's start time in **local** time, because the CLI prints `createdAt` in local time (-07:00):

```bash
OUT=curiosity/logs/<exp>-<fault>-ecs-events.txt
aws ecs describe-services --cluster $CLUSTER --services $SERVICE \
  --query "reverse(services[0].events[?createdAt>='$START'].[createdAt,message])" --output text > $OUT
aws ecs describe-services --cluster $CLUSTER --services $SERVICE --query 'services[0].deployments' >> $OUT
T=$(aws ecs list-tasks --cluster $CLUSTER --service-name $SERVICE --desired-status STOPPED --query taskArns --output text)
aws ecs describe-tasks --cluster $CLUSTER --tasks $T \
  --query 'tasks[].[taskDefinitionArn,createdAt,stoppedAt,stopCode,stoppedReason,containers[0].exitCode]' --output text >> $OUT
```

**B5. Timing definitions.**
- **T0**: start of the `Deploy new container` step (`gh run view <id> --json jobs`).
- **Time to detect**: from T0 to the first ECS event saying the circuit breaker tripped, the deployment failed, or a rollback started. If no such event appears, the fault was "not caught".
- **Time to recover**: from the first error sample to the last error sample, ending when the probe shows the last known-good version again. If nothing caught the fault, recovery happens through the manual `fault=none` reset deploy.

### Run procedure (every fault run)

`curiosity/run_fault.sh <exp> <fault> [observe_secs=480] [reset=yes]` does all of the following. `curiosity/analyze.sh <probe log>` runs the B3 commands.

1. Record the starting task definition revision and live version, then start the probe in the background (`curiosity/logs/<exp>-<fault>-probe.log`).
2. `gh workflow run ci.yml -f fault=<fault>`, then `gh run watch <id>`. If a run takes more than 10 minutes, cancel it and record it as hung.
3. After the workflow finishes, poll ECS every 15 s for up to `observe_secs` (480 s) until the service has a single deployment with `rolloutState=COMPLETED`, and record whether it got there.
4. Reset: dispatch `fault=none`, wait for a stable rollout, and confirm `curl $BASE/` returns the version tagged on the reset's task definition. The probe keeps running through the reset, so one log covers the fault and the recovery.
5. Stop the probe, then save the ECS events (B4), the run JSON for both runs (`<exp>-<fault>-fault-run.json`, `-reset-run.json`), and a timestamped notes file (`<exp>-<fault>-notes.txt`).
6. Record the results under that experiment in the Analysis section, including the run URLs.

The `none` control run skips step 4.

### E0: Baseline (no safety layers)

Pipeline = Setup A only; circuit breaker disabled. Runs: `none` (control), then `crash` and `broken`, each followed by a reset. Because ECS never finishes rolling out `crash`, the script watches it for 8 minutes after the workflow ends before resetting.

Expected: every workflow run is green because the deploy step doesn't wait for the rollout.
- `crash`: ECS keeps launching tasks that exit. The old task keeps serving (minimum healthy 100%), so 0 error seconds, and the rollout never completes.
- `broken`: the new task passes the `/api/docs` health check and replaces the old task, so menu requests return 500 until the manual reset.

### E1: ECS circuit breaker with rollback

Enable the breaker (the other deployment settings are unchanged):

```bash
aws ecs update-service --cluster $CLUSTER --service $SERVICE \
  --deployment-configuration "deploymentCircuitBreaker={enable=true,rollback=true},maximumPercent=200,minimumHealthyPercent=100"
```

Runs: `crash`, `broken`, each followed by a reset. For `crash`, the observation window is 15 minutes (`run_fault.sh E1 crash 900`), not 8. With one desired task the breaker's failure threshold is 3 tasks, and in E0 three crashed tasks took about 11 minutes. For each run, record:
- the ECS events showing the breaker tripping and the rollback
- the number of failed tasks before it tripped
- the task definition revision after the rollback
- the GitHub workflow result

Expected:
- `crash`: the breaker trips after a few failed tasks and rolls back to the previous revision, with 0 error seconds. The workflow stays green because it doesn't wait.
- `broken`: not caught, because the tasks pass the health check, so behaviour should match E0 `broken`.

### Cleanup

Leave the service on `fault=none`. Record the final circuit-breaker setting and task definition revision.

## Analysis

### Results

Raw observations only. What I learned follows the results.

#### Setup

Results:
- 2026-11-30, before any deploy: live version `20261116.152738`, task definition `jwt-pizza-service:1`, circuit breaker `enable=false, rollback=false`.
- Probe calibration (`curiosity/logs/baseline-noise-probe.log`, 60 s, no deploy): 26 samples (≈2.3 s per sample), all `200 200`, 0 error seconds.
- Ad-hoc latency check: `/` ≈0.5 s, about 0.4 s of it TLS. `/api/order/menu` usually ≈0.5 s, with spikes of 1.8 s and one >10 s timeout (first request of the session). Probe timeout raised from 3 s to 5 s because of this.
- Local `npm test`: the 30 DB-backed tests fail with `Access denied for user 'root'@'localhost'` (the local MySQL root password differs from `config.js`). `fault.test.js` passes 10/10; `fault.js` and `service.js` have 100% line coverage.
- Setup A deploy (push of `dd97936`), [run 46453226632](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46453226632): success. Build 15:41:32–15:42:07Z, deploy 15:42:10–15:43:46Z. ECS: new task started 15:43:53Z, target registered 15:44:23Z, old task stopped 15:45:13Z, draining began 15:45:22Z, deployment completed 15:46:24Z. Revision `:2`, image `:20261130.154201`. Probe (`setupA-push-probe.log`): 128 samples, 0 error seconds. `/` returned old and new versions alternately from 15:44:27 to 15:45:24Z.
- IAM: `jwt-pizza-ci-deployment` v3 (set as default 2026-11-30) adds `ecs:RegisterTaskDefinition`, `ecs:DescribeTaskDefinition` (`*`) and `ecs:DescribeServices` (service ARN). The previous default was v2.
- Scope cut on 2026-11-30 during E0: the experiment narrowed to the circuit breaker only. E0 `slow` was not run.

#### E0: Baseline

Results (all times UTC, 2026-11-30; circuit breaker `enable=false, rollback=false` throughout):

**E0 `none`** ([run 46454416575](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46454416575)): files `E0-none-*`
- Workflow: success. Dispatched 15:47:49, completed 15:50:02. `Deploy new container` step 15:49:41–15:49:42 (about 1 s, since it doesn't wait).
- ECS: new task started 15:49:58, target registered 15:50:27, old task stopped 15:51:18, draining began 15:51:28, deployment completed 15:52:20. Revision `:2` → `:3`, version `20261130.154201` → `20261130.154818`.
- Probe: 133 samples (15:47:41–15:52:47), all `200 200`, 0 error seconds. `/` returned old and new versions alternately from 15:50:32 to 15:51:31.

**E0 `crash`** ([fault run 46455451361](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46455451361), [reset run 46457630062](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46457630062)): files `E0-crash-*`
- Workflow: success. Dispatched 15:53:17, completed 15:55:33. `Deploy new container` step 15:55:16–15:55:17.
- Registered revision `:4`. Script result: "service NOT stable 480 s after fault run finished" (checked until 16:04:29). At 16:04:32 the service's task definition was `:4`, but `/` still returned the old version `20261130.154818` and the menu returned 200.
- Crashed `:4` tasks (from `describe-tasks`): three tasks, all `EssentialContainerExited`, exit code 1, `startedAt` empty:
  - created 15:55:23, stopped 16:01:52
  - created 16:02:00, stopped 16:03:14
  - created 16:03:19, stopped 16:06:59 (stopped when the reset deployment started)
- ECS events during the crash deployment: task started 15:55:23, then "registered 1 targets" 15:55:53. "Deregistered 1 targets" was logged twice at 15:56:33, with draining on taskSet `ecs-svc/9806835061867679574`. No events between 15:56:33 and 16:02:01. Further task starts at 16:02:01 and 16:03:19, each followed by a deregister/drain event. No circuit-breaker, deployment-failed, or rollback events.
- Old task `779eb677` (`:3`) kept running until 16:15:02, which was after the reset.
- Reset: `Deploy new container` 16:06:36. Revision `:5`, version `20261130.160506`, live and stable at 16:09:55 (ECS "deployment completed" 16:09:44). Old/new versions alternated on `/` from 16:07:46 to 16:08:38.
- Probe: 437 samples (15:53:10–16:10:03), all `200 200`, 0 error seconds. The crash build's version never appeared on `/`.

**E0 `broken`** ([fault run 46458745182](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46458745182), [reset run 46459704805](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46459704805)): files `E0-broken-*`
- Workflow: success. Dispatched 16:10:22, completed 16:12:32. `Deploy new container` step 16:12:07–16:12:07.
- ECS: `:6` task started 16:12:28, target registered 16:12:58, old task stopped 16:13:49, draining 16:13:58, deployment completed 16:15:00, steady state. No circuit-breaker or rollback events. At 16:15:08: version `20261130.161050`, menu 500.
- Probe: first error 16:13:05, the same sample where the broken version first appeared on `/`. `/` returned the broken and old versions alternately until 16:14:03, then only the broken version.
- Reset: `Deploy new container` 16:16:51. Revision `:7`, version `20261130.161548` first seen 16:17:52. Broken and reset versions alternated until 16:18:42. Last error 16:18:42. ECS "deployment completed" 16:19:34, script confirmed live and stable 16:19:37.
- Probe totals: 245 samples (16:10:13–16:19:44). 118 samples `200 500`, 127 `200 200`. Error seconds 277 (`/` 0, menu 277). `/` never failed.

**Other observations during E0**
- Every task replaced by a deploy stopped with `ServiceSchedulerInitiated`, exit code 137. Stop times: `:1` at 15:51:44, `:2` at 15:57:49, `:3` at 16:15:02, `:5` at 16:20:15. These are several minutes after the matching "begun draining" events; the target group's deregistration delay is 300 s.
- `aws ecs list-tasks --service-name … --desired-status STOPPED` returned nothing; listing by cluster returned all 8 stopped tasks. The full task list is in `stopped-tasks-1700Z.txt`.
- The Setup A probe process was never stopped and kept logging until 17:20:17 local (16:20:17 UTC). Its extra samples, covering all of E0, are in `setupA-stray-probe-continued.log` (873 samples); `setupA-push-probe.log` was trimmed back to its original 128 samples.

#### E1: Circuit breaker with rollback

Results (all times UTC, 2026-11-30). Breaker enabled at 16:22:18 with `update-service`. Afterwards: `enable=true, rollback=true, resetOnHealthyTask=true, thresholdConfiguration BOUNDED_PERCENT 50`, min/max 100/200, still one `COMPLETED` deployment of `:7` (no new deployment triggered).

**E1 `crash`** ([fault run 46461177729](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46461177729), [reset run 46464872636](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46464872636)): files `E1-crash-*`, observation window 900 s
- Workflow: success. Dispatched 16:22:47, completed 16:25:06. `Deploy new container` step 16:24:42–16:24:43. Registered revision `:8`.
- Script result: "service NOT stable 900 s after fault run finished" (checked until 16:41:51). At 16:41:54 the task definition was `:8`, but `/` still returned the old version `20261130.161548` and the menu returned 200.
- `:8` tasks (from `describe-tasks`):
  - created 16:24:59, stopped 16:31:11: `EssentialContainerExited`, exit 1, `startedAt` empty
  - created 16:31:20, stopped 16:37:45: `EssentialContainerExited`, exit 1, `startedAt` empty
  - created 16:37:55, stopped 16:43:35: `EssentialContainerExited`, exit 1, `startedAt` empty
  - created 16:43:45, stopped 16:44:54: `ServiceSchedulerInitiated`, no exit code. ECS logged "stopped 1 pending tasks" at 16:44:04, after the reset deployment began.
- ECS events for the first two tasks: started, then "registered 1 targets" about 30 s later, then "deregistered 1 targets" twice plus "begun draining" on taskSet `ecs-svc/7591932758984056878` about 38 s after that. For the third task (started 16:37:55): no "registered" event, and "deregistered/draining" at 16:43:14.
- Gaps between task launches: about 5 min each (no events from 16:26:07 to 16:31:20, or from 16:32:28 to 16:37:55).
- **No circuit-breaker, deployment-failed, or rollback events** between 16:22:35 and the reset. The breaker didn't act after three failed tasks, and ECS launched a fourth `:8` task.
- Not recorded: the crash deployment's own `failedTasks` count. The `deployments` snapshot was taken after the reset had replaced that deployment.
- Reset: `Deploy new container` 16:43:49. Revision `:9`, version `20261130.164228`, first seen 16:44:53. Old and new versions alternated until 16:45:45. ECS "deployment completed" 16:46:37, script confirmed live and stable 16:46:56.
- Probe: 626 samples (16:22:39–16:47:03), all `200 200`, 0 error seconds. The crash build's version never appeared on `/`.

**E1 `broken`** ([fault run 46465887794](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46465887794), [reset run 46466778976](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46466778976)): files `E1-broken-*`
- Workflow: success. Dispatched 16:47:21, completed 16:49:20. `Deploy new container` step 16:49:06–16:49:07. Registered revision `:10`.
- ECS: task started 16:49:19, target registered 16:49:39, old task stopped 16:50:29, draining 16:50:39, deployment completed 16:51:40, steady state. No circuit-breaker or rollback events. At 16:51:56: version `20261130.164744`, menu 500.
- Probe: the broken version first appeared on `/` at 16:49:43. First error 16:49:48. Old and broken versions alternated until 16:50:41.
- Reset: `Deploy new container` 16:53:50. Revision `:11`, version `20261130.165227`, first seen 16:54:28. Broken and reset versions alternated until 16:55:27. Last error 16:55:18. ECS "deployment completed" 16:56:24, script confirmed live and stable 16:56:44.
- Probe totals: 241 samples (16:47:14–16:56:51). 123 samples `200 500`, 118 `200 200`. Error seconds 284 (`/` 0, menu 284). `/` never failed.

**Cleanup state** (checked after E1): task definition `:11`, version `20261130.165227` (`fault=none`), one `COMPLETED` deployment, 0 failed tasks. Circuit breaker still `enable=true, rollback=true`, and left on after the experiments (it was off before them). No probe processes running. The full stopped-task list is in `stopped-tasks-final.txt`.

### Results matrix

| Exp | Fault | Workflow result | Caught by | Time to detect | Time to recover | Error seconds | Run |
|---|---|---|---|---|---|---|---|
| E0 | none | success | n/a (control) | n/a | n/a | 0 | [46454416575](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46454416575) |
| E0 | crash | success | not caught (rollout never completed; old task kept serving) | n/a | n/a (0 errors); manual reset deploy 16:06:36, stable 16:09:55 | 0 | [46455451361](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46455451361) |
| E0 | broken | success | not caught | n/a | 5 min 37 s (16:13:05 → 16:18:42, via manual reset) | 277 (menu) | [46458745182](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46458745182) |
| E1 | crash | success | not caught (no breaker or rollback event; 3 tasks exited 1, a 4th launched) | n/a (nothing within 19 min: 16:24:42 → reset 16:43:49) | n/a (0 errors); manual reset deploy 16:43:49, stable 16:46:56 | 0 | [46461177729](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46461177729) |
| E1 | broken | success | not caught | n/a | 5 min 30 s (16:49:48 → 16:55:18, via manual reset) | 284 (menu) | [46465887794](https://github.com/N3ptune/jwt-pizza-service/actions/runs/46465887794) |

### What I learned

Directly from the results, the first thing to note is that green is not necessarily healthy. Every fault run in this experiment finished green in GitHub Actions, including the ones that served 500s for almost five minutes, because the deploy step only asked ECS to start the deployment and never checked the result. Directly related to that, a health check only tests exactly what it gets pointed at. During the broken runs, /api/docs kept passing while every /api/order request failed, so ECS treated the broken version as healthy. Turning on the circuit breaker made no difference there: 277 error seconds without it, 284 with it.

The crash runs had two separate results. The part that worked was the rolling deploy. ECS never removes the old task until a new one is healthy, so in both E0 and E1 users never saw the crashed version and there were zero errors. The part that didn't work was the circuit breaker. In E1, three crashed tasks should have tripped it and triggered a rollback, but ECS launched a fourth task instead and never rolled back. The service stayed stuck on the crashing version for 19 minutes until I reset it by hand. If the old task had died during that time, the result would have been an outage. I still don't know why it didn't trip, since AWS's docs say three failed tasks should be enough. It also turned out that each crash took about six minutes to register, because of the load balancer's 300 second deregistration delay, so even a working breaker would have been slow here.

This is primarily an excellent example of things looking right but functioning wrong. A large topic of debate and discussion in the current climate is using AI to generate code autonomously, and this is one of the primary concerns. While tools and functions are able to be built that seem to work, under the hood silent but deadly killers can lurk to take down your production. The circuit breaker was enabled and configured correctly, and I only found out it didn't act by deliberately breaking a deploy. This was the one safety layer I had time to test. The next one I'd add is a post-deploy smoke test or a CloudWatch alarm on 5xx errors, since that's what it would take to catch the broken endpoint.

### Resources

- [Announcing Amazon ECS deployment circuit breaker (AWS Containers blog)](https://aws.amazon.com/blogs/containers/announcing-amazon-ecs-deployment-circuit-breaker)
- [How the Amazon ECS deployment circuit breaker detects failures (AWS docs)](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/deployment-circuit-breaker.html)
- [Amazon ECS now supports configurable deployment circuit breaker settings (July 2026)](https://aws.amazon.com/about-aws/whats-new/2026/07/amazon-ecs-circuit-breaker-settings/)
- [Amazon ECS introduces 1-click rollbacks for service deployments (May 2025)](https://aws.amazon.com/about-aws/whats-new/2025/05/amazon-ecs-1-click-rollbacks-service-deployments)
- [Amazon ECS enables built-in blue/green deployments (July 2025)](https://aws.amazon.com/about-aws/whats-new/2025/07/amazon-ecs-built-in-blue-green-deployments/)
- [Amazon ECS now supports built-in linear and canary deployments (October 2025)](https://aws.amazon.com/about-aws/whats-new/2025/10/amazon-ecs-built-in-linear-canary-deployments)
- [Amazon ECS blue/green deployments, including lifecycle hooks (AWS docs)](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/deployment-type-blue-green.html)
