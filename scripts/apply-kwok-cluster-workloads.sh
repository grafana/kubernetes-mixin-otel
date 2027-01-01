#!/bin/bash
# Create Deployment, DaemonSet, Job, StatefulSet, standalone ReplicaSet, and CronJob
# in the Kwok cluster so k8s_cluster and k8sattributes emit metrics and owner labels
# for all six workload kinds.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLUSTER_NAME="${CLUSTER_NAME:-queries-testing}"
CONTEXT="kwok-${CLUSTER_NAME}"
MANIFEST="${SCRIPT_DIR}/kwok-config/kwok-cluster-workloads.yaml"

echo "[kwok] Applying cluster workloads (Deployment, DaemonSet, Job, StatefulSet, ReplicaSet, CronJob)..."
kubectl --context "${CONTEXT}" apply -f "${MANIFEST}"
