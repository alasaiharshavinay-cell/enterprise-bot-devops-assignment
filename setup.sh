#!/usr/bin/env bash
# Set up the local Enterprise Bot demo. Run from any working directory.
set -euo pipefail
cd "$(dirname "$0")"

for tool in docker kind kubectl helm; do
  command -v "$tool" >/dev/null || { echo "Missing command: $tool" >&2; exit 1; }
done
docker info >/dev/null
export KIND_EXPERIMENTAL_PROVIDER=docker

# Use the last Kubernetes minor supported by this lab's ingress-nginx release.
node_image='kindest/node:v1.35.8@sha256:07b2536e30b803ed61d1677a79df6115f798ce64c80f9e22f6ed45afd09323c0'
clusters=$(kind get clusters)
if grep -Fxq demo <<< "$clusters"; then
  echo "Reusing kind cluster demo"
  kind export kubeconfig --name demo
else
  echo "Creating kind cluster demo"
  # Map only localhost. The node port below matches the controller Service.
  kind create cluster --name demo --image "$node_image" --wait 180s --config=- <<'YAML'
kind: Cluster
apiVersion: kind.x-k8s.io/v1alpha4
nodes:
  - role: control-plane
    extraPortMappings:
      - containerPort: 30080
        hostPort: 80
        listenAddress: "127.0.0.1"
        protocol: TCP
YAML
fi

# Keep all operations on the local demo context, even if another cluster exists.
kubectl --context kind-demo wait --for=condition=Ready nodes --all --timeout=180s

echo "Installing or upgrading ingress-nginx"
helm upgrade --install ingress-nginx ingress-nginx \
  --repo https://kubernetes.github.io/ingress-nginx --version 4.15.1 \
  --kube-context kind-demo --namespace ingress-nginx --create-namespace \
  --set controller.service.type=NodePort \
  --set controller.service.nodePorts.http=30080 \
  --set controller.service.enableHttps=false \
  --wait --timeout 5m

echo "Building the service and loading it into kind"
docker build -t enterprise-demo:1.0.0 ./service
kind load docker-image enterprise-demo:1.0.0 --name demo

echo "Installing or upgrading the demo chart"
helm upgrade --install demo ./chart \
  --kube-context kind-demo --namespace demo --create-namespace --reset-values
kubectl --context kind-demo -n demo rollout status deployment/demo --timeout=180s

echo "The demo deployment is ready. Check the Ingress with:"
echo "  curl -fsS -H 'Host: demo.local' http://127.0.0.1/"
echo "If an existing cluster lacks a host port mapping, use a separate terminal:"
echo "  kubectl --context kind-demo -n ingress-nginx port-forward svc/ingress-nginx-controller 18080:80"
echo "  curl -fsS -H 'Host: demo.local' http://127.0.0.1:18080/"
