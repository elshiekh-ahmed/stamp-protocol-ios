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

@description('Sign-in methods switched on in this api (SIGN_IN_METHODS): apple, google, email. Empty leaves it unset.')
param signInMethods string = 'google'

@description('Comma-separated Google OAuth client IDs accepted by POST /v1/auth/google (public identifiers, not secrets). Empty: Google is off.')
param googleClientIds string = ''

@description('The website\'s Google OAuth client ID (type Web application). Turns on Continue with Google there and loads the google-web-client-secret secret. Empty: off.')
param googleWebClientId string = ''

@description('Apple bundle or Services IDs (APPLE_AUDIENCES). Empty: Apple is off.')
param appleAudiences string = ''

@description('Email-code sign-in: the Communication Services endpoint and sender. Setting the endpoint also loads the sign-in-pepper secret (SIGN_IN_HASH_PEPPER).')
param emailEndpoint string = ''
param emailFrom string = ''

@description('The address of the website this api serves. Turns the website routes on (WEB_ROUTES) for that address only, and loads the sun-meta-read-key and sun-file-read-key secrets (the stands\' chip keys). Empty: website routes off.')
param webOrigin string = ''

param databaseHost string = 'joeyy-${envName}-pg.postgres.database.azure.com'
param databaseName string = 'joeyyRewards'
param databaseUser string = 'joeyy-devs'
param imageStorageAccountName string = 'joeyy${envName}images'

@description('Token issuer (AUTH_ISSUER). Dev: must match the shared Node API (empty uses https://joeyy-api-node.<environment-domain>). Prod: empty uses this app\'s own address.')
param authIssuer string = ''

resource environment 'Microsoft.App/managedEnvironments@2024-03-01' existing = {
  name: environmentName
}
// The registry is shared and lives in joeyy-dev-rg. Its address is built from its name rather than read from the
// resource, so prod's deploy identity needs only AcrPull there, not read access to dev's resource group.
var registryServer = '${registryName}${az.environment().suffixes.acrLoginServer}'
resource vault 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: keyVaultName
}
resource apiIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' existing = {
  name: apiIdentityName
}

var origin = empty(publicBaseURL) ? 'https://${appName}.${environment.properties.defaultDomain}' : publicBaseURL
var issuer = !empty(authIssuer) ? authIssuer : (envName == 'dev' ? 'https://joeyy-api-node.${environment.properties.defaultDomain}' : origin)
var vaultSecret = '${vault.properties.vaultUri}secrets/'
var email = !empty(emailEndpoint)
var website = !empty(webOrigin)
var googleWeb = !empty(googleWebClientId)
var secretNames = concat(['signer-cert', 'signer-key', 'wwdr-cert', 'sdm-master-key', 'auth-signing-key'], email ? ['sign-in-pepper'] : [], website ? ['sun-meta-read-key', 'sun-file-read-key'] : [], googleWeb ? ['google-web-client-secret'] : [])
var optionalSettings = {
  SIGN_IN_METHODS: signInMethods
  GOOGLE_CLIENT_IDS: googleClientIds
  APPLE_AUDIENCES: appleAudiences
  ACS_EMAIL_ENDPOINT: emailEndpoint
  EMAIL_FROM: emailFrom
}
var optionalEnv = concat(
  filter(map(items(optionalSettings), item => { name: item.key, value: item.value }), setting => !empty(setting.value)),
  email ? [{ name: 'SIGN_IN_HASH_PEPPER', secretRef: 'sign-in-pepper' }] : [],
  googleWeb ? [
    { name: 'GOOGLE_WEB_CLIENT_ID', value: googleWebClientId }
    { name: 'GOOGLE_WEB_CLIENT_SECRET', secretRef: 'google-web-client-secret' }
  ] : [],
  // The website's stamps and passes. Same Wallet pass type and certificate as the app's, so one environment has one.
  website ? [
    { name: 'WEB_ROUTES', value: '1' }
    { name: 'WEB_ORIGINS', value: webOrigin }
    { name: 'TAG_MODE', value: 'sun' }
    { name: 'SUN_META_READ_KEY', secretRef: 'sun-meta-read-key' }
    { name: 'SUN_FILE_READ_KEY', secretRef: 'sun-file-read-key' }
    { name: 'WALLET_PASS_TYPE_ID', value: passTypeId }
    { name: 'WALLET_TEAM_ID', value: teamId }
    { name: 'WALLET_SIGNER_CERT', secretRef: 'signer-cert' }
    { name: 'WALLET_SIGNER_KEY', secretRef: 'signer-key' }
    { name: 'WALLET_WWDR_CERT', secretRef: 'wwdr-cert' }
  ] : []
)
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
        { server: registryServer, identity: apiIdentity.id }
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
          image: '${registryServer}/${apiImageName}:${imageTag}'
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
            // Live sign-in in every environment. Dev shares the Node API's issuer and Key Vault signing key, so tokens
            // and refresh sessions work across both backends. Prod has its own key, and issues tokens as itself.
            // SIGN_IN_METHODS, the client IDs and email settings are added below when set.
            { name: 'AUTH_MODE', value: 'live' }
            { name: 'AUTH_ISSUER', value: issuer }
            { name: 'AUTH_SIGNING_KEY', secretRef: 'auth-signing-key' }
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
          ], optionalEnv)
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
          image: '${registryServer}/joeyy-verifier:${imageTag}'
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
