# Deploy a Private AKS cluster in Azure
Deployment of a private AKS cluster and a small linux vm as jumpbox. 

## Prerequisites

- Linux (WSL)
- Bash
- Azure CLI that is logged in to the subscription you want to deploy in.
- Kubectl, use [az aks install-cli](https://learn.microsoft.com/en-us/cli/azure/aks?view=azure-cli-latest#az-aks-install-cli)
- SSH command line tool
- yq commandline tool, see [GitHub](https://github.com/mikefarah/yq)


## Deploy
Deploy using
```
bash deploy.sh
```

## Connect
Reconnect using
```
bash reconnect.sh
```

## Teardown
Teardown using
```
az group delete -n aks-cluster
```