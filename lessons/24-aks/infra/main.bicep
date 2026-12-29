// A small AKS cluster for the booking service, with a registry and an identity for the app.
// Check it without an Azure account:   az bicep build --file main.bicep --stdout
targetScope = 'resourceGroup'

@description('Azure region for everything in this file.')
param location string = resourceGroup().location

@description('Object ID of the Entra ID group whose members administer the cluster.')
param adminGroupObjectId string

@description('Minor version. List what your region offers with: az aks get-versions --location <region>')
param kubernetesVersion string = '1.37'

@description('Free has no uptime guarantee. Use Standard for production.')
@allowed(['Free', 'Standard'])
param tier string = 'Free'

@description('A system pool needs at least 4 vCPUs per node, so this is not the cheapest size.')
param nodeSize string = 'Standard_D4s_v5'

var name = 'ferry-${uniqueString(resourceGroup().id)}'

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' = {
  name: replace(name, '-', '')
  location: location
  sku: { name: 'Basic' }
  properties: { adminUserEnabled: false }
}

resource cluster 'Microsoft.ContainerService/managedClusters@2026-09-01' = {
  name: name
  location: location
  sku: { name: 'Base', tier: tier }
  identity: { type: 'SystemAssigned' }
  properties: {
    kubernetesVersion: kubernetesVersion
    dnsPrefix: name

    // People sign in with Entra ID, and Azure role assignments decide what they may do.
    disableLocalAccounts: true
    aadProfile: {
      managed: true
      enableAzureRBAC: true
      adminGroupObjectIDs: [adminGroupObjectId]
    }

    // Pods can prove who they are to Azure without a stored password.
    oidcIssuerProfile: { enabled: true }
    securityProfile: { workloadIdentity: { enabled: true } }

    // Pod addresses come from a separate range. Cilium also enforces NetworkPolicy.
    networkProfile: {
      networkPlugin: 'azure'
      networkPluginMode: 'overlay'
      networkDataplane: 'cilium'
      networkPolicy: 'cilium'
      podCidr: '10.244.0.0/16'
      serviceCidr: '10.0.0.0/16'
      dnsServiceIP: '10.0.0.10'
    }

    // Patch releases and node images arrive on their own. Minor versions stay your decision.
    autoUpgradeProfile: {
      upgradeChannel: 'patch'
      nodeOSUpgradeChannel: 'NodeImage'
    }

    agentPoolProfiles: [
      {
        name: 'system'
        mode: 'System'
        count: 2 // the documented minimum, use 3 across zones for production
        vmSize: nodeSize
        osType: 'Linux'
        nodeTaints: ['CriticalAddonsOnly=true:NoSchedule'] // keeps your apps off this pool
      }
      {
        name: 'apps'
        mode: 'User'
        vmSize: nodeSize
        osType: 'Linux'
        enableAutoScaling: true
        count: 1
        minCount: 1
        maxCount: 3
      }
    ]
  }
}

// The nodes may pull images from the registry.
resource pull 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: registry
  name: guid(registry.id, cluster.id, 'AcrPull')
  properties: {
    roleDefinitionId: subscriptionResourceId(
      'Microsoft.Authorization/roleDefinitions',
      '7f951dda-4ed3-4680-a7ca-43fe172d538d' // AcrPull
    )
    principalId: cluster.properties.identityProfile.kubeletidentity.objectId
    principalType: 'ServicePrincipal'
  }
}

// The app's own identity. Only the ServiceAccount "booking" in the namespace "ferry" can use it.
resource appIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: '${name}-booking'
  location: location

  resource trust 'federatedIdentityCredentials' = {
    name: 'aks'
    properties: {
      issuer: cluster.properties.oidcIssuerProfile.issuerURL
      subject: 'system:serviceaccount:ferry:booking'
      audiences: ['api://AzureADTokenExchange']
    }
  }
}

output clusterName string = cluster.name
output registryLoginServer string = registry.properties.loginServer
output appIdentityClientId string = appIdentity.properties.clientId
