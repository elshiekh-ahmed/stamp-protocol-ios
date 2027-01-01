using 'app.bicep'

// The production backend: what real customers use. Secrets live in the prod Key Vault (see infra/README.md).
// Nothing here is shared with dev except the container registry, which holds the images dev already tested.
param envName = 'prod'
param imageTag = readEnvironmentVariable('IMAGE_TAG')
param registryName = readEnvironmentVariable('REGISTRY_NAME')
param keyVaultName = readEnvironmentVariable('KEY_VAULT_NAME')
param publicBaseURL = readEnvironmentVariable('PUBLIC_BASE_URL', '')
param customDomainName = readEnvironmentVariable('CUSTOM_DOMAIN', '')
param customDomainCertificateName = readEnvironmentVariable('CUSTOM_DOMAIN_CERTIFICATE', '')
// The website this api serves. Empty: website routes off.
param webOrigin = readEnvironmentVariable('WEB_ORIGIN', '')

param apiImageName = 'joeyy-api-dotnet'

// Real customers: no anonymous guest cards, no factory chip keys, live sign-in (always on; see app.bicep). NODE_ENV becomes production, so
// the api also refuses dev sign-in, made-up tap data and local image storage.
param prototypeMode = '0'
param nfcKeyMode = 'provisioned'

// The prod Wallet pass type (its own Apple certificate, not the prototype's). Required: deploys fail without it.
param passTypeId = readEnvironmentVariable('PASS_TYPE_ID')
param teamId = 'S23DT2V34P'

// Public IDs, not secrets. Empty switches that sign-in method off.
param appleAudiences = readEnvironmentVariable('APPLE_AUDIENCES', '')
param googleClientIds = readEnvironmentVariable('GOOGLE_CLIENT_IDS', '')
param googleWebClientId = readEnvironmentVariable('GOOGLE_WEB_CLIENT_ID', '')
// email needs ACS_EMAIL_ENDPOINT, EMAIL_FROM and the sign-in-pepper secret (infra/prod-secrets.sh).
param signInMethods = readEnvironmentVariable('SIGN_IN_METHODS', 'email')
param emailEndpoint = readEnvironmentVariable('ACS_EMAIL_ENDPOINT', '')
param emailFrom = readEnvironmentVariable('EMAIL_FROM', '')

// The app's own database login (created once by a PostgreSQL Entra admin; see infra/README.md).
param databaseUser = 'joeyy-prod-api-identity'
