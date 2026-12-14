// The running JOEYY backend: one Container App with two containers in the same private network space.
//   api      - the ASP.NET backend (public HTTPS through Container Apps ingress)
//   verifier - the NTAG 424 SDM verifier, listening only on 127.0.0.1:5005 inside the app
// Secrets stay in Key Vault; the app reads them with its managed identity.
// Safe to redeploy any time. infra/dev.bicepparam and infra/prod.bicepparam hold each environment's settings.

param location string = resourceGroup().location

@description('Which environment this is. Names default from it, matching infra/foundation.bicep.')
@allowed(['dev', 'prod'])
param envName string = 'dev'

@description('Image tag (usually the git commit) for both containers.')
param imageTag string

param appName string = envName == 'dev' ? 'joeyy-api' : 'joeyy-${envName}-api'

@description('Registry repository of the api container: joeyy-api (Node, services/api/) or joeyy-api-dotnet (ASP.NET, services/api-dotnet/).')
param apiImageName string = 'joeyy-api'

param environmentName string = 'joeyy-${envName}-env'
param registryName string
@description('The registry is shared: it lives in joeyy-dev-rg for both environments.')
param registryResourceGroup string = resourceGroup().name
param keyVaultName string
param apiIdentityName string = envName == 'dev' ? 'joeyy-api-identity' : 'joeyy-${envName}-api-identity'

@description('Optional permanent public origin, for example https://api.thejoeyy.site. Empty uses the Azure address.')
param publicBaseURL string = ''

@description('Custom domain bound to the app (e.g. api.thejoeyy.site) and its managed certificate\'s name in the environment. Both empty for none. See infra/README.md.')
param customDomainName string = ''
param customDomainCertificateName string = ''

param passTypeId string
param teamId string

@description('Keep 1 for the prototype: anonymous no-account scanning. Turn off before real customers.')
@allowed(['0', '1'])
param prototypeMode string = '1'

@description('factory-test only works with chips still using factory keys. Use provisioned for real chips.')
@allowed(['factory-test', 'provisioned'])
param nfcKeyMode string = 'factory-test'

@description('dev signs tokens with a throwaway key and is refused when NODE_ENV=production. live needs the auth-signing-key secret in Key Vault.')
@allowed(['dev', 'live'])
param authMode string = 'dev'

@description('Sign-in settings, used once sign-in runs in the ASP.NET api. Empty leaves each one unset (that method off).')
param appleAudiences string = ''
param googleClientIds string = ''
param signInMethods string = ''
param emailEndpoint string = ''
param emailFrom string = ''

param databaseHost string = 'joeyy-${envName}-pg.postgres.database.azure.com'
param databaseName string = 'joeyyRewards'
param databaseUser string = 'joeyy-devs'
param imageStorageAccountName string = 'joeyy${envName}images'

resource environment 'Microsoft.App/managedEnvironments@2024-03-01' existing = {
  name: environmentName
}
resource registry 'Microsoft.ContainerRegistry/registries@2023-07-01' existing = {
  name: registryName
  scope: resourceGroup(registryResourceGroup)
}
resource vault 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: keyVaultName
}
resource apiIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: apiIdentityName
}

var origin = empty(publicBaseURL) ? 'https://${appName}.${environment.properties.defaultDomain}' : publicBaseURL
var vaultSecret = '${vault.properties.vaultUri}secrets/'
var live = authMode == 'live'
var secretNames = concat(['signer-cert', 'signer-key', 'wwdr-cert', 'sdm-master-key'], live ? ['auth-signing-key'] : [])
var optionalSettings = {
  APPLE_AUDIENCES: appleAudiences
  GOOGLE_CLIENT_IDS: googleClientIds
  SIGN_IN_METHODS: signInMethods
  ACS_EMAIL_ENDPOINT: emailEndpoint
  EMAIL_FROM: emailFrom
}
var optionalEnv = filter(map(items(optionalSettings), item => { name: item.key, value: item.value }), setting => !empty(setting.value))
var authEnv = live ? [
  { name: 'AUTH_ISSUER', value: origin }
  { name: 'AUTH_SIGNING_KEY', secretRef: 'auth-signing-key' }
] : []
var customDomains = empty(customDomainName) ? [] : [
  {
    name: customDomainName
    bindingType: 'SniEnabled'
    certificateId: '${environment.id}/managedCertificates/${customDomainCertificateName}'
  }
]

resource app 'Microsoft.App/containerApps@2024-03-01' = {
  name: appName
  location: location
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: { '${apiIdentity.id}': {} }
  }
  properties: {
    environmentId: environment.id
    configuration: {
      activeRevisionsMode: 'Single'
      ingress: {
        external: true
        targetPort: 8080
        transport: 'auto'
        allowInsecure: false
        customDomains: customDomains
      }
      registries: [
        { server: registry.properties.loginServer, identity: apiIdentity.id }
      ]
      secrets: [for name in secretNames: {
        name: name
        keyVaultUrl: '${vaultSecret}${name}'
        identity: apiIdentity.id
      }]
    }
    template: {
      // One copy: the Wallet update worker and rate limits live in this process.
      scale: { minReplicas: 1, maxReplicas: 1 }
      volumes: [
        {
          name: 'wallet-signing'
          storageType: 'Secret'
          secrets: [
            { secretRef: 'signer-cert', path: 'signer-cert' }
            { secretRef: 'signer-key', path: 'signer-key' }
            { secretRef: 'wwdr-cert', path: 'wwdr-cert' }
          ]
        }
      ]
      containers: [
        {
          name: 'api'
          image: '${registry.properties.loginServer}/${apiImageName}:${imageTag}'
          resources: { cpu: json('0.5'), memory: '1Gi' }
          volumeMounts: [ { volumeName: 'wallet-signing', mountPath: '/secrets' } ]
          env: concat([
            { name: 'NODE_ENV', value: prototypeMode == '1' ? 'development' : 'production' }
            { name: 'PORT', value: '8080' }
            // Container Apps' front door adds the phone's address to X-Forwarded-For; rate limits count that.
            { name: 'TRUST_PROXY', value: '1' }
            { name: 'PGHOST', value: databaseHost }
            { name: 'PGPORT', value: '5432' }
            { name: 'PGDATABASE', value: databaseName }
            { name: 'PGUSER', value: databaseUser }
            { name: 'AZURE_CLIENT_ID', value: apiIdentity.properties.clientId }
            { name: 'AZURE_TOKEN_CREDENTIALS', value: 'prod' }
            // AUTH_MODE=dev is refused when NODE_ENV=production (by both the Node and the ASP.NET api), so prod
            // uses live, with AUTH_ISSUER and AUTH_SIGNING_KEY (from Key Vault) added below.
            { name: 'AUTH_MODE', value: authMode }
            { name: 'IMAGE_STORE', value: 'azure' }
            { name: 'AZURE_STORAGE_ACCOUNT', value: imageStorageAccountName }
            { name: 'IMAGE_CLEANUP', value: 'off' }
            { name: 'NATIVE_NFC_ENABLED', value: '1' }
            { name: 'NATIVE_PROTOTYPE_MODE', value: prototypeMode }
            { name: 'NATIVE_NFC_KEY_MODE', value: nfcKeyMode }
            { name: 'FACTORY_KEY_TEST', value: nfcKeyMode == 'factory-test' ? '1' : '0' }
            { name: 'PUBLIC_BASE_URL', value: origin }
            { name: 'SDM_BACKEND_URL', value: 'http://127.0.0.1:5005' }
            { name: 'PASS_TYPE_ID', value: passTypeId }
            { name: 'TEAM_ID', value: teamId }
            { name: 'SIGNER_CERT_PATH', value: '/secrets/signer-cert' }
            { name: 'SIGNER_KEY_PATH', value: '/secrets/signer-key' }
            { name: 'WWDR_CERT_PATH', value: '/secrets/wwdr-cert' }
          ], authEnv, optionalEnv)
          probes: [
            {
              type: 'Startup'
              httpGet: { path: '/healthz', port: 8080 }
              periodSeconds: 5
              failureThreshold: 24
            }
            {
              type: 'Liveness'
              httpGet: { path: '/healthz', port: 8080 }
              periodSeconds: 30
            }
          ]
        }
        {
          name: 'verifier'
          image: '${registry.properties.loginServer}/joeyy-verifier:${imageTag}'
          resources: { cpu: json('0.25'), memory: '0.5Gi' }
          env: [
            { name: 'MASTER_KEY', secretRef: 'sdm-master-key' }
            { name: 'DERIVE_MODE', value: 'legacy' }
          ]
        }
      ]
    }
  }
}

output publicBaseURL string = origin
output fqdn string = app.properties.configuration.ingress.fqdn
