# Enterprise Bot DevOps assignment

I ran `./setup.sh` twice on kind. Both `/` and `/healthz` returned HTTP 200 through Ingress. The second run exited with code 0 and both Helm releases reached revision 2.

**Debug lab status — 9 of 11 checks passed.** The reporter returned HTTP 503 on both `/healthz` and `/report`. An independent client in the same namespace used the reporter ServiceAccount and parsed eight Pods. The reporter’s JSON parsing error remains open. See the [lab investigation](lab/FINDINGS.md) and the [Gateway API migration plan](ANSWERS.md).

## Run the demo

I used Ubuntu on WSL 2 with Docker Desktop. You need Bash, Docker running Linux containers, kind, kubectl, Helm, curl and access to the image and chart registries. A new cluster needs port 80 free on 127.0.0.1.

Run from the repository root. The second run checks that setup can reuse its resources.

```bash
./setup.sh
./setup.sh
kubectl --context kind-demo -n demo get deployment,pods,service,ingress
helm list --kube-context kind-demo -n demo
```

The script creates or reuses the `demo` cluster, installs ingress-nginx, builds `enterprise-demo:1.0.0` and loads it into kind. It installs or upgrades the `demo` release with the chart defaults. The Deployment should have two ready replicas.

## Verify requests

Set the Host header to match the Ingress without editing the hosts file.

```bash
base=http://127.0.0.1
curl -i -H 'Host: demo.local' "$base/"
echo
curl -i -H 'Host: demo.local' "$base/healthz"
echo
```

Both endpoints should return HTTP 200. The root response contains `app` set to `enterprise-demo`, `version` set to `1.0.0` and the name of the serving Pod. The health response contains `"status": "ok"`.

If a reused cluster lacks the host port mapping, leave this running in another terminal.

```bash
kubectl --context kind-demo -n ingress-nginx port-forward svc/ingress-nginx-controller 18080:80
```

Use `base=http://127.0.0.1:18080` in the original shell for the curl checks, including the configuration test below.

## Check chart overrides and live configuration

```bash
helm lint ./chart --strict
helm template demo ./chart -n demo \
  --set replicaCount=3 --set config.appName=enterprise-testing \
  --set-string config.version=2.0.0 \
  | grep -E 'replicas:|APP_NAME:|VERSION:|image:|host:'
```

Rendering should show three replicas, the test name and version, and the original image tag. Rendering leaves the running cluster unchanged.

The app reads `APP_NAME` and `VERSION` from the environment. Kubernetes sets them at startup from the ConfigMap. To pick up later patches without restarts, the app also reads the mounted ConfigMap files on each request. The two Pods can briefly disagree while kubelet updates the files.

Start with the default values, then run this in the same shell as the curl checks.

```bash
kubectl --context kind-demo -n demo patch configmap demo-config --type merge \
  -p '{"data":{"APP_NAME":"enterprise-live-test","VERSION":"3.0.0"}}'
curl -fsS -H 'Host: demo.local' "$base/"
echo
```

Repeat the curl until you see `enterprise-live-test` and `3.0.0`. Compare the returned Pod names and check the restart counts. Restore the defaults after the test and allow time for propagation.

```bash
kubectl --context kind-demo -n demo get pods
kubectl --context kind-demo -n demo patch configmap demo-config --type merge \
  -p '{"data":{"APP_NAME":"enterprise-demo","VERSION":"1.0.0"}}'
curl -fsS -H 'Host: demo.local' "$base/"
echo
```

## Reproduce the debug lab

Run this separately from the repository root. The supplied script uses the current kubectl context.

```bash
kubectl config use-context kind-demo
cd lab
helm lint ./broken-chart --strict
./scenario.sh up
kubectl -n debug-lab get limitrange,deploy,job,pods
./scenario.sh verify
```

On my first install, creating the LimitRange failed because the namespace did not yet exist. If `debug-lab-guardrails` is missing, run `./scenario.sh up` again after namespace creation. Allow the Pods to start before repeating verification. The verifier exits with the number of failed checks.

## Resource choices

Each demo replica requests 50m CPU and 64 MiB of memory. The handlers return small JSON responses and keep no application data in memory between requests. With two replicas, the scheduler accounts for 100m and 128 MiB in total. A 200m CPU limit allows short bursts up to four times the request. The 128 MiB memory limit leaves space for the interpreter and concurrent request threads.

These are starting estimates. I skipped sustained load testing, so high concurrency could cause CPU throttling or an out-of-memory restart. I would measure p95 latency, throttling, peak resident memory and restarts under representative traffic before tuning the limits and autoscaling.

## Scope and production changes

- I kept the required ingress-nginx controller and plain HTTP in the local lab. The controller is retired and HTTP leaves traffic unencrypted. For production I would use a supported Gateway controller, automated certificate renewal and TLS.
- A single kind node lets me test routing and rollouts. Both replicas share a failure domain. I would spread replicas across nodes and zones, test node drains and set a disruption budget.
- I used Python's standard HTTP server for this small demo. I would use a production server with bounded concurrency, timeouts, graceful shutdown and request metrics.
- I skipped the optional CI scan. Vulnerable image layers or chart regressions could reach deployment. I would lint and render charts, scan images, test a clean install twice and deploy immutable image digests. Rebuilding the same tag alone can leave existing Pods on old code.

## How I used AI

I used ChatGPT to draft the Python service, Dockerfile, Helm templates, setup script and documentation. It suggested chart changes based on my events and logs and wrote the reporter diagnostic scripts. I ran the commands on my local cluster and checked the changes against the supplied verifier. I corrected the lab's shared port after the startup logs showed 8081. ChatGPT suggested the seven-Pod list might be too large. I reproduced the same error with a single Pod and left the cause open.
