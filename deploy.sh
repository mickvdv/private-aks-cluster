#!/bin/bash
set -e
set -x

export RESOURCE_GROUP="aks-cluster"
export LOCATION="swedencentral"
export CLUSTER="aks-cluster"
export VMNAME="${CLUSTER}-jumpvm"
export VM_USER="azureuser"
export LOCAL_PORT=6443

az group create --name $RESOURCE_GROUP --location $LOCATION 

az deployment group create -g $RESOURCE_GROUP \
  --template-file ./main.bicep --debug   \
  --parameters vmAdminSshKey="$(cat ~/.ssh/id_ed25519.pub)" vmAdminUsername=$VM_USER vmName=$VMNAME

# az aks update -g $RESOURCE_GROUP -n $CLUSTER --enable-gateway-api 

# az aks update -g $RESOURCE_GROUP -n $CLUSTER --enable-static-egress-gateway

# az aks nodepool add --cluster-name $CLUSTER \
#   --name gateway1 \
#   --resource-group $RESOURCE_GROUP \
#   --mode gateway \
#   --node-count 2 \
#   --vm-size Standard_B2s \
#   --gateway-prefix-size 31

export VM_IP=$(az vm list-ip-addresses \
  --resource-group $RESOURCE_GROUP \
  --name $VMNAME \
  --query "[].virtualMachine.network.publicIpAddresses[0].ipAddress" \
  -o tsv)

export REMOTE_AKS_INTERNAL_IP="$(az network lb show --name kube-apiserver \
  --resource-group ${RESOURCE_GROUP}-nodes \
  --query "frontendIPConfigurations[0].privateIPAddress" -o tsv)"

KUBECONFIG_PATH="~/.kube/config"

echo "Starting SSH tunnel to $REMOTE_AKS_INTERNAL_IP via $VM_IP..."
echo "Using local port $LOCAL_PORT"

# Create SSH tunnel
ssh -f -o StrictHostKeyChecking=no -L ${LOCAL_PORT}:${REMOTE_AKS_INTERNAL_IP}:443 ${VM_USER}@${VM_IP} -N &
sleep 5 # Wait for tunnel to establish

echo "Fetching AKS credentials..."

az aks get-credentials --resource-group $RESOURCE_GROUP --name $CLUSTER --overwrite-existing

yq eval -i  "
  (.clusters[] | select(.name == \"${CLUSTER}\") | .cluster.server) = \"https://127.0.0.1:${LOCAL_PORT}\"
" ~/.kube/config

yq eval -i '
  (.clusters[] | select(.name == "'"$CLUSTER"'") | .cluster) |= 
    (del(.["certificate-authority-data"]) | del(.["certificate-authority"]) | . + {"insecure-skip-tls-verify": true})
' ~/.kube/config

echo "Using kubectl context $CLUSTER"

kubectl config use-context $CLUSTER
kubectl get nodes

echo "Deployment completed successfully."
