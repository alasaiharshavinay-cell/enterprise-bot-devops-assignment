# Findings — Part 4 debug lab

**9 of 11 checks passed on Kubernetes v1.35.8 in kind.** The migration completed and four Deployments became ready. The reporter still returned HTTP 503 after the permission check passed. I kept its readiness probe and the supplied image in place.

The first full verification had one passing check. I used the install errors, events, logs and live Service configuration to trace the failures below. The excerpts come from my local cluster.

## Defect 1 — The migration Job was rejected

**Symptom**

`./scenario.sh up` and `kubectl get jobs -n debug-lab` returned these messages.

```text
Error: server-side apply failed for object debug-lab/migrate batch/v1, Kind=Job: Job.batch "migrate" is invalid: spec.template.spec.restartPolicy: Required value: valid values: "OnFailure", "Never"
No resources found in debug-lab namespace.
```

**Cause**

The Job template set `restartPolicy: Always`. The API server rejected the Pod template before a migration container could start.

**Fix**

I changed the policy to `Never` in `broken-chart/templates/migrate-job.yaml`. A failed attempt leaves its own Pod logs, and the Job controller retains the existing retry budget of `backoffLimit: 2`.

**How I found it**

I followed the field path in the Helm error, checked whether the Job existed, and inspected the template. After the policy and numeric user changes, `kubectl get all -n debug-lab` showed a completed Job.

```text
job.batch/migrate   Complete   1/1           6s         68s
```

---

## Defect 2 — The metrics Pod exceeded the namespace CPU ceiling

**Symptom**

`kubectl get events -n debug-lab --sort-by=.metadata.creationTimestamp` showed a failed creation attempt.

```text
3m25s       Warning   FailedCreate        replicaset/metrics-79767b9645    Error creating: pods "metrics-79767b9645-8xdbq" is forbidden: maximum cpu usage per Container is 1, but limit is 4
```

**Cause**

The metrics container requested 2 CPUs and set a limit of 4. The namespace allowed a maximum of 1 CPU per container. The API server refused to create the new Pod.

**Fix**

I set the metrics request to `50m` and the limit to `200m` in `broken-chart/values.yaml`, matching the namespace defaults for this lab. Both settings needed attention because the old request would have exceeded the new limit. I kept the namespace policy intact.

**How I found it**

The first install reported a missing namespace while applying the LimitRange. Re-running the supplied installer created the guardrails. The new metrics ReplicaSet then showed one desired Pod and zero current Pods. I compared its `FailedCreate` events with `kubectl describe limitrange debug-lab-guardrails -n debug-lab` and the metrics section in `broken-chart/values.yaml`.

---

## Defect 3 — The reporter RoleBinding targeted the default account

**Symptom**

The verifier and `kubectl auth can-i list pods -n debug-lab --as=system:serviceaccount:debug-lab:reporter` returned the following.

```text
  FAIL  ServiceAccount debug-lab/reporter cannot list pods
no
```

The subject appeared in the output of `kubectl describe rolebinding reporter-read -n debug-lab`.

```text
  ServiceAccount  default  debug-lab
```

**Cause**

The Role already permitted `get` and `list` on Pods. The binding granted those permissions to `default`, while the reporter Deployment used `reporter`.

**Fix**

I set the subject name in `broken-chart/templates/rbac.yaml` to `{{ .Values.reporter.serviceAccountName }}`, the value used by the Deployment. The Role and its namespace scope stay unchanged.

**How I found it**

I listed the ServiceAccounts, inspected the Role and RoleBinding separately, and tested permission as the reporter. After the fix the permission check passed. The application still failed to read the list, which I investigated separately below.

---

## Defect 4 — The gateway looked up the backend in the wrong namespace

**Symptom**

The gateway Deployment and the two Service lookups showed the mismatch.

```text
      BACKEND_URL:  http://backend.default.svc:8080
backend   ClusterIP   10.96.254.155   <none>        8080/TCP   30m
Error from server (NotFound): services "backend" not found
```

**Cause**

The gateway explicitly selected the `default` namespace. The backend Service existed in `debug-lab`.

**Fix**

I set `BACKEND_URL` to `http://backend:8080` in `broken-chart/values.yaml`. Both workloads run in the same namespace, so the short DNS name follows the release namespace. The URL uses the Service port.

**How I found it**

I read `BACKEND_URL` with `kubectl describe deployment gateway -n debug-lab`, then ran `kubectl get svc backend` first in `debug-lab` and then in `default`. The Service lookup failed only in the namespace specified by the original URL.

---

## Defect 5 — HTTP probes and Services pointed to the wrong container port

**Symptom**

The backend event and the startup line from `kubectl logs backend-b8856f65d-lhw5d -n debug-lab --tail=30` showed different ports.

```text
80s         Warning   Unhealthy           pod/backend-b8856f65d-lhw5d      Readiness probe failed: Get "http://10.244.0.15:8080/healthz": dial tcp 10.244.0.15:8080: connect: connection refused
2026/12/19 06:02:37 eb-debug-app 2.0.0 starting: mode=api pod=backend-b8856f65d-lhw5d listening on :8081 (image default is 8081; set PORT to override)
```

**Cause**

The chart used `common.port: 8080` for readiness probes and Service target ports. The image listened on 8081. Declaring a container port does not change the port the application opens.

**Fix**

I changed `common.port` to `8081` in `broken-chart/values.yaml`. This aligns all five readiness probes, container port declarations and the three Service targets with the listener. Clients continue to use port 8080 for backend and reporter and port 80 for gateway.

**How I found it**

After the containers started, three Pods stayed at `0/1` with connection refusals. I compared the probe URL with the backend, gateway and reporter startup logs. All three logged the same listener, so I followed their shared Helm value.

---

## Defect 6 — The worker could not create its cache

**Symptom**

The Pod listing and `kubectl logs worker-6df5c7c546-xskwq -n debug-lab --previous --tail=30` showed the failure.

```text
pod/worker-6df5c7c546-xskwq     0/1     CrashLoopBackOff             5 (11s ago)   2m57s
2026/12/19 06:13:10 FATAL: worker could not initialise its cache: mkdir /var/cache/app: read-only file system — the process needs a writable directory at /var/cache/app (mount a volume there, or set CACHE_DIR)
```

**Cause**

The worker tried to create a directory on its read-only root filesystem. It exited with code 1 before it could serve health checks.

**Fix**

I mounted an `emptyDir` at `/var/cache/app` in `broken-chart/templates/worker.yaml` and set the Pod's `fsGroup` to `65532` for group access to the volume. The root filesystem remains read-only. The cache is disposable and is lost when the Pod is replaced.

**How I found it**

The restart count was increasing. I read the previous container's logs, then checked the exit code and mount list with `kubectl describe pod worker-6df5c7c546-xskwq -n debug-lab`. Only the service account volume was mounted.

---

## Additional startup issue — Kubernetes could not verify the image user

**Symptom**

The initial backend event showed why the Pod stayed in `CreateContainerConfigError`.

```text
3s          Warning   Failed              pod/backend-95d6f4fdb-grrj7      Error: container has runAsNonRoot and image has non-numeric user (nonroot), cannot verify user is non-root (pod: "backend-95d6f4fdb-grrj7_debug-lab(be114d9d-2414-480f-b5ee-7f228652da60)", container: backend)
```

**Cause**

The image declared the username `nonroot`. With `runAsNonRoot: true` and no explicit numeric UID, kubelet could not verify that the user was non-root.

**Fix**

I specified `runAsUser: 65532` and `runAsGroup: 65532` for the five Deployments and the migration Job. I kept the original image, non-root enforcement, read-only root filesystem and capability restrictions.

**How I found it**

I compared the initial events with `kubectl describe pod backend-95d6f4fdb-grrj7 -n debug-lab`. The image had already been pulled. I searched the six workload templates for the user and group settings. After the change, the replacement backend started, exposing the readiness failure described above.

```text
3m24s       Normal    Started             pod/backend-b8856f65d-lhw5d      Container started
```

---

## Open issue — reporter readiness and pod count

**Symptom**

The latest `./scenario.sh verify` in `debug-lab` showed two remaining failures.

```text
  PASS  migrate Job completed
  PASS  deployment backend: 1/1 ready
  PASS  deployment gateway: 1/1 ready
  PASS  deployment worker: 1/1 ready
  FAIL  deployment reporter: 0/1 ready
  PASS  deployment metrics: 1/1 ready
  PASS  no pods in CrashLoopBackOff
  PASS  ServiceAccount debug-lab/reporter can list pods
  PASS  backend answers on http://backend:8080/healthz
  PASS  gateway /status reports backend=ok
  FAIL  reporter /report does not return a pod count

2 check(s) failing, 9 passing. Keep digging — every failure is a symptom.
```

**How I found it**

I checked the new reporter Pod with `kubectl logs` and `kubectl describe pod`. It used ServiceAccount `reporter`, namespace `debug-lab` and port 8081. The container was running with zero restarts. The probe now reached the process.

```text
2026/12/19 06:36:10 pod list failed: parse pod list: unexpected end of JSON input
2026/12/19 06:36:10 GET /healthz -> 503 (from 10.244.0.1:52466)
```

The reporter EndpointSlice pointed to port 8081. Both the old and new reporter endpoints had `ready: false`, leaving the Service without a ready backend.

I requested the Pod list with kubectl impersonating the reporter and measured the bytes returned.

```bash
kubectl --as=system:serviceaccount:debug-lab:reporter \
  get --raw /api/v1/namespaces/debug-lab/pods | wc -c
```

```text
48230
```

I repeated the request and piped the result to Python's `json.load`. The first lines of output were as follows.

```text
Valid JSON received
Total pods: 7
```

To test whether the failure required a large list, I rendered only the reporter and RBAC templates in a separate temporary namespace. The reporter failed even with a single Pod. The baseline never became ready, so the script skipped the planned annotation test and cleaned up the temporary namespace.

```text
error: timed out waiting for the condition on deployments/reporter
7288
NAME                      READY   STATUS    RESTARTS   AGE
reporter-c4498f48-ct8gb   0/1     Running   0          46s
2026/12/19 06:44:51 pod list failed: parse pod list: unexpected end of JSON input
2026/12/19 06:44:51 GET /healthz -> 503 (from 10.244.0.1:55462)
```

I then used a temporary Pod in `debug-lab` to compare two requests from inside the cluster. I ran the Python client in my local demo image under ServiceAccount `reporter`. It called both endpoints directly on the new reporter Pod at `10.244.0.23:8081`, bypassing the Service. It also used its own mounted token and CA certificate to request `/api/v1/namespaces/debug-lab/pods` from `https://kubernetes.default.svc`. The two requests to the reporter failed. The independent client could read and parse the list.

```text
/healthz 503 {"error":"parse pod list: unexpected end of JSON input","status":"unhealthy"}

/report 503 {"error":"parse pod list: unexpected end of JSON input","status":"unhealthy"}

Kubernetes API 200 bytes 53393
Pods parsed 8
pod "reporter-check-1797663154" deleted from debug-lab namespace
```

The second check ran with one additional Pod, the temporary client itself.

**Cause**

Direct requests confirmed the reporter itself was returning 503. Its log points to a failed JSON parse while listing Pods. This explains both the failed readiness probe and the missing count. The independent client verified that the ServiceAccount could list Pods from the same namespace. The exact request and response inside the supplied reporter remain unknown. A client read limit is one hypothesis, but none of the byte counts above measure what the reporter itself read.

**Fix and next steps**

I corrected the RoleBinding and probe port. I kept the original image, the readiness check and the scoped Role. The parsing failure remains open.

I would share the one-Pod reproduction and the two direct 503 responses with the image owner. I would ask which settings control how reporter mode calls the Kubernetes API and whether a diagnostic build could log the requested path, HTTP status, content encoding and number of bytes read without logging credentials or the response body. I would compare those details with the successful request and rerun `./scenario.sh verify` after a supported fix.
