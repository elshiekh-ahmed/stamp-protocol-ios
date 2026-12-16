// One-time setup for one JOEYY environment: joeyy-dev-rg (envName = 'dev') or joeyy-prod-rg (envName = 'prod').
// Needs Owner of the resource group (it creates role assignments). Run through infra/owner-setup.sh.
// Everything else (infra/app.bicep) can then be deployed by the team or GitHub Actions.
//
// Dev keeps the names it was created with. Prod gets its own everything (Key Vault, identities, database, image
// storage, email sender, logs) except the container registry: prod runs the exact images already tested in dev,
// pulled from the dev registry.

@description('Which environment this resource group holds.')
@allowed(['dev', 'prod'])
param envName string = 'dev'

@description('Azure region. Matches the existing dev database.')
param location string = resourceGroup().location

@description('GitHub OIDC subject prefix for the repository allowed to deploy. Newer repos use immutable IDs; see GET /repos/OWNER/REPO/actions/oidc/customization/sub.')
param githubSubjectPrefix string = 'repo:elshiekh-ahmed@103141888/stamp-protocol-ios@1437938662'

@description('Dev: the branch whose pushes GitHub Actions may deploy. Prod deploys are trusted only from the GitHub environment "production", which needs an approval.')
param deployBranch string = 'main'

@description('Object ID of the Entra group whose members may deploy and manage secrets. Empty to skip.')
param teamGroupObjectId string = ''

@description('Display name of that group. Prod: it becomes the database\'s Entra admin.')
param teamGroupName string = 'joeyy-devs'

@description('Prod only: User when a single person administers prod instead of a group (a guest cannot create groups).')
@allowed(['Group', 'User'])
param teamPrincipalType string = 'Group'

@description('Prod only: the shared registry (created by the dev foundation) and its resource group.')
param sharedRegistryName string = ''
param sharedRegistryResourceGroup string = 'joeyy-dev-rg'

@description('Dev: the existing storage account for partner images. Prod: the account to create.')
param imageStorageAccountName string = 'joeyy${envName}images'

@description('Prod only: PostgreSQL major version for the new server.')
param postgresVersion string = '17'

@description('Prod only: sender domain for sign-in emails, e.g. thejoeyy.site. Empty uses an Azure-managed domain (about 10 emails an hour).')
param emailDomain string = ''

@description('Prod only: monthly budget in USD for this resource group, and who gets the alerts.')
param monthlyBudget int = 100
param budgetEmails array = []
@description('Prod only: first day of the budget\'s first month (yyyy-MM-01). Do not change after the first deploy.')
param budgetStartDate string = '2026-12-01'

var isDev = envName == 'dev'
var suffix = take(uniqueString(resourceGroup().id), 6)
var registryName = isDev ? 'joeyydevacr${suffix}' : sharedRegistryName
var registryGroup = isDev ? resourceGroup().name : sharedRegistryResourceGroup
var roles = {
  contributor: 'b24988ac-6180-42a0-ab88-20f7382dd24c'
  keyVaultSecretsUser: '4633458b-17de-408a-b874-0445c86b69e6'
  keyVaultSecretsOfficer: 'b86a8fe4-44ce-4948-aee5-eccb2c155cd7'
  storageBlobDataContributor: 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'
}

resource logs 'Microsoft.OperationalInsights/workspaces@2023-09-01' = {
  name: 'joeyy-${envName}-logs'
  location: location
  properties: {
    sku: { name: 'PerGB2018' }
    retentionInDays: 30
  }
}

resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' = if (isDev) {
  name: 'joeyydevacr${suffix}'
  location: location
  sku: { name: 'Basic' }
  properties: { adminUserEnabled: false }
}

resource vault 'Microsoft.KeyVault/vaults@2023-07-01' = {
  name: 'joeyy-${envName}-kv-${suffix}'
  location: location
  // Prod secrets can't be purged by mistake: a deleted one can be recovered for 90 days.
  properties: union({
    tenantId: subscription().tenantId
    sku: { family: 'A', name: 'standard' }
    enableRbacAuthorization: true
    enableSoftDelete: true
    softDeleteRetentionInDays: isDev ? 7 : 90
  }, isDev ? {} : { enablePurgeProtection: true })
}

// The identity the running backend uses for the registry, Key Vault, storage, email and PostgreSQL.
resource apiIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: isDev ? 'joeyy-api-identity' : 'joeyy-${envName}-api-identity'
  location: location
}

// The identity GitHub Actions signs in as. No stored password: GitHub proves who it is with OIDC.
resource deployer 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: isDev ? 'joeyy-github-deployer' : 'joeyy-${envName}-github-deployer'
  location: location
}

// Dev trusts pushes to main. Prod trusts only jobs that run in the GitHub environment "production" (approval
// required), so a workflow on main can never reach prod without that approval.
resource githubTrust 'Microsoft.ManagedIdentity/userAssignedIdentities/federatedIdentityCredentials@2023-01-31' = {
  parent: deployer
  name: isDev ? 'github-${deployBranch}' : 'github-environment-production'
  properties: {
    issuer: 'https://token.actions.githubusercontent.com'
    subject: isDev ? '${githubSubjectPrefix}:ref:refs/heads/${deployBranch}' : '${githubSubjectPrefix}:environment:production'
    audiences: ['api://AzureADTokenExchange']
  }
}

resource environment 'Microsoft.App/managedEnvironments@2024-03-01' = {
  name: 'joeyy-${envName}-env'
  location: location
  properties: {
    appLogsConfiguration: {
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: logs.properties.customerId
        sharedKey: logs.listKeys().primarySharedKey
      }
    }
  }
}

module registryAccess 'registry-access.bicep' = {
  name: 'joeyy-${envName}-registry-access'
  scope: resourceGroup(registryGroup)
  dependsOn: [registry]
  params: {
    registryName: registryName
    // Prod deploys only promote images already in the registry, so its deployer reads (to check the image exists)
    // but never pushes.
    pull: concat(
      [{ key: apiIdentity.id, principalId: apiIdentity.properties.principalId }],
      isDev ? [] : [{ key: deployer.id, principalId: deployer.properties.principalId }]
    )
    push: isDev ? [{ key: deployer.id, principalId: deployer.properties.principalId }] : []
    pushGroupObjectId: isDev ? teamGroupObjectId : ''
  }
}

// ---- Image storage: dev uses the account created by hand; prod creates its own. ----

resource newImageStorage 'Microsoft.Storage/storageAccounts@2023-05-01' = if (!isDev) {
  name: imageStorageAccountName
  location: location
  sku: { name: 'Standard_LRS' }
  kind: 'StorageV2'
  properties: {
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
    allowSharedKeyAccess: false
    supportsHttpsTrafficOnly: true
  }
}

resource imageBlobs 'Microsoft.Storage/storageAccounts/blobServices@2023-05-01' = if (!isDev) {
  parent: newImageStorage
  name: 'default'
  properties: {
    deleteRetentionPolicy: { enabled: true, days: 7 }
  }
}

resource imageContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2023-05-01' = if (!isDev) {
  parent: imageBlobs
  name: 'images'
  properties: { publicAccess: 'None' }
}

resource imageStorage 'Microsoft.Storage/storageAccounts@2023-05-01' existing = {
  name: imageStorageAccountName
}

resource apiImages 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: imageStorage
  name: guid(imageStorage.id, apiIdentity.id, roles.storageBlobDataContributor)
  dependsOn: [newImageStorage]
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.storageBlobDataContributor)
    principalId: apiIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

// ---- Prod database: Entra sign-in only, reachable only from Azure, backed up, protected from deletion. ----

resource database 'Microsoft.DBforPostgreSQL/flexibleServers@2024-08-01' = if (!isDev) {
  name: 'joeyy-${envName}-pg'
  location: location
  sku: { name: 'Standard_B1ms', tier: 'Burstable' }
  properties: {
    version: postgresVersion
    storage: { storageSizeGB: 32, autoGrow: 'Enabled' }
    backup: { backupRetentionDays: 14, geoRedundantBackup: 'Disabled' }
    highAvailability: { mode: 'Disabled' }
    authConfig: {
      activeDirectoryAuth: 'Enabled'
      passwordAuth: 'Disabled'
      tenantId: subscription().tenantId
    }
  }
}

resource databaseAdmin 'Microsoft.DBforPostgreSQL/flexibleServers/administrators@2024-08-01' = if (!isDev && !empty(teamGroupObjectId)) {
  parent: database
  name: teamGroupObjectId
  properties: {
    principalType: teamPrincipalType
    principalName: teamGroupName
    tenantId: subscription().tenantId
  }
}

resource rewardsDatabase 'Microsoft.DBforPostgreSQL/flexibleServers/databases@2024-08-01' = if (!isDev) {
  parent: database
  name: 'joeyyRewards'
  dependsOn: [databaseAdmin]
}

// 0.0.0.0 is Azure's special rule for "Azure services only", not the whole internet.
resource databaseAzureOnly 'Microsoft.DBforPostgreSQL/flexibleServers/firewallRules@2024-08-01' = if (!isDev) {
  parent: database
  name: 'AllowAllAzureServicesAndResourcesWithinAzureIps'
  dependsOn: [rewardsDatabase]
  properties: { startIpAddress: '0.0.0.0', endIpAddress: '0.0.0.0' }
}

resource databaseLock 'Microsoft.Authorization/locks@2020-05-01' = if (!isDev) {
  scope: database
  name: 'joeyy-${envName}-pg-no-delete'
  dependsOn: [databaseAzureOnly]
  properties: {
    level: 'CanNotDelete'
    notes: 'Customer data. Remove this lock only on purpose.'
  }
}

// ---- Prod sign-in email sender. Dev uses joeyy-dev-acs, created by hand (services/api/README.md). ----

resource emailService 'Microsoft.Communication/emailServices@2023-04-01' = if (!isDev) {
  name: 'joeyy-${envName}-email'
  location: 'global'
  properties: { dataLocation: 'United States' }
}

// A custom domain is created unverified. Add the DNS records Azure shows (TXT, SPF, DKIM, DKIM2), then verify it.
resource emailDomainResource 'Microsoft.Communication/emailServices/domains@2023-04-01' = if (!isDev) {
  parent: emailService
  name: empty(emailDomain) ? 'AzureManagedDomain' : emailDomain
  location: 'global'
  properties: {
    domainManagement: empty(emailDomain) ? 'AzureManaged' : 'CustomerManaged'
    userEngagementTracking: 'Disabled'
  }
}

resource communication 'Microsoft.Communication/communicationServices@2023-04-01' = if (!isDev) {
  name: 'joeyy-${envName}-acs'
  location: 'global'
  properties: {
    dataLocation: 'United States'
    linkedDomains: [emailDomainResource.id]
  }
}

// Microsoft documents Contributor (or a custom role with CommunicationServices Read and Write) for Entra sign-in.
resource apiEmail 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!isDev) {
  scope: communication
  name: guid(resourceGroup().id, 'acs', apiIdentity.id, roles.contributor)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.contributor)
    principalId: apiIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource budget 'Microsoft.Consumption/budgets@2023-11-01' = if (!isDev && !empty(budgetEmails)) {
  name: 'joeyy-${envName}-monthly'
  properties: {
    category: 'Cost'
    amount: monthlyBudget
    timeGrain: 'Monthly'
    timePeriod: { startDate: budgetStartDate }
    notifications: {
      forecast80: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 80
        thresholdType: 'Forecasted'
        contactEmails: budgetEmails
      }
      actual100: {
        enabled: true
        operator: 'GreaterThan'
        threshold: 100
        thresholdType: 'Actual'
        contactEmails: budgetEmails
      }
    }
  }
}

// ---- Access ----

resource apiSecrets 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  scope: vault
  name: guid(vault.id, apiIdentity.id, roles.keyVaultSecretsUser)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.keyVaultSecretsUser)
    principalId: apiIdentity.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource deployerContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(resourceGroup().id, deployer.id, roles.contributor)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.contributor)
    principalId: deployer.properties.principalId
    principalType: 'ServicePrincipal'
  }
}

resource teamContributor 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(teamGroupObjectId)) {
  name: guid(resourceGroup().id, teamGroupObjectId, roles.contributor)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.contributor)
    principalId: teamGroupObjectId
    principalType: teamPrincipalType
  }
}

resource teamSecrets 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (!empty(teamGroupObjectId)) {
  scope: vault
  name: guid(vault.id, teamGroupObjectId, roles.keyVaultSecretsOfficer)
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roles.keyVaultSecretsOfficer)
    principalId: teamGroupObjectId
    principalType: teamPrincipalType
  }
}

output envName string = envName
output registryName string = registryName
output registryResourceGroup string = registryGroup
output registryServer string = '${registryName}.azurecr.io'
output keyVaultName string = vault.name
output environmentName string = environment.name
output apiIdentityName string = apiIdentity.name
output apiIdentityPrincipalId string = apiIdentity.properties.principalId
output deployerClientId string = deployer.properties.clientId
output deployerPrincipalId string = deployer.properties.principalId
output databaseHost string = isDev ? 'joeyy-dev-pg.postgres.database.azure.com' : database!.properties.fullyQualifiedDomainName
output imageStorageAccountName string = imageStorageAccountName
output emailEndpoint string = isDev ? '' : 'https://${communication!.properties.hostName}'
output emailFrom string = isDev ? '' : 'DoNotReply@${emailDomainResource!.properties.mailFromSenderDomain}'
