#!/bin/bash
set -e

export RESOURCE_GROUP="aks-cluster-2"
export LOCATION="swedencentral"
export CLUSTER="aks-cluster"
export VMNAME="${CLUSTER}-jumpvm"
export VM_USER="azureuser"
export LOCAL_PORT=6443

export VM_IP=$(az vm list-ip-addresses \
  --resource-group $RESOURCE_GROUP \
  --name $VMNAME \
  --query "[].virtualMachine.network.publicIpAddresses[0].ipAddress" \
  -o tsv)

export REMOTE_AKS_FQDN=$(az aks show \
  --resource-group $RESOURCE_GROUP \
  --name $CLUSTER \
  --query "privateFqdn" \
  -o tsv)  # e.g. aks-cluster-xxxx-priv.hcp.westeurope.azmk8s.io

KUBECONFIG_PATH="~/.kube/config"

echo "Starting SSH tunnel to $REMOTE_AKS_FQDN via $VM_IP..."
echo "Using local port $LOCAL_PORT"

# Create SSH tunnel
ssh -f -o StrictHostKeyChecking=no -L ${LOCAL_PORT}:${REMOTE_AKS_FQDN}:443 ${VM_USER}@${VM_IP} -N &
sleep 5 # Wait for tunnel to establish

az aks get-credentials --resource-group $RESOURCE_GROUP --name $CLUSTER --overwrite-existing

yq eval -i  "
  (.clusters[] | select(.name == \"${CLUSTER}\") | .cluster.server) = \"https://127.0.0.1:${LOCAL_PORT}\"
" ~/.kube/config

yq eval -i '
  (.clusters[] | select(.name == "'"$CLUSTER"'") | .cluster) |= 
    (del(.["certificate-authority-data"]) | del(.["certificate-authority"]) | . + {"insecure-skip-tls-verify": true})
' ~/.kube/config

kubectl config use-context $CLUSTER
kubectl get nodes
