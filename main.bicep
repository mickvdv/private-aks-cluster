@description('The location of the Managed Cluster resource.')
param location string = resourceGroup().location

@description('The name of the AKS cluster.')
param clusterName string = 'aks-cluster'

@description('DNS prefix for the cluster')
param dnsPrefix string = '${clusterName}-dns'

@description('The VM size for the AKS cluster nodes.')
param vmSize string = 'Standard_B4ps_v2'

@description('The number of nodes in the default node pool.')
param nodeCount int = 1

@description('The Kubernetes version for the AKS cluster.')
param kubernetesVersion string = '1.34.0'

@description('Address space for the VNet')
param vnetAddressPrefix string = '10.1.0.0/16'

@description('Node subnet prefix')
param aksNodeSubnetPrefix string = '10.1.1.0/24'

@description('AKS management subnet prefix')
param aksManagementSubnetPrefix string = '10.1.2.0/24'

@description('Jumpbox subnet prefix')
param vmSubnetPrefix string = '10.1.3.0/24'

// @description('Egress subnet prefix')
// param egressSubnetPrefix string = '10.1.4.0/24'

@description('Linux VM admin username')
param vmAdminUsername string = 'azureuser'

@description('Linux VM name')
param vmName string = '${clusterName}-jumpvm'

@description('SSH public key for the Linux VM (ssh-rsa ... )')
param vmAdminSshKey string

@description('Linux VM size')
param vmSizePublic string = 'Standard_B1ls'

// Resource names
var vnetName = '${clusterName}-vnet'
var aksNodesSubnetName = 'aks-nodes-subnet'
var vmSubnetName = 'vm-subnet'
// var egressSubnetName = 'egress-subnet'
var aksManagementSubnetName = 'aks-mgmt-subnet'
var vmNicName = '${vmName}-nic'
var vmPipName = '${vmName}-pip'
var vmNsgName = '${vmName}-nsg'

// Create a VNet with two subnets: one for AKS, one for a public-accessible VM
resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: vnetName
  location: location
  properties: {
    addressSpace: {
      addressPrefixes: [vnetAddressPrefix]
    }
    subnets: [
      {
        name: aksNodesSubnetName
        properties: {
          addressPrefix: aksNodeSubnetPrefix
        }
      }
      {
        name: aksManagementSubnetName
        properties: {
          addressPrefix: aksManagementSubnetPrefix
          delegations: [
            {
              name: 'aksMgmtDelegation'
              properties: {
                serviceName: 'Microsoft.ContainerService/managedClusters'
              }
            }
          ]
        }
      }
      {
        name: vmSubnetName
        properties: {
          addressPrefix: vmSubnetPrefix
        }
      }
      // {
      //   name: egressSubnetName
      //   properties: {
      //     addressPrefix: egressSubnetPrefix
      //   }
      // }
    ]
  }
}

// Network security group for the public VM to allow SSH from internet
resource vmNsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: vmNsgName
  location: location
  properties: {
    securityRules: [
      {
        name: 'AllowSSHFromInternet'
        properties: {
          priority: 1000
          protocol: 'Tcp'
          access: 'Allow'
          direction: 'Inbound'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '22'
        }
      }
      {
        name: 'AllowInternetOutbound'
        properties: {
          priority: 1001
          protocol: '*'
          access: 'Allow'
          direction: 'Outbound'
          sourceAddressPrefix: '*'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

// // Associate NSG to VM subnet
// resource vmSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' existing = {
//   parent: vnet
//   name: vmSubnetName
// }

// resource vmSubnetNsgAssoc 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = if(false) {}
// // Note: Bicep doesn't have a separate "association" resource; instead set networkSecurityGroup on the subnet itself when creating.
// // To keep it simple and compatible we will patch the subnet with the NSG by referencing the subnet resource below.

// Update the vm subnet to attach NSG (we re-declare the subnet with NSG property)
resource vmSubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' = {
  parent: vnet
  name: vmSubnetName
  properties: {
    addressPrefix: vmSubnetPrefix
    networkSecurityGroup: {
      id: vmNsg.id
    }
  }
  // dependsOn: [vmNsg]
}

// Public IP for the VM
resource vmPip 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: vmPipName
  location: location
  sku: {
    name: 'Basic'
  }
  properties: {
    publicIPAllocationMethod: 'Dynamic'
  }
}

// NIC for VM
resource vmNic 'Microsoft.Network/networkInterfaces@2024-05-01' = {
  name: vmNicName
  location: location
  properties: {
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          subnet: {
            id: vmSubnet.id // vm subnet - index 1 as declared above
          }
          privateIPAllocationMethod: 'Dynamic'
          publicIPAddress: {
            id: vmPip.id
          }
        }
      }
    ]
    networkSecurityGroup: {
      id: vmNsg.id
    }
  }
}

// Public Linux VM in the vm-subnet
resource virtualMachine 'Microsoft.Compute/virtualMachines@2025-04-01' = {
  name: vmName
  location: location
  properties: {
    hardwareProfile: {
      vmSize: vmSizePublic
    }
    osProfile: {
      computerName: vmName
      adminUsername: vmAdminUsername
      linuxConfiguration: {
        disablePasswordAuthentication: true
        ssh: {
          publicKeys: [
            {
              path: '/home/${vmAdminUsername}/.ssh/authorized_keys'
              keyData: vmAdminSshKey
            }
          ]
        }
      }
    }
    storageProfile: {
      imageReference: {
        publisher: 'Canonical'
        offer: '0001-com-ubuntu-server-jammy'
        sku: '22_04-lts'
        version: 'latest'
      }
      osDisk: {
        createOption: 'FromImage'
        managedDisk: {
          storageAccountType: 'Standard_LRS'
        }
      }
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: vmNic.id
          properties: {
            primary: true
          }
        }
      ]
    }
  }
}

// Create User Assigned Managed Identity for AKS
resource aksIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: '${clusterName}-uami'
  location: location
}

// Give it permissions on the VNet (covers all subnets)
resource vnetRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(vnet.id, 'NetworkContributorRole')
  scope: vnet
  properties: {
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      '4d97b98b-1d4f-4787-a291-c67834d212e7'
    ) // Network Contributor
    principalId: aksIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

// AKS cluster using the existing vnet & aks subnet and configured as a private cluster
resource aksCluster 'Microsoft.ContainerService/managedClusters@2025-10-02-preview' = {
  name: clusterName
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${aksIdentity.id}': {}
    }
  }
  sku: {
    name: 'Base'
    tier: 'Free'
  }
  properties: {
    kubernetesVersion: kubernetesVersion
    dnsPrefix: dnsPrefix
    nodeResourceGroup: '${resourceGroup().name}-nodes'

    // Make the API server private
    apiServerAccessProfile: {
      enablePrivateCluster: true
      enableVnetIntegration: true
      subnetId: resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, aksManagementSubnetName)
    }

    // Enable application routing add on
    ingressProfile: {
      webAppRouting: { enabled: true }
      gatewayAPI: {
        installation: 'Standard'
        // mode: 'External'
      }
    }

    // Enable Istio service mesh
    serviceMeshProfile: {
      mode: 'Istio'
      istio: {
        // components: {
        //   ingressGateways: [{
        //     enabled: true
        //     mode: 'External'
        //   }]https://instances.vantage.sh/azure?id=ea4e068de3a0516f70a955f5e62c947ff041fbd3
        // }
      }
    }

    networkProfile: {
      networkPlugin: 'azure'
      networkPluginMode: 'overlay'
      // networkDataplane: 'cilium'
      // networkPolicy: 'cilium'

      serviceCidr: '10.128.0.0/16'
      dnsServiceIP: '10.128.0.10'
      podCidr: '10.129.0.0/16'
      // staticEgressGatewayProfile: {
      //   enabled: true
      // }
    }

    agentPoolProfiles: [
      {
        name: 'smallpool'
        osType: 'Linux'
        osSKU: 'AzureLinux'
        mode: 'System'
        orchestratorVersion: kubernetesVersion
        type: 'VirtualMachineScaleSets'
        vnetSubnetID: resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, aksNodesSubnetName)
        count: nodeCount
        vmSize: vmSize
        enableAutoScaling: false
        enableEncryptionAtHost: true
      }
      // {
      //   name: 'gateway1'
      //   osType: 'Linux'
      //   osSKU: 'AzureLinux'
      //   mode: 'Gateway'
      //   orchestratorVersion: kubernetesVersion
      //   type: 'VirtualMachineScaleSets'
      //   vnetSubnetID: resourceId('Microsoft.Network/virtualNetworks/subnets', vnet.name, egressSubnetName)
      //   count: 2
      //   vmSize: 'Standard_B2s'
      //   gatewayProfile: { publicIPPrefixSize: 31 }
      //   enableAutoScaling: false
      //   enableEncryptionAtHost: true
      // }
    ]
    storageProfile: {
      blobCSIDriver: { enabled: false }
      diskCSIDriver: { enabled: true }
      fileCSIDriver: { enabled: false }
    }
  }
}
