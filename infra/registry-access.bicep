// Grants identities access to the shared container registry, which lives in joeyy-dev-rg.
// A module, because the prod foundation deploys into joeyy-prod-rg but the registry is in another group.
// Each entry is { key, principalId }. The assignment name is guid(registry, key, role), where key is the identity's
// resource ID: the same names the original dev foundation used, so redeploying dev changes nothing.

param registryName string
@description('Identities that run images: [{ key, principalId }].')
param pull array = []
@description('Identities that build and push images: [{ key, principalId }].')
param push array = []
@description('Object ID of an Entra group that may push images. Empty to skip.')
param pushGroupObjectId string = ''

var acrPull = '7f951dda-4ed3-4680-a7ca-43fe172d538d'
var acrPush = '8311e382-0749-4cb8-b61a-304f252e45ec'

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: registryName
}

resource pullAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for identity in pull: {
  scope: registry
  name: guid(registry.id, identity.key, acrPull)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', acrPull)
    principalId: identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

resource pushAccess 'Microsoft.Authorization/roleAssignments@2022-04-01' = [for identity in push: {
  scope: registry
  name: guid(registry.id, identity.key, acrPush)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', acrPush)
    principalId: identity.principalId
    principalType: 'ServicePrincipal'
  }
}]

resource groupPush 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(pushGroupObjectId)) {
  scope: registry
  name: guid(registry.id, pushGroupObjectId, acrPush)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', acrPush)
    principalId: pushGroupObjectId
    principalType: 'Group'
  }
}
