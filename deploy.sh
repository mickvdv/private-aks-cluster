#!/bin/bash
set -e
set -x

export RESOURCE_GROUP="aks-cluster-2"
export LOCATION="germanywestcentral"
export CLUSTER="aks-cluster"
export VMNAME="${CLUSTER}-jumpvm"
export VM_USER="azureuser"
export LOCAL_PORT=6443

az group create --name $RESOURCE_GROUP --location $LOCATION

az deployment group create -g $RESOURCE_GROUP \
  --template-file ./main.bicep --debug   \
  --parameters vmAdminSshKey="$(cat ~/.ssh/id_ed25519.pub)" vmAdminUsername=$VM_USER vmName=$VMNAME

az aks update \
    --resource-group $RESOURCE_GROUP \
    --name $CLUSTER \
    --enable-oidc-issuer \
    --enable-workload-identity \
    --enable-gateway-api \
    --enable-application-load-balancer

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

helm upgrade --install --wait \
  cert-manager oci://quay.io/jetstack/charts/cert-manager \
  --version v1.19.1 \
  --namespace cert-manager \
  --create-namespace \
  --set crds.enabled=true \
  --set config.enableGatewayAPI=true \
  --timeout 180s

kubectl apply -f cert-manager/cluster-issuer.yaml

echo "Installed cert-manager and ClusterIssuer."

kubectl apply -f ingress/deployment.yaml

kubectl apply -f ~/code/private/secrets/deploy-external-dns.yaml

# kubectl annotate svc platform-gateway-istio -n platform-gateway external-dns.alpha.kubernetes.io/hostname="*.aks-gateway.mickvdv.nl" --overwrite

# Configure AGC

ALB_SUBNET_ID=$(az network vnet subnet show --name 'alb-subnet' \
   --resource-group $RESOURCE_GROUP \
   --vnet-name $CLUSTER-vnet --query '[id]' --output tsv)

export IDENTITY_RESOURCE_NAME='azure-alb-identity'

MC_RESOURCE_GROUP=$(az aks show --name $CLUSTER --resource-group $RESOURCE_GROUP \
   --query "nodeResourceGroup" -otsv | tr -d '\r')

mcResourceGroupId=$(az group show --name $MC_RESOURCE_GROUP --query id -otsv)
principalId=$(az identity show -g $RESOURCE_GROUP -n $IDENTITY_RESOURCE_NAME --query principalId -otsv)

# Delegate AppGw for Containers Configuration Manager role to AKS Managed Cluster RG
az role assignment create --assignee-object-id $principalId \
  --assignee-principal-type ServicePrincipal \
  --scope $mcResourceGroupId --role "fbc52c3f-28ad-4303-a892-8a056630b8f1"

# Delegate Network Contributor permission for join to association subnet
az role assignment create --assignee-object-id $principalId \
  --assignee-principal-type ServicePrincipal \
  --scope $ALB_SUBNET_ID --role "4d97b98b-1d4f-4787-a291-c67834d212e7"

# Configure the ApplicationLoadBalancer
kubectl apply -f - <<EOF
apiVersion: v1
kind: Namespace
metadata:
  name: alb-test-infra
---
apiVersion: alb.networking.azure.io/v1
kind: ApplicationLoadBalancer
metadata:
  name: alb-test
  namespace: alb-test-infra
spec:
  associations:
  - $ALB_SUBNET_ID
EOF

echo "Status of the ALB"
kubectl get applicationloadbalancer alb-test -n alb-test-infra -o yaml -w
